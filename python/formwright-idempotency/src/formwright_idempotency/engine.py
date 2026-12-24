"""The protocol in two classes with no framework: a sync engine and an async engine.

A middleware calls ``begin`` before the handler, then ``finish`` with the response of the
handler, or ``abort`` after an exception. The two engines share each rule; only the calls to
the store, the body and the scope differ.
"""

from __future__ import annotations

import inspect
import logging
import threading
import time
from collections.abc import Awaitable, Callable, Iterable
from dataclasses import dataclass, field
from datetime import timedelta
from typing import ClassVar, Literal

from .fingerprint import fingerprint
from .key import parse_key
from .problems import ProblemName, problem_response
from .response import DEFAULTS, REPLAYED_HEADER, fits_response_limit, save_decision, saved_headers
from .scope import store_key
from .store import AsyncIdempotencyStore, Claim, Claimed, Completed, IdempotencyStore, SavedResponse

EventType = Literal[
    "claimed",
    "saved",
    "released",
    "replayed",
    "in-progress",
    "key-reused",
    "missing-key",
    "invalid-key",
    "too-large",
    "anonymous-scope",
]
"""The name of an :class:`IdempotencyEvent`."""


@dataclass(frozen=True, slots=True)
class IdempotencyEvent:
    """What the middleware did with one request. ``on_event`` gets it."""

    type: EventType
    """What happened."""
    method: str
    """The request method."""
    path: str
    """The request path."""
    store_key: str | None
    """The hashed store key, when the request had a valid key and a body under the limit."""
    duration: float
    """The time from the start of the request in the middleware, in seconds."""


logger = logging.getLogger("formwright_idempotency")
"""The logger of the default ``on_event``."""

_WARNINGS: dict[str, str] = {
    "too-large": "the body is over max_body_bytes, so the request has no protection.",
    "anonymous-scope": (
        "a required route has the anonymous scope, so all anonymous clients share its keys."
        " Set the scope option."
    ),
}


def log_event(event: IdempotencyEvent) -> None:
    """The default ``on_event``: one line to the ``formwright_idempotency`` logger.

    It writes a warning for ``too-large`` and ``anonymous-scope``, and a debug line for each
    other event.
    """
    warning = _WARNINGS.get(event.type)
    if warning is not None:
        logger.warning("%s %s: %s", event.method, event.path, warning)
    elif logger.isEnabledFor(logging.DEBUG):
        logger.debug(
            "%s %s %s (store key %s, %.2f ms)",
            event.type,
            event.method,
            event.path,
            event.store_key,
            event.duration * 1000,
        )


@dataclass(frozen=True, slots=True, kw_only=True)
class _RequestFields:
    method: str
    """The request method."""
    path: str
    """The path as received, with no query string."""
    target: str
    """The path and the query string as received."""
    key: str | None
    """The value of the Idempotency-Key header, or ``None``."""
    content_type: str | None = None
    """The value of the Content-Type header."""
    content_length: int | None = None
    """The value of the Content-Length header, when the adapter knows it."""
    required: Callable[[], bool] | None = None
    """An extra check of the adapter, for example a view marked with ``@idempotent``. The route
    needs a key when the ``required`` option or this check says so."""


@dataclass(frozen=True, slots=True, kw_only=True)
class EngineRequest(_RequestFields):
    """One request, as an adapter gives it to :class:`IdempotencyEngine`."""

    scope: Callable[[], str]
    """The scope of the request. The engine calls it only for a protected request."""
    body: Callable[[], bytes | bytearray]
    """The body. The engine calls it only for a protected request, and one time."""


@dataclass(frozen=True, slots=True, kw_only=True)
class AsyncEngineRequest(_RequestFields):
    """One request, as an adapter gives it to :class:`AsyncIdempotencyEngine`."""

    scope: Callable[[], str | Awaitable[str]]
    """The scope of the request: a value or a coroutine. Called only for a protected request."""
    body: Callable[[], bytes | bytearray | Awaitable[bytes | bytearray]]
    """The body: a value or a coroutine. Called only for a protected request, and one time."""


@dataclass(frozen=True, slots=True)
class Ticket:
    """A claimed request. Give it to ``finish`` or ``abort``."""

    store_key: str
    """The hashed key of the record."""
    token: str
    """The token of the claim."""
    method: str
    """The request method."""
    path: str
    """The request path."""
    started: float = field(repr=False)
    """When the engine got the request, from :func:`time.perf_counter`."""


@dataclass(frozen=True, slots=True)
class Pass:
    """Run the handler with no protection."""

    action: ClassVar[Literal["pass"]] = "pass"


@dataclass(frozen=True, slots=True)
class Respond:
    """Write this response, and do not run the handler: a replay or a problem."""

    action: ClassVar[Literal["respond"]] = "respond"
    response: SavedResponse


@dataclass(frozen=True, slots=True)
class Proceed:
    """Run the handler, then call ``finish`` with its response, or ``abort`` on an exception."""

    action: ClassVar[Literal["proceed"]] = "proceed"
    ticket: Ticket


Begin = Pass | Respond | Proceed
"""The result of ``begin``."""

PASS = Pass()

Seconds = float | timedelta
"""A time: a number of seconds, or a :class:`datetime.timedelta`."""

Required = bool | Iterable[str] | Callable[[str, str], bool]
"""``True`` for each route, ``False``, a list of paths, or a function of the path and the
method."""


def _seconds(value: Seconds) -> float:
    return value.total_seconds() if isinstance(value, timedelta) else float(value)


def _required(value: Required) -> Callable[[str, str], bool]:
    if isinstance(value, bool):
        return (lambda _path, _method: True) if value else (lambda _path, _method: False)
    if isinstance(value, str):
        raise TypeError("required takes True, False, a list of paths or a function, not a string")
    if callable(value):
        return value
    paths = frozenset(value)
    return lambda path, _method: path in paths


@dataclass(frozen=True, slots=True)
class _Started:
    method: str
    path: str
    key: str
    started: float


@dataclass(frozen=True, slots=True)
class _Prepared:
    store_key: str
    fingerprint: str


class _Rules:
    """Each rule of the protocol that does not call the store, the body or the scope."""

    def __init__(
        self,
        *,
        methods: Iterable[str] | None = None,
        required: Required = False,
        ttl: Seconds = DEFAULTS.ttl,
        lock_timeout: Seconds = DEFAULTS.lock_timeout,
        save_server_errors: bool = False,
        max_body_bytes: int = DEFAULTS.max_body_bytes,
        max_response_bytes: int = DEFAULTS.max_response_bytes,
        save_headers: Iterable[str] = (),
        on_event: Callable[[IdempotencyEvent], object] | None = None,
    ) -> None:
        self.methods = frozenset(
            m.upper() for m in (DEFAULTS.methods if methods is None else methods)
        )
        self.required = _required(required)
        self.ttl = _seconds(ttl)
        self.lock_timeout = _seconds(lock_timeout)
        self.save_server_errors = save_server_errors
        self.max_body_bytes = max_body_bytes
        self.max_response_bytes = max_response_bytes
        self.save_headers = tuple(save_headers)
        self.on_event: Callable[[IdempotencyEvent], object] = on_event or log_event
        self._anonymous_lock = threading.Lock()
        self._anonymous_reported = False

    def _emit(
        self, kind: EventType, method: str, path: str, key: str | None, started: float
    ) -> None:
        self.on_event(IdempotencyEvent(kind, method, path, key, time.perf_counter() - started))

    def _problem(
        self, name: ProblemName, method: str, path: str, key: str | None, started: float
    ) -> Respond:
        self._emit(name, method, path, key, started)
        return Respond(problem_response(name))

    def _is_required(self, request: _RequestFields, method: str) -> bool:
        if self.required(request.path, method):
            return True
        return request.required is not None and request.required()

    def _start(self, request: _RequestFields) -> Begin | _Started:
        """Steps 1 and 2 of the protocol, and the Content-Length part of step 3."""
        started = time.perf_counter()
        method = request.method.upper()
        if method not in self.methods:
            return PASS
        path = request.path
        parsed = parse_key(request.key)
        if parsed.key is None:
            if parsed.result == "invalid":
                return self._problem("invalid-key", method, path, None, started)
            if self._is_required(request, method):
                return self._problem("missing-key", method, path, None, started)
            return PASS
        if request.content_length is not None and request.content_length > self.max_body_bytes:
            self._emit("too-large", method, path, None, started)
            return PASS
        return _Started(method, path, parsed.key, started)

    def _too_large(self, started: _Started, body: bytes | bytearray) -> bool:
        """Step 3: a body over the limit passes with no protection."""
        if len(body) <= self.max_body_bytes:
            return False
        self._emit("too-large", started.method, started.path, None, started.started)
        return True

    def _prepare(
        self, request: _RequestFields, started: _Started, body: bytes | bytearray, scope: str
    ) -> _Prepared:
        """Steps 4 and 5: the store key, the anonymous-scope event and the fingerprint."""
        key = store_key(scope, started.method, started.path, started.key)
        if scope == "anonymous" and not self._anonymous_reported:
            with self._anonymous_lock:
                report = not self._anonymous_reported and self._is_required(request, started.method)
                if report:
                    self._anonymous_reported = True
            if report:
                self._emit("anonymous-scope", started.method, started.path, key, started.started)
        print_ = fingerprint(started.method, request.target, request.content_type, body)
        return _Prepared(key, print_)

    def _on_claim(self, started: _Started, prepared: _Prepared, claim: Claim) -> Begin:
        """Step 6: act on the result of the claim."""
        method, path, key = started.method, started.path, prepared.store_key
        if isinstance(claim, Claimed):
            self._emit("claimed", method, path, key, started.started)
            return Proceed(Ticket(key, claim.token, method, path, started.started))
        if claim.fingerprint != prepared.fingerprint:
            return self._problem("key-reused", method, path, key, started.started)
        if not isinstance(claim, Completed):
            return self._problem("in-progress", method, path, key, started.started)
        self._emit("replayed", method, path, key, started.started)
        return Respond(self.replay(claim.response))

    def _to_save(self, response: SavedResponse) -> SavedResponse | None:
        """Step 7: the record to save, or ``None`` to release it."""
        if save_decision(response.status, self.save_server_errors) == "release":
            return None
        body = (
            response.body
            if fits_response_limit(len(response.body), self.max_response_bytes)
            else b""
        )
        return SavedResponse(
            response.status, tuple(saved_headers(response.headers, self.save_headers)), body
        )

    def replay(self, saved: SavedResponse) -> SavedResponse:
        """Return a saved response with the replay header."""
        return SavedResponse(
            saved.status,
            (*saved.headers, (REPLAYED_HEADER[0].lower(), REPLAYED_HEADER[1])),
            saved.body,
        )


class IdempotencyEngine(_Rules):
    """The protocol with a blocking store: for WSGI, Django and each thread-based server.

    :param store: The place that keeps the records (:class:`IdempotencyStore`).
    :param methods: The methods to protect. The default is POST and PATCH.
    :param required: Refuse a request with no key: ``True`` for each route, a list of paths,
        or a function of the path and the method. The default is ``False``.
    :param ttl: How long a completed record stays, in seconds or as a ``timedelta``. The
        default is 24 hours.
    :param lock_timeout: How long an in-flight record stays. The default is 60 seconds.
    :param save_server_errors: Save a 5xx response too. The default is ``False``.
    :param max_body_bytes: A bigger request body passes with no protection. The default is
        10 MiB.
    :param max_response_bytes: A bigger response is replayed with an empty body. The default
        is 1 MiB.
    :param save_headers: More response headers to keep.
    :param on_event: Gets each :class:`IdempotencyEvent`. The default is :func:`log_event`.
    """

    # skillsaw-exempt CQ-PARAM: Public API. A change of the parameters breaks the callers.
    def __init__(
        self,
        store: IdempotencyStore,
        *,
        methods: Iterable[str] | None = None,
        required: Required = False,
        ttl: Seconds = DEFAULTS.ttl,
        lock_timeout: Seconds = DEFAULTS.lock_timeout,
        save_server_errors: bool = False,
        max_body_bytes: int = DEFAULTS.max_body_bytes,
        max_response_bytes: int = DEFAULTS.max_response_bytes,
        save_headers: Iterable[str] = (),
        on_event: Callable[[IdempotencyEvent], object] | None = None,
    ) -> None:
        if store is None:
            raise TypeError("the store option is required, for example MemoryStore()")
        if inspect.iscoroutinefunction(getattr(store, "claim", None)):
            raise TypeError(
                "this engine needs a blocking store, not an async store. Use the ASGI"
                " middleware or AsyncIdempotencyEngine with an async store."
            )
        super().__init__(
            methods=methods,
            required=required,
            ttl=ttl,
            lock_timeout=lock_timeout,
            save_server_errors=save_server_errors,
            max_body_bytes=max_body_bytes,
            max_response_bytes=max_response_bytes,
            save_headers=save_headers,
            on_event=on_event,
        )
        self.store = store

    def begin(self, request: EngineRequest) -> Begin:
        """Decide what happens to a request before the handler.

        :returns: :class:`Pass`, :class:`Respond` with a response, or :class:`Proceed` with a
            ticket.
        """
        started = self._start(request)
        if not isinstance(started, _Started):
            return started
        body = request.body()
        if self._too_large(started, body):
            return PASS
        prepared = self._prepare(request, started, body, request.scope())
        claim = self.store.claim(prepared.store_key, prepared.fingerprint, self.lock_timeout)
        return self._on_claim(started, prepared, claim)

    def finish(self, ticket: Ticket, response: SavedResponse) -> None:
        """Save or release the record after the handler, by the status of its response.

        :param response: The status, the headers and the full body of the handler response.
        """
        record = self._to_save(response)
        if record is None:
            self.abort(ticket)
            return
        self.store.complete(ticket.store_key, ticket.token, record, self.ttl)
        self._emit("saved", ticket.method, ticket.path, ticket.store_key, ticket.started)

    def abort(self, ticket: Ticket) -> None:
        """Release the record after an exception in the handler, so that a retry runs it."""
        self.store.release(ticket.store_key, ticket.token)
        self._emit("released", ticket.method, ticket.path, ticket.store_key, ticket.started)


class AsyncIdempotencyEngine(_Rules):
    """The protocol with an async store: for ASGI and each asyncio server.

    The options are the options of :class:`IdempotencyEngine`. The store is an
    :class:`AsyncIdempotencyStore`.
    """

    # skillsaw-exempt CQ-PARAM: Public API. A change of the parameters breaks the callers.
    def __init__(
        self,
        store: AsyncIdempotencyStore,
        *,
        methods: Iterable[str] | None = None,
        required: Required = False,
        ttl: Seconds = DEFAULTS.ttl,
        lock_timeout: Seconds = DEFAULTS.lock_timeout,
        save_server_errors: bool = False,
        max_body_bytes: int = DEFAULTS.max_body_bytes,
        max_response_bytes: int = DEFAULTS.max_response_bytes,
        save_headers: Iterable[str] = (),
        on_event: Callable[[IdempotencyEvent], object] | None = None,
    ) -> None:
        if store is None:
            raise TypeError("the store option is required, for example AsyncMemoryStore()")
        if not inspect.iscoroutinefunction(getattr(store, "claim", None)):
            raise TypeError(
                "this engine needs an async store, for example AsyncMemoryStore, AsyncRedisStore"
                " or AsyncSQLAlchemyStore."
            )
        super().__init__(
            methods=methods,
            required=required,
            ttl=ttl,
            lock_timeout=lock_timeout,
            save_server_errors=save_server_errors,
            max_body_bytes=max_body_bytes,
            max_response_bytes=max_response_bytes,
            save_headers=save_headers,
            on_event=on_event,
        )
        self.store = store

    async def begin(self, request: AsyncEngineRequest) -> Begin:
        """Decide what happens to a request before the handler. See
        :meth:`IdempotencyEngine.begin`."""
        started = self._start(request)
        if not isinstance(started, _Started):
            return started
        body = request.body()
        if inspect.isawaitable(body):
            body = await body
        if self._too_large(started, body):
            return PASS
        scope = request.scope()
        if inspect.isawaitable(scope):
            scope = await scope
        prepared = self._prepare(request, started, body, scope)
        claim = await self.store.claim(prepared.store_key, prepared.fingerprint, self.lock_timeout)
        return self._on_claim(started, prepared, claim)

    async def finish(self, ticket: Ticket, response: SavedResponse) -> None:
        """Save or release the record after the handler. See :meth:`IdempotencyEngine.finish`."""
        record = self._to_save(response)
        if record is None:
            await self.abort(ticket)
            return
        await self.store.complete(ticket.store_key, ticket.token, record, self.ttl)
        self._emit("saved", ticket.method, ticket.path, ticket.store_key, ticket.started)

    async def abort(self, ticket: Ticket) -> None:
        """Release the record after an exception. See :meth:`IdempotencyEngine.abort`."""
        await self.store.release(ticket.store_key, ticket.token)
        self._emit("released", ticket.method, ticket.path, ticket.store_key, ticket.started)
