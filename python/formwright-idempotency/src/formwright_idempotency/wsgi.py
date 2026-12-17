"""The WSGI middleware: Flask and each other WSGI app.

.. code-block:: python

    app.wsgi_app = IdempotencyMiddleware(app.wsgi_app, store=MemoryStore())

For Flask, :class:`formwright_idempotency.flask.Idempotency` adds the middleware and the
``@idempotent`` decorator.
"""

from __future__ import annotations

import io
from collections.abc import Callable, Generator, Iterable, Iterator
from http import HTTPStatus
from typing import Any
from urllib.parse import urlsplit

from ._paths import quote_path
from .engine import (
    EngineRequest,
    IdempotencyEngine,
    IdempotencyEvent,
    Pass,
    Required,
    Respond,
    Seconds,
    Ticket,
)
from .response import DEFAULTS
from .scope import default_scope
from .store import IdempotencyStore, SavedResponse

WSGIEnvironment = dict[str, Any]
"""A WSGI environ."""
StartResponse = Callable[..., Callable[[bytes], object]]
WSGIApplication = Callable[[WSGIEnvironment, StartResponse], Iterable[bytes]]

ScopeHook = Callable[[WSGIEnvironment], "str | None"]
"""Gives the principal of a request from its environ, for example the id of the user."""

EXCEPTION_KEY = "formwright_idempotency.exception"
"""An environ key. A framework that turns an exception of the handler into a 500 response sets
it, so that the middleware releases the record also with ``save_server_errors``. The Flask
helper sets it."""

NO_BODY = frozenset((101, 103, 204, 205, 304))
"""The statuses that have no body."""


def status_line(status: int) -> str:
    """Return the WSGI status line of a status, for example ``201 Created``."""
    try:
        return f"{status} {HTTPStatus(status).phrase}"
    except ValueError:
        return f"{status} Unknown"


def request_target(environ: WSGIEnvironment) -> tuple[str, str]:
    """Return the path and the target of a request, as the client sent them.

    The raw URI of the server (``RAW_URI`` of Gunicorn, ``REQUEST_URI`` of Werkzeug and uWSGI)
    comes first. Else the path is ``SCRIPT_NAME`` and ``PATH_INFO`` with percent-encoding.
    """
    raw = environ.get("RAW_URI") or environ.get("REQUEST_URI")
    if raw:
        if not raw.startswith("/"):
            parts = urlsplit(raw)
            raw = parts.path + (f"?{parts.query}" if parts.query else "")
        path, _, query = str(raw).partition("?")
    else:
        decoded = str(environ.get("SCRIPT_NAME", "")) + str(environ.get("PATH_INFO", ""))
        path = quote_path(decoded.encode("latin-1"))
        query = str(environ.get("QUERY_STRING", ""))
    return path, f"{path}?{query}" if query else path


class _Prefixed(io.RawIOBase):
    """A stream that gives the bytes that the middleware read, then the rest of the input."""

    def __init__(self, prefix: bytes, rest: Any) -> None:
        self._prefix = prefix
        self._offset = 0
        self._rest = rest

    def readable(self) -> bool:
        return True

    def readinto(self, buffer: Any) -> int:
        view = memoryview(buffer).cast("B")
        if self._offset < len(self._prefix):
            chunk = self._prefix[self._offset : self._offset + len(view)]
            self._offset += len(chunk)
        else:
            chunk = self._rest.read(len(view))
        view[: len(chunk)] = chunk
        return len(chunk)


def _read_up_to(stream: Any, wanted: int) -> bytes:
    """Read ``wanted`` bytes, or less when the stream ends."""
    chunks: list[bytes] = []
    size = 0
    while size < wanted:
        chunk = stream.read(wanted - size)
        if not chunk:
            break
        chunks.append(chunk)
        size += len(chunk)
    return b"".join(chunks)


def read_body(environ: WSGIEnvironment, limit: int) -> bytes:
    """Read the body, but stop after ``limit`` + 1 bytes, and put it back for the app."""
    stream = environ.get("wsgi.input")
    if stream is None:
        return b""
    length = _content_length(environ)
    if length is None and not environ.get("wsgi.input_terminated"):
        return b""
    body = _read_up_to(stream, limit + 1 if length is None else min(length, limit + 1))
    size = len(body)
    if size <= limit and (length is None or size >= length):
        environ["wsgi.input"] = io.BytesIO(body)
        if length is not None:
            environ["CONTENT_LENGTH"] = str(size)
    else:
        environ["wsgi.input"] = io.BufferedReader(_Prefixed(body, stream))
    return body


def _content_length(environ: WSGIEnvironment) -> int | None:
    value = str(environ.get("CONTENT_LENGTH") or "")
    return int(value) if value.isdigit() else None


def respond(start_response: StartResponse, response: SavedResponse) -> list[bytes]:
    """Write a replay or a problem."""
    headers = list(response.headers)
    body = b"" if response.status in NO_BODY else response.body
    if response.status not in NO_BODY:
        headers.append(("content-length", str(len(body))))
    start_response(status_line(response.status), headers)
    return [body]


class _Capture:
    """Keeps a copy of the response for the record, up to the limit + 1 byte."""

    def __init__(self, limit: int) -> None:
        self.limit = limit
        self.status = 500
        self.headers: list[tuple[str, str]] = []
        self.chunks: list[bytes] = []
        self.size = 0

    def add(self, chunk: bytes) -> None:
        if self.size <= self.limit:
            self.chunks.append(chunk[: self.limit + 1 - self.size])
            self.size += len(chunk)

    def saved(self) -> SavedResponse:
        return SavedResponse(self.status, tuple(self.headers), b"".join(self.chunks))


class _Body:
    """The response body of a claimed request. A server that closes it before it reads it
    still releases the record."""

    def __init__(
        self,
        middleware: IdempotencyMiddleware,
        ticket: Ticket,
        environ: WSGIEnvironment,
        result: Iterable[bytes],
        capture: _Capture,
    ) -> None:
        self._middleware = middleware
        self._ticket = ticket
        self._result = result
        self._chunks = middleware._stream(ticket, environ, result, capture)
        self._started = False

    def __iter__(self) -> Iterator[bytes]:
        self._started = True
        return self._chunks

    def close(self) -> None:
        if self._started:
            self._chunks.close()
            return
        try:
            self._middleware.engine.abort(self._ticket)
        finally:
            close = getattr(self._result, "close", None)
            if close is not None:
                close()


class IdempotencyMiddleware:
    """A WSGI middleware that runs each POST and PATCH with an Idempotency-Key one time.

    It reads the raw body, and the app still gets the same body. Use a blocking store:
    :class:`MemoryStore` for one process with threads, :class:`RedisStore`,
    :class:`SQLAlchemyStore` or :class:`DjangoStore` for more processes.

    :param app: The WSGI app.
    :param store: The store.
    :param scope: Gives the principal of a request from the environ. With no value, the scope
        is the SHA-256 of the Authorization header, else ``anonymous``.
    :param required_hook: An extra check of the route of a request: ``True`` when it needs a
        key. The Flask helper gives one for ``@idempotent``.

    The other options are the options of :class:`formwright_idempotency.IdempotencyEngine`.
    """

    # skillsaw-exempt CQ-PARAM: Public API. A change of the parameters breaks the callers.
    def __init__(
        self,
        app: WSGIApplication,
        *,
        store: IdempotencyStore,
        scope: ScopeHook | None = None,
        required_hook: Callable[[WSGIEnvironment], bool] | None = None,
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
        self.engine = IdempotencyEngine(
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
        self.required_hook = required_hook

    def __call__(self, environ: WSGIEnvironment, start_response: StartResponse) -> Iterable[bytes]:
        method = str(environ.get("REQUEST_METHOD", "GET")).upper()
        if method not in self.engine.methods:
            return self.app(environ, start_response)
        path, target = request_target(environ)
        hook = self.required_hook
        begin = self.engine.begin(
            EngineRequest(
                method=method,
                path=path,
                target=target,
                key=environ.get("HTTP_IDEMPOTENCY_KEY"),
                content_type=environ.get("CONTENT_TYPE") or None,
                content_length=_content_length(environ),
                required=None if hook is None else lambda: hook(environ),
                scope=lambda: default_scope(
                    None if self.scope_hook is None else self.scope_hook(environ),
                    environ.get("HTTP_AUTHORIZATION"),
                ),
                body=lambda: read_body(environ, self.engine.max_body_bytes),
            )
        )
        if isinstance(begin, Pass):
            return self.app(environ, start_response)
        if isinstance(begin, Respond):
            return respond(start_response, begin.response)

        capture = _Capture(self.engine.max_response_bytes)

        def capturing_start_response(
            status: str, headers: list[tuple[str, str]], exc_info: Any = None
        ) -> Callable[[bytes], object]:
            capture.status = int(status.split(" ", 1)[0])
            capture.headers = list(headers)
            write = (
                start_response(status, headers, exc_info)
                if exc_info
                else start_response(status, headers)
            )

            def capturing_write(data: bytes) -> object:
                capture.add(data)
                return write(data)

            return capturing_write

        try:
            result = self.app(environ, capturing_start_response)
        except BaseException:
            self.engine.abort(begin.ticket)
            raise
        return _Body(self, begin.ticket, environ, result, capture)

    def _stream(
        self, ticket: Ticket, environ: WSGIEnvironment, result: Iterable[bytes], capture: _Capture
    ) -> Generator[bytes, None, None]:
        # The newest chunk waits until the record is complete, so the client cannot see the end
        # of the response first. A retry after it then gets a replay, not a 409.
        finished = False
        try:
            held: bytes | None = None
            for chunk in result:
                capture.add(chunk)
                if held is not None:
                    yield held
                held = chunk
            if environ.get(EXCEPTION_KEY):
                self.engine.abort(ticket)
            else:
                self.engine.finish(ticket, capture.saved())
            finished = True
            if held is not None:
                yield held
        finally:
            if not finished:
                self.engine.abort(ticket)
            close = getattr(result, "close", None)
            if close is not None:
                close()
