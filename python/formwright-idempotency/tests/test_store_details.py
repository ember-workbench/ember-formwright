"""What each store does beyond the shared suite: the sweep of the memory store, the record format
of Redis, the purge of the SQL stores, and the two migrations."""

from __future__ import annotations

import asyncio
import json
import shutil
import sys
import threading
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import pytest
from sqlalchemy import create_engine, inspect

from formwright_idempotency import Claimed, SavedResponse, sha256_hex
from formwright_idempotency.stores import MemoryStore, SQLAlchemyStore

from .support import POSTGRES_URL, REDIS_PREFIX, REDIS_URL

FP = sha256_hex("fp")
RESPONSE = SavedResponse(201, (("location", "/orders/41"),), b'{"id":41}')


class Clock:
    def __init__(self) -> None:
        self.now = 1_800_000_000.0

    def __call__(self) -> float:
        return self.now


def test_the_memory_store_drops_expired_records() -> None:
    clock = Clock()
    store = MemoryStore(now=clock)
    for i in range(10):
        store.claim(f"k{i}", FP, 1)
    assert len(store) == 10
    clock.now += 60
    store.claim("fresh", FP, 1)
    assert len(store) == 1


def test_the_memory_store_claims_each_contended_key_one_time() -> None:
    """The workers claim the same keys in the same order, so they contend for each key.

    The one key of the store suite does not always see a claim that is not atomic.
    """
    workers, keys = 8, 3_000
    store = MemoryStore()
    barrier = threading.Barrier(workers)

    def work() -> int:
        barrier.wait()
        return sum(isinstance(store.claim(f"k{i}", FP, 60), Claimed) for i in range(keys))

    interval = sys.getswitchinterval()
    sys.setswitchinterval(1e-6)
    try:
        with ThreadPoolExecutor(workers) as pool:
            claimed = [pool.submit(work) for _ in range(workers)]
            assert sum(future.result() for future in claimed) == keys
    finally:
        sys.setswitchinterval(interval)


def test_the_redis_store_needs_a_client_or_a_url() -> None:
    from formwright_idempotency.stores import AsyncRedisStore, RedisStore

    with pytest.raises(TypeError):
        RedisStore()
    with pytest.raises(TypeError):
        AsyncRedisStore()


if REDIS_URL:

    def test_the_redis_record_has_the_shared_json_shape() -> None:
        import redis

        from formwright_idempotency.stores import RedisStore

        client = redis.Redis.from_url(REDIS_URL)
        prefix = f"{REDIS_PREFIX}shape:"
        store = RedisStore(client, prefix=prefix)
        key = uuid.uuid4().hex
        claim = store.claim(key, FP, 60)
        assert isinstance(claim, Claimed)
        raw = client.get(prefix + key)
        assert raw is not None
        assert json.loads(raw) == {
            "v": 1,
            "state": "in-flight",
            "fingerprint": FP,
            "token": claim.token,
        }
        ttl = client.pttl(prefix + key)
        assert 59_000 < ttl <= 60_000
        store.complete(key, claim.token, RESPONSE, 3_600)
        raw = client.get(prefix + key)
        assert raw is not None
        assert json.loads(raw) == {
            "v": 1,
            "state": "completed",
            "fingerprint": FP,
            "token": claim.token,
            "response": {
                "status": 201,
                "headers": [["location", "/orders/41"]],
                "body": "eyJpZCI6NDF9",
            },
        }
        assert 3_599_000 < client.pttl(prefix + key) <= 3_600_000
        client.close()

    def test_a_completed_redis_record_with_no_headers_keeps_a_json_array() -> None:
        import redis

        from formwright_idempotency.stores import RedisStore

        client = redis.Redis.from_url(REDIS_URL)
        store = RedisStore(client, prefix=REDIS_PREFIX)
        key = uuid.uuid4().hex
        claim = store.claim(key, FP, 60)
        assert isinstance(claim, Claimed)
        store.complete(key, claim.token, SavedResponse(204), 60)
        raw = client.get(REDIS_PREFIX + key)
        assert raw is not None
        assert json.loads(raw)["response"] == {"status": 204, "headers": [], "body": ""}
        client.close()

    def test_a_record_that_another_language_wrote_gives_its_response() -> None:
        import redis

        from formwright_idempotency import Completed
        from formwright_idempotency.stores import RedisStore

        client = redis.Redis.from_url(REDIS_URL)
        key = uuid.uuid4().hex
        record = {
            "v": 1,
            "state": "completed",
            "fingerprint": FP,
            "token": "f/+token==",
            "response": {"status": 201, "headers": [["etag", '"1"']], "body": "eyJpZCI6NDF9"},
        }
        client.set(REDIS_PREFIX + key, json.dumps(record), px=60_000)
        store = RedisStore(client, prefix=REDIS_PREFIX)
        assert store.claim(key, FP, 60) == Completed(
            FP, SavedResponse(201, (("etag", '"1"'),), b'{"id":41}')
        )
        client.close()


def test_the_sqlalchemy_store_purges_expired_records(tmp_path: Path) -> None:
    clock = Clock()
    store = SQLAlchemyStore(create_engine(f"sqlite:///{tmp_path / 'p.sqlite3'}"), now=clock)
    store.create_table()
    for i in range(3):
        store.claim(f"{i:064d}", FP, 60)
    clock.now += 61
    store.claim(f"{9:064d}", FP, 60)
    assert store.purge() == 3
    assert store.purge() == 0


def test_the_async_sqlalchemy_store_purges_expired_records(tmp_path: Path) -> None:
    from sqlalchemy.ext.asyncio import create_async_engine

    from formwright_idempotency.stores import AsyncSQLAlchemyStore

    clock = Clock()

    async def run() -> tuple[int, int]:
        engine = create_async_engine(f"sqlite+aiosqlite:///{tmp_path / 'p.sqlite3'}")
        store = AsyncSQLAlchemyStore(engine, now=clock)
        await store.create_table()
        await store.claim(f"{1:064d}", FP, 60)
        clock.now += 61
        result = (await store.purge(), await store.purge())
        await engine.dispose()
        return result

    assert asyncio.run(run()) == (1, 0)


def test_on_conflict_needs_postgresql_or_sqlite() -> None:
    from sqlalchemy import create_mock_engine

    engine = create_mock_engine("mysql://", executor=lambda *args, **kwargs: None)
    with pytest.raises(ValueError, match="PostgreSQL or SQLite"):
        SQLAlchemyStore(engine, on_conflict=True)  # mock engines have a dialect, like Engine


def test_the_django_store_purges_expired_records(django_databases: list[str]) -> None:

    from formwright_idempotency.django.models import IdempotencyRecord
    from formwright_idempotency.stores import DjangoStore

    IdempotencyRecord.objects.all().delete()
    clock = Clock()
    store = DjangoStore(now=clock)
    store.claim(f"{1:064d}", FP, 60)
    clock.now += 61
    store.claim(f"{2:064d}", FP, 60)
    assert store.purge() == 1
    IdempotencyRecord.objects.all().delete()


def test_the_purge_command_deletes_only_the_expired_records(django_databases: list[str]) -> None:
    from io import StringIO

    from django.core.management import call_command

    from formwright_idempotency.django.models import IdempotencyRecord
    from formwright_idempotency.stores import DjangoStore

    IdempotencyRecord.objects.all().delete()
    # The command uses the real clock: the first record expired in 2001.
    DjangoStore(now=lambda: 1_000_000_000.0).claim(f"{1:064d}", FP, 60)
    DjangoStore().claim(f"{2:064d}", FP, 60)
    out = StringIO()
    call_command("purge_idempotency_records", stdout=out)
    assert out.getvalue() == "Deleted 1 expired idempotency records.\n"
    assert [record.pk for record in IdempotencyRecord.objects.all()] == [f"{2:064d}"]
    IdempotencyRecord.objects.all().delete()


COLUMNS = {
    "store_key": "CHAR(64)",
    "fingerprint": "CHAR(64)",
    "state": "VARCHAR(16)",
    "token": "VARCHAR(64)",
    "status": "INTEGER",
    "headers": "TEXT",
    "body": "BLOB",
    "expires_at": "BIGINT",
}


def _columns(url: str) -> dict[str, str]:
    engine = create_engine(url)
    columns = {
        column["name"]: str(column["type"]).upper()
        for column in inspect(engine).get_columns("idempotency_records")
    }
    engine.dispose()
    return columns


def test_the_django_migration_makes_the_table(django_databases: list[str]) -> None:
    from django.conf import settings

    assert _columns(f"sqlite:///{settings.DATABASES['default']['NAME']}") == COLUMNS


def test_the_django_model_has_no_change_without_a_migration(django_databases: list[str]) -> None:
    from io import StringIO

    from django.core.management import call_command

    out = StringIO()
    call_command("makemigrations", "formwright_idempotency", "--check", "--dry-run", stdout=out)
    assert "No changes detected" in out.getvalue()


def _alembic_upgrade(url: str, tmp_path: Path, schema: str | None = None) -> None:
    from alembic import command
    from alembic.config import Config

    import formwright_idempotency.migrations as migrations

    script = tmp_path / "alembic"
    (script / "versions").mkdir(parents=True)
    shutil.copy(
        Path(migrations.__file__).parent / "alembic_idempotency_records.py",
        script / "versions" / "0001_idempotency_records.py",
    )
    (script / "env.py").write_text(
        "from alembic import context\n"
        "from sqlalchemy import create_engine\n"
        f"engine = create_engine({url!r}"
        + (f", connect_args={{'options': '-csearch_path={schema}'}}" if schema else "")
        + ")\n"
        "with engine.connect() as connection:\n"
        "    context.configure(connection=connection)\n"
        "    with context.begin_transaction():\n"
        "        context.run_migrations()\n"
    )
    config = Config()
    config.set_main_option("script_location", str(script))
    command.upgrade(config, "head")
    command.downgrade(config, "base")
    command.upgrade(config, "head")


def test_the_alembic_script_makes_the_table(tmp_path: Path) -> None:
    url = f"sqlite:///{tmp_path / 'alembic.sqlite3'}"
    _alembic_upgrade(url, tmp_path)
    assert _columns(url) == COLUMNS
    indexes = inspect(create_engine(url)).get_indexes("idempotency_records")
    assert [index["column_names"] for index in indexes] == [["expires_at"]]


def test_the_alembic_table_is_the_table_of_the_store(tmp_path: Path) -> None:
    url = f"sqlite:///{tmp_path / 'alembic.sqlite3'}"
    _alembic_upgrade(url, tmp_path)
    store = SQLAlchemyStore(create_engine(url))
    claim = store.claim(sha256_hex("k"), FP, 60)
    assert isinstance(claim, Claimed)
    store.complete(sha256_hex("k"), claim.token, RESPONSE, 60)
    assert store.claim(sha256_hex("k"), FP, 60).response == RESPONSE


if POSTGRES_URL:

    def test_the_alembic_script_on_postgres(tmp_path: Path) -> None:
        import psycopg

        from .support import sqlalchemy_postgres_url

        schema = f"fw_idem_alembic_{uuid.uuid4().hex[:8]}"
        with psycopg.connect(POSTGRES_URL, autocommit=True) as connection:
            connection.execute(f'CREATE SCHEMA "{schema}"')
        try:
            url = sqlalchemy_postgres_url(POSTGRES_URL)
            _alembic_upgrade(url, tmp_path, schema)
            engine = create_engine(url, connect_args={"options": f"-csearch_path={schema}"})
            columns = {
                column["name"]: str(column["type"]).upper()
                for column in inspect(engine).get_columns("idempotency_records")
            }
            engine.dispose()
            assert columns == {**COLUMNS, "body": "BYTEA"}
        finally:
            with psycopg.connect(POSTGRES_URL, autocommit=True) as connection:
                connection.execute(f'DROP SCHEMA "{schema}" CASCADE')

    def test_the_django_migration_on_postgres(django_databases: list[str]) -> None:
        from django.db import connections

        with connections["postgres"].cursor() as cursor:
            cursor.execute(
                "select column_name, data_type, character_maximum_length, is_nullable"
                " from information_schema.columns where table_name = 'idempotency_records'"
                " and table_schema = current_schema() order by ordinal_position"
            )
            rows = cursor.fetchall()
        assert rows == [
            ("store_key", "character", 64, "NO"),
            ("fingerprint", "character", 64, "NO"),
            ("state", "character varying", 16, "NO"),
            ("token", "character varying", 64, "NO"),
            ("status", "integer", None, "YES"),
            ("headers", "text", None, "NO"),
            ("body", "bytea", None, "YES"),
            ("expires_at", "bigint", None, "NO"),
        ]
