"""One store suite for each store (FR-8 of the protocol, FR-14 of the plan).

Each store runs the same cases: memory, Redis, SQLAlchemy and the Django ORM, in their sync and
async forms. A store with a fake clock also runs the cases at the exact expiry time.
"""

from __future__ import annotations

import asyncio
import threading
import time
import uuid
from collections.abc import Awaitable, Callable, Iterator
from contextlib import AbstractContextManager, contextmanager
from dataclasses import dataclass
from pathlib import Path
from typing import Any, TypeVar

import pytest

from formwright_idempotency import Claim, Claimed, Completed, InFlight, SavedResponse, sha256_hex

from .support import POSTGRES_URL, REDIS_PREFIX, REDIS_URL, sqlalchemy_postgres_url

T = TypeVar("T")

# Fingerprints are 64 hex characters, as the engine makes them. The SQL stores keep char(64).
FP = sha256_hex("fp")
OTHER = sha256_hex("other")
NEW = sha256_hex("new")

RESPONSE = SavedResponse(
    201,
    (
        ("content-type", "application/json"),
        ("location", "/orders/41"),
        ("link", "</a>; rel=a"),
        ("link", "</b>; rel=b"),
    ),
    b'{"id":41}\x00\xff',
)


class FakeClock:
    """A clock in seconds that moves only when a test moves it."""

    def __init__(self) -> None:
        self.now = 1_800_000_000.0

    def __call__(self) -> float:
        return self.now


@dataclass
class Subject:
    """One store under test, with blocking calls also for an async store."""

    claim: Callable[[str, str, float], Claim]
    complete: Callable[[str, str, SavedResponse, float], None]
    release: Callable[[str, str], None]
    concurrent_claims: Callable[[str, int], list[Claim]]
    advance: Callable[[float], None]
    unit: float
    """A lock timeout and a ttl for the cases, in seconds."""


def _sync_subject(store: Any, clock: FakeClock | None, unit: float, threads: Any) -> Subject:
    def concurrent(key: str, count: int) -> list[Claim]:
        barrier = threading.Barrier(count)
        results: list[Claim] = []
        lock = threading.Lock()

        def run() -> None:
            barrier.wait()
            try:
                result = store.claim(key, FP, 60)
                with lock:
                    results.append(result)
            finally:
                threads()

        workers = [threading.Thread(target=run) for _ in range(count)]
        for worker in workers:
            worker.start()
        for worker in workers:
            worker.join()
        return results

    return Subject(
        claim=store.claim,
        complete=store.complete,
        release=store.release,
        concurrent_claims=concurrent,
        advance=_advance(clock),
        unit=unit,
    )


def _async_subject(
    store: Any, clock: FakeClock | None, unit: float, loop: asyncio.AbstractEventLoop
) -> Subject:
    def run(awaitable: Awaitable[T]) -> T:
        return loop.run_until_complete(awaitable)

    def concurrent(key: str, count: int) -> list[Claim]:
        async def all_claims() -> list[Claim]:
            return list(await asyncio.gather(*(store.claim(key, FP, 60) for _ in range(count))))

        return run(all_claims())

    return Subject(
        claim=lambda key, fingerprint, lock: run(store.claim(key, fingerprint, lock)),
        complete=lambda key, token, response, ttl: run(store.complete(key, token, response, ttl)),
        release=lambda key, token: run(store.release(key, token)),
        concurrent_claims=concurrent,
        advance=_advance(clock),
        unit=unit,
    )


def _advance(clock: FakeClock | None) -> Callable[[float], None]:
    def advance(seconds: float) -> None:
        if clock is None:
            time.sleep(seconds)
        else:
            clock.now += seconds

    return advance


def _nothing() -> None:
    return None


@contextmanager
def _loop() -> Iterator[asyncio.AbstractEventLoop]:
    loop = asyncio.new_event_loop()
    try:
        yield loop
    finally:
        loop.close()


# Each factory makes a store and a subject, and removes the store at the end. ``exact`` marks a
# store with a fake clock, which also runs the cases at the exact expiry time.


@contextmanager
def memory(tmp: Path) -> Iterator[Subject]:
    from formwright_idempotency.stores import MemoryStore

    clock = FakeClock()
    yield _sync_subject(MemoryStore(now=clock), clock, 60, _nothing)


@contextmanager
def async_memory(tmp: Path) -> Iterator[Subject]:
    from formwright_idempotency.stores import AsyncMemoryStore

    clock = FakeClock()
    with _loop() as loop:
        yield _async_subject(AsyncMemoryStore(now=clock), clock, 60, loop)


@contextmanager
def redis_sync(tmp: Path) -> Iterator[Subject]:
    import redis

    from formwright_idempotency.stores import RedisStore

    client = redis.Redis.from_url(str(REDIS_URL))
    try:
        yield _sync_subject(RedisStore(client, prefix=REDIS_PREFIX), None, 0.4, _nothing)
    finally:
        client.close()


@contextmanager
def redis_async(tmp: Path) -> Iterator[Subject]:
    import redis.asyncio

    from formwright_idempotency.stores import AsyncRedisStore

    with _loop() as loop:
        client = redis.asyncio.Redis.from_url(str(REDIS_URL))
        try:
            yield _async_subject(AsyncRedisStore(client, prefix=REDIS_PREFIX), None, 0.4, loop)
        finally:
            loop.run_until_complete(client.aclose())


@contextmanager
def redis_url(tmp: Path) -> Iterator[Subject]:
    from formwright_idempotency.stores import RedisStore

    store = RedisStore(url=str(REDIS_URL), prefix=REDIS_PREFIX)
    yield _sync_subject(store, None, 0.4, _nothing)


def _sqlalchemy(url: str, *, on_conflict: bool | None = None, **engine: Any) -> Any:
    from sqlalchemy import create_engine

    from formwright_idempotency.stores import SQLAlchemyStore

    clock = FakeClock()
    store = SQLAlchemyStore(create_engine(url, **engine), now=clock, on_conflict=on_conflict)
    store.create_table()
    return store, clock


@contextmanager
def sqlalchemy_sqlite(tmp: Path) -> Iterator[Subject]:
    store, clock = _sqlalchemy(f"sqlite:///{tmp / 'store.sqlite3'}", connect_args={"timeout": 30})
    try:
        yield _sync_subject(store, clock, 60, _nothing)
    finally:
        store.engine.dispose()


@contextmanager
def sqlalchemy_sqlite_portable(tmp: Path) -> Iterator[Subject]:
    store, clock = _sqlalchemy(
        f"sqlite:///{tmp / 'store.sqlite3'}", on_conflict=False, connect_args={"timeout": 30}
    )
    try:
        yield _sync_subject(store, clock, 60, _nothing)
    finally:
        store.engine.dispose()


@contextmanager
def sqlalchemy_postgres(tmp: Path) -> Iterator[Subject]:
    store, clock = _sqlalchemy(
        sqlalchemy_postgres_url(str(POSTGRES_URL)),
        connect_args={"options": f"-csearch_path={_schema()}"},
        pool_size=10,
        max_overflow=50,
    )
    try:
        _clear_table(store)
        yield _sync_subject(store, clock, 60, _nothing)
    finally:
        store.engine.dispose()


@contextmanager
def sqlalchemy_postgres_portable(tmp: Path) -> Iterator[Subject]:
    store, clock = _sqlalchemy(
        sqlalchemy_postgres_url(str(POSTGRES_URL)),
        on_conflict=False,
        connect_args={"options": f"-csearch_path={_schema()}"},
        pool_size=10,
        max_overflow=50,
    )
    try:
        _clear_table(store)
        yield _sync_subject(store, clock, 60, _nothing)
    finally:
        store.engine.dispose()


def _clear_table(store: Any) -> None:
    from sqlalchemy import delete

    with store.engine.begin() as connection:
        connection.execute(delete(store.table))


def _async_sqlalchemy(
    url: str, loop: asyncio.AbstractEventLoop, *, on_conflict: bool | None = None, **engine: Any
) -> Any:
    from sqlalchemy.ext.asyncio import create_async_engine

    from formwright_idempotency.stores import AsyncSQLAlchemyStore

    clock = FakeClock()
    store = AsyncSQLAlchemyStore(
        create_async_engine(url, **engine), now=clock, on_conflict=on_conflict
    )
    loop.run_until_complete(store.create_table())
    return store, clock


@contextmanager
def async_sqlalchemy_sqlite(tmp: Path) -> Iterator[Subject]:
    with _loop() as loop:
        store, clock = _async_sqlalchemy(
            f"sqlite+aiosqlite:///{tmp / 'store.sqlite3'}", loop, connect_args={"timeout": 30}
        )
        try:
            yield _async_subject(store, clock, 60, loop)
        finally:
            loop.run_until_complete(store.engine.dispose())


@contextmanager
def async_sqlalchemy_postgres(tmp: Path) -> Iterator[Subject]:
    with _loop() as loop:
        store, clock = _async_sqlalchemy(
            sqlalchemy_postgres_url(str(POSTGRES_URL)),
            loop,
            connect_args={"options": f"-csearch_path={_schema()}"},
            pool_size=10,
            max_overflow=50,
        )
        try:
            yield _async_subject(store, clock, 60, loop)
        finally:
            loop.run_until_complete(store.engine.dispose())


_SCHEMA: list[str] = []


def _schema() -> str:
    return _SCHEMA[0]


def _django(alias: str) -> Callable[[Path], AbstractContextManager[Subject]]:
    @contextmanager
    def factory(tmp: Path) -> Iterator[Subject]:
        from django.db import connections

        from formwright_idempotency.django.models import IdempotencyRecord
        from formwright_idempotency.stores import DjangoStore

        IdempotencyRecord.objects.using(alias).all().delete()
        clock = FakeClock()
        store = DjangoStore(using=alias, now=clock)
        try:
            yield _sync_subject(store, clock, 60, connections.close_all)
        finally:
            connections.close_all()

    return factory


FACTORIES: dict[str, Callable[[Path], AbstractContextManager[Subject]]] = {
    "memory": memory,
    "async-memory": async_memory,
    "sqlalchemy-sqlite": sqlalchemy_sqlite,
    "sqlalchemy-sqlite-portable": sqlalchemy_sqlite_portable,
    "async-sqlalchemy-sqlite": async_sqlalchemy_sqlite,
    "django-sqlite": _django("default"),
}
"""Each store with a fake clock."""

REAL_CLOCK: dict[str, Callable[[Path], AbstractContextManager[Subject]]] = {}
"""Each store that keeps the time itself: Redis."""

if REDIS_URL:
    REAL_CLOCK["redis"] = redis_sync
    REAL_CLOCK["redis-url"] = redis_url
    REAL_CLOCK["async-redis"] = redis_async
if POSTGRES_URL:
    FACTORIES["sqlalchemy-postgres"] = sqlalchemy_postgres
    FACTORIES["sqlalchemy-postgres-portable"] = sqlalchemy_postgres_portable
    FACTORIES["async-sqlalchemy-postgres"] = async_sqlalchemy_postgres
    FACTORIES["django-postgres"] = _django("postgres")


def _subject(request: pytest.FixtureRequest, tmp_path: Path) -> Iterator[Subject]:
    name = str(request.param)
    if "postgres" in name:
        _SCHEMA[:] = [request.getfixturevalue("postgres_schema")]
    if name.startswith("django"):
        request.getfixturevalue("django_databases")
    factory = FACTORIES.get(name) or REAL_CLOCK[name]
    with factory(tmp_path) as subject:
        yield subject


@pytest.fixture(params=[*FACTORIES, *REAL_CLOCK])
def store(request: pytest.FixtureRequest, tmp_path: Path) -> Iterator[Subject]:
    """Each store."""
    yield from _subject(request, tmp_path)


@pytest.fixture(params=list(FACTORIES))
def exact_store(request: pytest.FixtureRequest, tmp_path: Path) -> Iterator[Subject]:
    """Each store with a fake clock."""
    yield from _subject(request, tmp_path)


def key() -> str:
    return uuid.uuid4().hex + uuid.uuid4().hex


def claimed(claim: Claim) -> Claimed:
    assert isinstance(claim, Claimed), claim
    return claim


def test_the_first_claim_wins(store: Subject) -> None:
    k = key()
    first = claimed(store.claim(k, FP, store.unit))
    assert first.token
    assert store.claim(k, FP, store.unit) == InFlight(FP)
    assert store.claim(k, OTHER, store.unit) == InFlight(FP)


def test_a_completed_record_gives_its_response_and_its_fingerprint(store: Subject) -> None:
    k = key()
    claim = claimed(store.claim(k, FP, store.unit))
    store.complete(k, claim.token, RESPONSE, 86_400)
    assert store.claim(k, OTHER, store.unit) == Completed(FP, RESPONSE)


def test_a_response_with_no_header_and_no_body(store: Subject) -> None:
    k = key()
    claim = claimed(store.claim(k, FP, store.unit))
    store.complete(k, claim.token, SavedResponse(204), 86_400)
    assert store.claim(k, FP, store.unit) == Completed(FP, SavedResponse(204))


def test_a_release_lets_the_next_request_claim_the_key(store: Subject) -> None:
    k = key()
    claim = claimed(store.claim(k, FP, store.unit))
    store.release(k, claim.token)
    again = claimed(store.claim(k, OTHER, store.unit))
    assert again.token != claim.token


def test_a_lock_expires_after_the_lock_timeout(store: Subject) -> None:
    k = key()
    first = claimed(store.claim(k, FP, store.unit))
    store.advance(store.unit * 0.75)
    assert store.claim(k, FP, store.unit) == InFlight(FP)
    store.advance(store.unit * 0.5)
    assert claimed(store.claim(k, OTHER, store.unit)).token != first.token


def test_a_record_expires_after_the_ttl(store: Subject) -> None:
    k = key()
    claim = claimed(store.claim(k, FP, store.unit))
    store.complete(k, claim.token, RESPONSE, store.unit)
    store.advance(store.unit * 0.75)
    assert store.claim(k, FP, store.unit) == Completed(FP, RESPONSE)
    store.advance(store.unit * 0.5)
    claimed(store.claim(k, FP, store.unit))


def test_an_old_token_cannot_complete_or_release_a_newer_claim(store: Subject) -> None:
    k = key()
    old = claimed(store.claim(k, FP, store.unit))
    store.advance(store.unit * 1.5)
    claimed(store.claim(k, NEW, store.unit))
    store.complete(k, old.token, RESPONSE, 86_400)
    store.release(k, old.token)
    assert store.claim(k, FP, store.unit) == InFlight(NEW)


def test_a_token_works_only_for_the_key_of_its_claim(store: Subject) -> None:
    first, second = key(), key()
    claim = claimed(store.claim(first, FP, store.unit))
    claimed(store.claim(second, NEW, store.unit))
    store.complete(second, claim.token, RESPONSE, 86_400)
    store.release(second, claim.token)
    assert store.claim(first, FP, store.unit) == InFlight(FP)
    assert store.claim(second, FP, store.unit) == InFlight(NEW)


def test_a_completed_record_cannot_be_released_or_completed_again(store: Subject) -> None:
    k = key()
    claim = claimed(store.claim(k, FP, store.unit))
    store.complete(k, claim.token, RESPONSE, 86_400)
    store.release(k, claim.token)
    store.complete(k, claim.token, SavedResponse(500), 86_400)
    assert store.claim(k, FP, store.unit) == Completed(FP, RESPONSE)


def test_a_call_for_a_key_with_no_record_does_nothing(store: Subject) -> None:
    k = key()
    store.complete(k, "token", RESPONSE, 86_400)
    store.release(k, "token")
    claimed(store.claim(k, FP, store.unit))


def test_50_concurrent_claims_give_one_claimed(store: Subject) -> None:
    results = store.concurrent_claims(key(), 50)
    assert len(results) == 50
    assert sum(isinstance(r, Claimed) for r in results) == 1
    assert all(r == InFlight(FP) for r in results if not isinstance(r, Claimed))


def test_a_lock_is_live_at_its_exact_expiry_time(exact_store: Subject) -> None:
    k = key()
    claimed(exact_store.claim(k, FP, 60))
    exact_store.advance(60)
    assert exact_store.claim(k, FP, 60) == InFlight(FP)
    exact_store.advance(0.001)
    claimed(exact_store.claim(k, FP, 60))


def test_a_record_is_live_at_its_exact_expiry_time(exact_store: Subject) -> None:
    k = key()
    claim = claimed(exact_store.claim(k, FP, 60))
    exact_store.complete(k, claim.token, RESPONSE, 86_400)
    exact_store.advance(86_400)
    assert exact_store.claim(k, FP, 60) == Completed(FP, RESPONSE)
    exact_store.advance(0.001)
    claimed(exact_store.claim(k, FP, 60))
