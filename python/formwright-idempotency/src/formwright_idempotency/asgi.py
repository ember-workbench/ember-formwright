"""The ASGI middleware: FastAPI, Starlette and each other ASGI 3 app.

.. code-block:: python

    app = FastAPI()
    app.add_middleware(IdempotencyMiddleware, store=AsyncMemoryStore(), required=["/payments"])
"""

from __future__ import annotations

import inspect
from collections.abc import Awaitable, Callable, Iterable, MutableMapping
from typing import Any, NamedTuple

from ._paths import quote_path
from .engine import (
    AsyncEngineRequest,
    AsyncIdempotencyEngine,
    IdempotencyEvent,
    Pass,
    Required,
    Respond,
    Seconds,
    Ticket,
)
from .response import DEFAULTS
from .scope import default_scope
from .store import AsyncIdempotencyStore, SavedResponse

Scope = MutableMapping[str, Any]
"""An ASGI connection scope."""
Message = MutableMapping[str, Any]
"""An ASGI message."""
Receive = Callable[[], Awaitable[Message]]
Send = Callable[[Message], Awaitable[None]]
ASGIApp = Callable[[Scope, Receive, Send], Awaitable[None]]

ScopeHook = Callable[[Scope], "str | Awaitable[str | None] | None"]
"""Gives the principal of a request from its ASGI scope, for example the id of the user."""

NO_BODY = frozenset((101, 103, 204, 205, 304))
"""The statuses that have no body."""


class _Disconnected(Exception):
    """The client left before the end of the body."""


REPLAY_CHUNK = 65536
"""The app gets the body that the middleware read in messages of this size."""


class _Body:
    """Reads the request body for the engine, and gives the same bytes to the app.

    The body is in one buffer, and the engine hashes it in place. The app gets it in slices,
    and the buffer goes when the app has all of it. So a large upload costs one copy only.
    """

    def __init__(self, receive: Receive, limit: int) -> None:
        self._receive = receive
        self._limit = limit
        self._read = False
        self._buffer = bytearray()
        self._offset = 0
        self._replayed = False
        self._complete = False
        self._disconnect: Message | None = None

    async def read(self) -> bytearray:
        """Read the body, but stop after ``limit`` + 1 bytes: that is enough for too-large."""
        self._read = True
        while True:
            message = await self._receive()
            if message["type"] == "http.disconnect":
                self._disconnect = message
                raise _Disconnected
            self._buffer += message.get("body", b"")
            if not message.get("more_body", False):
                self._complete = True
                break
            if len(self._buffer) > self._limit:
                break
        return self._buffer

    async def receive(self) -> Message:
        """The ``receive`` of the app: the bytes that the middleware read, then the rest."""
        if self._read and not self._replayed:
            end = self._offset + REPLAY_CHUNK
            chunk = bytes(self._buffer[self._offset : end])
            self._offset = end
            last = self._offset >= len(self._buffer)
            if last:
                self._replayed = True
                self._buffer = bytearray()
            return {
                "type": "http.request",
                "body": chunk,
                "more_body": not last or not self._complete,
            }
        if self._disconnect is not None:
            return self._disconnect
        return await self._receive()


class _Response:
    """Sends the response of the app, and keeps a copy for the record.

    The middleware holds back the newest body message. The client cannot see the end of the
    response before the record is complete, so a retry after it gets a replay, not a 409.
    """

    def __init__(self, send: Send, limit: int) -> None:
        self._send = send
        self._limit = limit
        self._held: Message | None = None
        self._chunks: list[bytes] = []
        self._size = 0
        self.status = 500
        self.headers: list[tuple[str, str]] = []
        self.finished = False

    def saved(self) -> SavedResponse:
        # Over the limit, keep limit + 1 bytes only: the engine then saves an empty body.
        return SavedResponse(self.status, tuple(self.headers), b"".join(self._chunks))

    async def send(self, message: Message, finish: Callable[[], Awaitable[None]]) -> None:
        kind = message["type"]
        if kind == "http.response.start":
            self.status = int(message["status"])
            self.headers = [
                (bytes(name).decode("latin-1"), bytes(value).decode("latin-1"))
                for name, value in message.get("headers", [])
            ]
            await self._send(message)
            return
        if kind != "http.response.body":
            await self._send(message)
            return
        chunk = bytes(message.get("body", b""))
        if self._size <= self._limit:
            self._chunks.append(chunk[: self._limit + 1 - self._size])
            self._size += len(chunk)
        if message.get("more_body", False):
            if self._held is not None:
                await self._send(self._held)
            self._held = message
            return
        await finish()
        self.finished = True
        if self._held is not None:
            await self._send(self._held)
            self._held = None
        await self._send(message)


async def send_saved(send: Send, response: SavedResponse) -> None:
    """Send a replay or a problem."""
    headers = [
        (name.encode("latin-1"), value.encode("latin-1")) for name, value in response.headers
    ]
    body = b"" if response.status in NO_BODY else response.body
    if response.status not in NO_BODY:
        headers.append((b"content-length", str(len(body)).encode("ascii")))
    await send({"type": "http.response.start", "status": response.status, "headers": headers})
    await send({"type": "http.response.body", "body": body})


def request_target(scope: Scope) -> tuple[str, str]:
    """Return the path and the target of a request, as the client sent them (``raw_path``)."""
    raw = scope.get("raw_path")
    if raw:
        path = bytes(raw).split(b"?", 1)[0].decode("latin-1")
    else:
        path = quote_path(str(scope.get("root_path", "")) + str(scope["path"]))
    query = scope.get("query_string") or b""
    # The ASGI specification gives bytes. The test client of Django gives a string.
    query = query if isinstance(query, str) else bytes(query).decode("latin-1")
    return path, f"{path}?{query}" if query else path


class _RequestHeaders(NamedTuple):
    keys: list[str]
    content_type: str | None
    content_length: int | None
    authorization: str | None


def _read_headers(scope: Scope) -> _RequestHeaders:
    """Pick the headers that the engine needs from the ASGI scope."""
    keys: list[str] = []
    content_type: str | None = None
    content_length: int | None = None
    authorization: str | None = None
    for name, value in scope.get("headers", []):
        lower = bytes(name).lower()
        if lower == b"idempotency-key":
            keys.append(bytes(value).decode("latin-1"))
        elif lower == b"content-type":
            content_type = bytes(value).decode("latin-1")
        elif lower == b"content-length" and bytes(value).isdigit():
            content_length = int(value)
        elif lower == b"authorization":
            authorization = bytes(value).decode("latin-1")
    return _RequestHeaders(keys, content_type, content_length, authorization)


class IdempotencyMiddleware:
    """An ASGI middleware that runs each POST and PATCH with an Idempotency-Key one time.

    Put it in front of the routes, for example with ``app.add_middleware``. It reads the raw
    body, and the app still gets the same body. Use an async store: :class:`AsyncMemoryStore`
    for one process, :class:`AsyncRedisStore` or :class:`AsyncSQLAlchemyStore` for more.

    :param app: The ASGI app.
    :param store: The async store.
    :param scope: Gives the principal of a request from the ASGI scope, as a value or a
        coroutine. With no value, the scope is the SHA-256 of the Authorization header, else
        ``anonymous``. In Starlette, ``Request(scope)`` gives a request.

    The other options are the options of :class:`formwright_idempotency.IdempotencyEngine`.
    """

    # skillsaw-exempt CQ-PARAM: Public API. A change of the parameters breaks the callers.
    def __init__(
        self,
        app: ASGIApp,
        *,
        store: AsyncIdempotencyStore,
        scope: ScopeHook | None = None,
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
        self.app = app
        self.engine = AsyncIdempotencyEngine(
            store,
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
        self.scope_hook = scope

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] != "http" or str(scope["method"]).upper() not in self.engine.methods:
            await self.app(scope, receive, send)
            return
        headers = _read_headers(scope)
        path, target = request_target(scope)
        body = _Body(receive, self.engine.max_body_bytes)

        async def principal() -> str:
            user: str | None = None
            if self.scope_hook is not None:
                value = self.scope_hook(scope)
                user = await value if inspect.isawaitable(value) else value
            return default_scope(user, headers.authorization)

        try:
            begin = await self.engine.begin(
                AsyncEngineRequest(
                    method=str(scope["method"]),
                    path=path,
                    target=target,
                    key=", ".join(headers.keys) if headers.keys else None,
                    content_type=headers.content_type,
                    content_length=headers.content_length,
                    scope=principal,
                    body=body.read,
                )
            )
        except _Disconnected:
            await self.app(scope, body.receive, send)
            return
        if isinstance(begin, Pass):
            await self.app(scope, body.receive, send)
            return
        if isinstance(begin, Respond):
            await send_saved(send, begin.response)
            return

        await self._run_recorded(scope, body, send, begin.ticket)

    async def _run_recorded(self, scope: Scope, body: _Body, send: Send, ticket: Ticket) -> None:
        response = _Response(send, self.engine.max_response_bytes)

        async def finish() -> None:
            await self.engine.finish(ticket, response.saved())

        async def capture(message: Message) -> None:
            await response.send(message, finish)

        try:
            await self.app(scope, body.receive, capture)
        except BaseException:
            if not response.finished:
                await self.engine.abort(ticket)
            raise
        if not response.finished:
            await self.engine.abort(ticket)
