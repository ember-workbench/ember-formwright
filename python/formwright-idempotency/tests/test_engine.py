"""The sync and the async engine with no framework: requirements FR-6 to FR-13 of the plan and
FR-4, FR-5 and FR-9 of the protocol. Each test runs on the two engines."""

from __future__ import annotations

import asyncio
import json
import logging
import time
from collections.abc import Callable
from dataclasses import dataclass, field
from datetime import timedelta
from typing import Any

import pytest

from formwright_idempotency import (
    AsyncEngineRequest,
    AsyncIdempotencyEngine,
    EngineRequest,
    IdempotencyEngine,
    IdempotencyEvent,
    Pass,
    Proceed,
    Respond,
    SavedResponse,
    store_key,
)
from formwright_idempotency.stores import AsyncMemoryStore, MemoryStore

KEY = "8e03978e-40d5-43e8-bc93-6894a57f9324"
DOCS = "https://ember-workbench.dev/formwright/guide/going-further/idempotency.md"


@dataclass
class Answer:
    status: int
    headers: dict[str, str]
    body: bytes
    replayed: bool

    def json(self) -> Any:
        return json.loads(self.body)


@dataclass
class Handler:
    """A handler that counts its calls and answers as the test asks."""

    status: Callable[[], int] = lambda: 201
    headers: dict[str, str] = field(default_factory=lambda: {"Content-Type": "application/json"})
    body: bytes | None = None
    throws: bool = False
    count: int = 0

    def __call__(self, request_body: bytes) -> SavedResponse:
        self.count += 1
        if self.throws:
            raise RuntimeError("boom")
        body = self.body
        if body is None:
            body = json.dumps({"id": 40 + self.count, "echo": request_body.decode()}).encode()
        return SavedResponse(self.status(), tuple(self.headers.items()), body)


class Driver:
    """Runs one request through an engine, as a middleware does."""

    def __init__(self, kind: str, handler: Handler, **options: Any) -> None:
        self.kind = kind
        self.handler = handler
        self.events: list[IdempotencyEvent] = []
        options.setdefault("on_event", self.events.append)
        if kind == "sync":
            options.setdefault("store", MemoryStore())
            self.engine: Any = IdempotencyEngine(**options)
        else:
            options.setdefault("store", AsyncMemoryStore())
            self.engine = AsyncIdempotencyEngine(**options)

    @property
    def types(self) -> list[str]:
        return [event.type for event in self.events]

    def send(
        self,
        body: bytes = b'{"sku":"TBL-OAK-180","qty":1}',
        *,
        method: str = "POST",
        path: str = "/orders",
        query: str = "",
        key: str | None = f'"{KEY}"',
        content_type: str | None = "application/json",
        content_length: int | None = None,
        user: str | None = None,
        authorization: str | None = None,
    ) -> Answer:
        from formwright_idempotency import default_scope

        fields: dict[str, Any] = {
            "method": method,
            "path": path,
            "target": f"{path}?{query}" if query else path,
            "key": key,
            "content_type": content_type,
            "content_length": content_length,
        }
        if self.kind == "sync":
            begin = self.engine.begin(
                EngineRequest(
                    **fields,
                    scope=lambda: default_scope(user, authorization),
                    body=lambda: body,
                )
            )
            return self._finish_sync(begin, body)

        async def scope() -> str:
            return default_scope(user, authorization)

        async def read() -> bytes:
            return body

        async def run() -> Answer:
            begin = await self.engine.begin(AsyncEngineRequest(**fields, scope=scope, body=read))
            return await self._finish_async(begin, body)

        return asyncio.run(run())

    def _answer(self, response: SavedResponse, replayed: bool = False) -> Answer:
        headers = {name.lower(): value for name, value in response.headers}
        return Answer(response.status, headers, response.body, replayed)

    def _finish_sync(self, begin: Any, body: bytes) -> Answer:
        if isinstance(begin, Pass):
            return self._answer(self.handler(body))
        if isinstance(begin, Respond):
            return self._answer(
                begin.response, begin.response.headers[-1] == ("idempotent-replayed", "true")
            )
        assert isinstance(begin, Proceed)
        try:
            response = self.handler(body)
        except Exception:
            self.engine.abort(begin.ticket)
            raise
        self.engine.finish(begin.ticket, response)
        return self._answer(response)

    async def _finish_async(self, begin: Any, body: bytes) -> Answer:
        if isinstance(begin, Pass):
            return self._answer(self.handler(body))
        if isinstance(begin, Respond):
            return self._answer(
                begin.response, begin.response.headers[-1] == ("idempotent-replayed", "true")
            )
        assert isinstance(begin, Proceed)
        try:
            response = self.handler(body)
        except Exception:
            await self.engine.abort(begin.ticket)
            raise
        await self.engine.finish(begin.ticket, response)
        return self._answer(response)


@pytest.fixture(params=["sync", "async"])
def kind(request: pytest.FixtureRequest) -> str:
    return str(request.param)


def make(kind: str, handler: Handler | None = None, **options: Any) -> Driver:
    return Driver(kind, handler or Handler(), **options)


def problem_type(answer: Answer) -> str:
    assert answer.headers["content-type"] == "application/problem+json"
    assert answer.headers["content-language"] == "en"
    return str(answer.json()["type"])


def test_a_new_key_runs_the_handler_one_time(kind: str) -> None:
    a = make(kind)
    answer = a.send()
    assert answer.status == 201
    assert not answer.replayed
    assert answer.json()["id"] == 41
    assert a.handler.count == 1
    assert a.types == ["claimed", "saved"]


def test_a_retry_gets_the_saved_response(kind: str) -> None:
    handler = Handler(headers={"Content-Type": "application/json", "Location": "/orders/41"})
    a = make(kind, handler)
    first = a.send()
    retry = a.send()
    assert retry.status == 201
    assert retry.replayed
    assert retry.headers["location"] == "/orders/41"
    assert retry.headers["idempotent-replayed"] == "true"
    assert retry.body == first.body
    assert handler.count == 1
    assert a.types[-1] == "replayed"


def test_in_progress_has_retry_after(kind: str) -> None:
    from formwright_idempotency import fingerprint

    store: Any = MemoryStore() if kind == "sync" else AsyncMemoryStore()
    body = b'{"sku":"TBL-OAK-180","qty":1}'
    sk = store_key("anonymous", "POST", "/orders", KEY)
    print_ = fingerprint("POST", "/orders", "application/json", body)
    claim = store.claim(sk, print_, 60)
    if kind == "async":
        asyncio.run(claim)
    a = make(kind, store=store)
    answer = a.send(body)
    assert answer.status == 409
    assert answer.headers["retry-after"] == "1"
    assert problem_type(answer) == f"{DOCS}#in-progress"
    assert a.handler.count == 0
    assert a.types == ["in-progress"]


def test_a_key_with_another_body_gets_422(kind: str) -> None:
    a = make(kind)
    a.send(b'{"qty":1}')
    reused = a.send(b'{"qty":2}')
    assert reused.status == 422
    assert problem_type(reused) == f"{DOCS}#key-reused"
    assert a.handler.count == 1


def test_another_query_string_is_another_fingerprint(kind: str) -> None:
    a = make(kind)
    a.send(query="draft=1")
    assert a.send(query="draft=2").status == 422


def test_a_required_route_refuses_a_request_with_no_key(kind: str) -> None:
    a = make(kind, required=["/payments"])
    answer = a.send(path="/payments", key=None)
    assert answer.status == 400
    assert problem_type(answer) == f"{DOCS}#missing-key"
    assert a.handler.count == 0
    assert a.types == ["missing-key"]
    assert a.events[0].store_key is None


def test_required_true_covers_each_route(kind: str) -> None:
    assert make(kind, required=True).send(key=None).status == 400


def test_required_as_a_function(kind: str) -> None:
    a = make(kind, required=lambda path, method: path.startswith("/pay") and method == "POST")
    assert a.send(path="/payments", key=None).status == 400
    assert a.send(path="/orders", key=None).status == 201


def test_the_required_hook_of_an_adapter(kind: str) -> None:
    a = make(kind)
    fields: dict[str, Any] = {"method": "POST", "path": "/x", "target": "/x", "key": None}
    if kind == "sync":
        begin = a.engine.begin(
            EngineRequest(
                **fields, scope=lambda: "anonymous", body=lambda: b"", required=lambda: True
            )
        )
    else:

        async def scope() -> str:
            return "anonymous"

        async def body() -> bytes:
            return b""

        begin = asyncio.run(
            a.engine.begin(
                AsyncEngineRequest(**fields, scope=scope, body=body, required=lambda: True)
            )
        )
    assert isinstance(begin, Respond)
    assert begin.response.status == 400


def test_required_does_not_take_a_string(kind: str) -> None:
    with pytest.raises(TypeError):
        make(kind, required="/payments")


def test_a_key_out_of_the_format_gets_400(kind: str) -> None:
    a = make(kind)
    answer = a.send(key='"abc"')
    assert answer.status == 400
    assert problem_type(answer) == f"{DOCS}#invalid-key"
    assert a.handler.count == 0


def test_a_route_that_is_not_required_runs_with_no_key(kind: str) -> None:
    a = make(kind)
    assert a.send(key=None).status == 201
    assert a.send(key=None).status == 201
    assert a.handler.count == 2
    assert a.types == []


def test_a_method_out_of_the_list_runs_with_no_protection(kind: str) -> None:
    a = make(kind)
    a.send(method="PUT")
    a.send(method="PUT")
    assert a.handler.count == 2


def test_the_methods_option_adds_a_method(kind: str) -> None:
    a = make(kind, methods=["post", "put"])
    a.send(method="PUT")
    assert a.send(method="put").replayed
    assert a.handler.count == 1


def test_a_key_is_scoped_to_the_user(kind: str) -> None:
    a = make(kind)
    a.send(user="a")
    assert not a.send(user="b").replayed
    assert a.send(user="a").replayed
    assert a.handler.count == 2


def test_a_key_is_scoped_to_the_authorization_header(kind: str) -> None:
    a = make(kind)
    a.send(authorization="Bearer a")
    a.send(authorization="Bearer b")
    assert a.handler.count == 2
    assert a.send(authorization="Bearer a").replayed


def test_a_key_is_scoped_to_the_method_and_the_path(kind: str) -> None:
    a = make(kind)
    a.send()
    a.send(path="/invoices")
    a.send(method="PATCH")
    assert a.handler.count == 3


@pytest.mark.parametrize("status", [500, 503, 408, 425, 429])
def test_a_server_error_releases_the_key(kind: str, status: int) -> None:
    statuses = [status, 201]
    a = make(kind, Handler(status=lambda: statuses.pop(0) if statuses else 201))
    assert a.send().status == status
    retry = a.send()
    assert retry.status == 201
    assert not retry.replayed
    assert a.handler.count == 2
    assert "released" in a.types


def test_an_exception_releases_the_key(kind: str) -> None:
    a = make(kind, Handler(throws=True))
    with pytest.raises(RuntimeError, match="boom"):
        a.send()
    with pytest.raises(RuntimeError, match="boom"):
        a.send()
    assert a.handler.count == 2
    assert a.types == ["claimed", "released", "claimed", "released"]


def test_save_server_errors_saves_a_500(kind: str) -> None:
    statuses = [500, 201]
    a = make(
        kind,
        Handler(status=lambda: statuses.pop(0) if statuses else 201),
        save_server_errors=True,
    )
    a.send()
    retry = a.send()
    assert retry.status == 500
    assert retry.replayed
    assert a.handler.count == 1


def test_save_server_errors_still_releases_a_429(kind: str) -> None:
    statuses = [429, 201]
    a = make(
        kind,
        Handler(status=lambda: statuses.pop(0) if statuses else 201),
        save_server_errors=True,
    )
    a.send()
    assert a.send().status == 201


def test_a_4xx_is_saved(kind: str) -> None:
    a = make(kind, Handler(status=lambda: 404))
    a.send()
    retry = a.send()
    assert retry.status == 404
    assert retry.replayed
    assert a.handler.count == 1


class Clock:
    def __init__(self) -> None:
        self.now = 1_000.0

    def __call__(self) -> float:
        return self.now


def test_a_record_expires_after_the_ttl(kind: str) -> None:
    clock = Clock()
    store: Any = MemoryStore(now=clock) if kind == "sync" else AsyncMemoryStore(now=clock)
    a = make(kind, store=store, ttl=1)
    a.send()
    clock.now += 1
    assert a.send().replayed
    clock.now += 0.001
    assert not a.send().replayed
    assert a.handler.count == 2


def test_the_ttl_takes_a_timedelta(kind: str) -> None:
    clock = Clock()
    store: Any = MemoryStore(now=clock) if kind == "sync" else AsyncMemoryStore(now=clock)
    a = make(kind, store=store, ttl=timedelta(minutes=1), lock_timeout=timedelta(seconds=5))
    a.send()
    clock.now += 61
    assert not a.send().replayed


class WorkerDied(BaseException):
    """The end of a worker process: no ``except Exception`` of a middleware sees it."""


def test_a_lock_expires_after_the_lock_timeout(kind: str) -> None:
    clock = Clock()
    store: Any = MemoryStore(now=clock) if kind == "sync" else AsyncMemoryStore(now=clock)
    handler = Handler()

    def status() -> int:
        if handler.count == 1:
            raise WorkerDied
        return 201

    handler.status = status
    a = make(kind, handler, store=store, lock_timeout=2)
    with pytest.raises(WorkerDied):
        a.send()
    clock.now += 2
    assert a.send().status == 409
    clock.now += 0.001
    retry = a.send()
    assert retry.status == 201
    assert not retry.replayed
    assert handler.count == 2


def test_a_replay_has_the_allowed_headers_and_never_set_cookie(kind: str) -> None:
    handler = Handler(
        headers={
            "Content-Type": "application/json",
            "Location": "/orders/41",
            "Set-Cookie": "session=abc",
            "X-Request-Id": "r1",
        }
    )
    a = make(kind, handler)
    a.send()
    retry = a.send()
    assert retry.headers["location"] == "/orders/41"
    assert "set-cookie" not in retry.headers
    assert "x-request-id" not in retry.headers


def test_save_headers_keeps_more_headers(kind: str) -> None:
    a = make(kind, Handler(headers={"X-Request-Id": "r1"}), save_headers=["X-Request-Id"])
    a.send()
    assert a.send().headers["x-request-id"] == "r1"


def test_a_response_over_max_response_bytes_replays_an_empty_body(kind: str) -> None:
    handler = Handler(body=b"x" * 2_000, headers={"Location": "/orders/41"})
    a = make(kind, handler, max_response_bytes=1_000)
    assert len(a.send().body) == 2_000
    retry = a.send()
    assert retry.status == 201
    assert retry.headers["location"] == "/orders/41"
    assert retry.body == b""


def test_a_body_over_max_body_bytes_has_no_protection(kind: str) -> None:
    a = make(kind, max_body_bytes=10)
    a.send(b'{"note":"a long body"}')
    a.send(b'{"note":"a long body"}')
    assert a.handler.count == 2
    assert a.types == ["too-large", "too-large"]


def test_a_content_length_over_max_body_bytes_has_no_protection(kind: str) -> None:
    a = make(kind, max_body_bytes=10)
    a.send(b"{}", content_length=11)
    a.send(b"{}", content_length=11)
    assert a.handler.count == 2
    assert a.types == ["too-large", "too-large"]


def test_the_handler_gets_the_body(kind: str) -> None:
    assert make(kind).send(b'{"qty":3}').json()["echo"] == '{"qty":3}'


def test_two_multipart_bodies_with_other_boundaries_are_one_request(kind: str) -> None:
    def form(boundary: str) -> bytes:
        return (
            f'--{boundary}\r\nContent-Disposition: form-data; name="qty"\r\n\r\n1\r\n'
            f"--{boundary}--\r\n"
        ).encode()

    a = make(kind)
    a.send(form("AAAA"), content_type="multipart/form-data; boundary=AAAA")
    retry = a.send(form("BBBB"), content_type="multipart/form-data; boundary=BBBB")
    assert retry.replayed
    assert a.handler.count == 1


def test_the_anonymous_scope_on_a_required_route_is_reported_one_time(kind: str) -> None:
    a = make(kind, required=["/payments", "/refunds"])
    a.send(path="/payments")
    a.send(path="/refunds")
    assert a.types.count("anonymous-scope") == 1


def test_an_optional_route_with_the_anonymous_scope_reports_nothing(kind: str) -> None:
    a = make(kind)
    a.send()
    assert "anonymous-scope" not in a.types


def test_a_required_route_with_a_user_reports_nothing(kind: str) -> None:
    a = make(kind, required=True)
    a.send(user="42")
    assert "anonymous-scope" not in a.types


def test_each_event_has_the_route_a_store_key_and_a_duration(kind: str) -> None:
    a = make(kind)
    started = time.perf_counter()
    a.send()
    elapsed = time.perf_counter() - started
    claimed, saved = a.events
    for event in (claimed, saved):
        assert event.method == "POST"
        assert event.path == "/orders"
        assert event.store_key == store_key("anonymous", "POST", "/orders", KEY)
    # The two events count from the start of the request, in seconds.
    assert 0 < claimed.duration < saved.duration <= elapsed


def test_the_default_on_event_writes_to_the_logging_module(
    kind: str, caplog: pytest.LogCaptureFixture
) -> None:
    a = make(kind, on_event=None, required=True, max_body_bytes=40)
    with caplog.at_level(logging.DEBUG, logger="formwright_idempotency"):
        a.send()
        a.send(b"x" * 41)
    records = [(r.levelname, r.getMessage()) for r in caplog.records]
    assert [level for level, _ in records] == ["WARNING", "DEBUG", "DEBUG", "WARNING"]
    assert records[0][1].startswith("POST /orders: a required route has the anonymous scope")
    assert records[1][1].startswith("claimed POST /orders")
    assert records[2][1].startswith("saved POST /orders")
    assert records[3][1] == (
        "POST /orders: the body is over max_body_bytes, so the request has no protection."
    )
    assert {r.name for r in caplog.records} == {"formwright_idempotency"}


def test_the_store_is_required(kind: str) -> None:
    engine: Any = IdempotencyEngine if kind == "sync" else AsyncIdempotencyEngine
    with pytest.raises(TypeError, match="store"):
        engine(store=None)


def test_the_engine_refuses_a_store_of_the_other_kind(kind: str) -> None:
    if kind == "sync":
        async_store: Any = AsyncMemoryStore()
        with pytest.raises(TypeError, match="async"):
            IdempotencyEngine(store=async_store)
    else:
        sync_store: Any = MemoryStore()
        with pytest.raises(TypeError, match="AsyncMemoryStore"):
            AsyncIdempotencyEngine(store=sync_store)
