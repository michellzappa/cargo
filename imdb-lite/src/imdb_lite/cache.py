"""Small persistent response cache for provider metadata."""

from __future__ import annotations

import json
import sqlite3
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any


@dataclass(frozen=True)
class CacheEntry:
    data: Any
    source: str
    retrieved_at: str
    expires_at: str
    stale: bool = False

    def is_fresh(self, now: datetime) -> bool:
        return _parse_time(self.expires_at) > now


class SQLiteCache:
    """Cache JSON payloads with their provider and retrieval time."""

    def __init__(self, path: str | Path):
        raw_path = str(path)
        self.path = ":memory:" if raw_path == ":memory:" else str(Path(path).expanduser())
        self._memory_connection = sqlite3.connect(":memory:") if self.path == ":memory:" else None
        if self._memory_connection is None:
            Path(self.path).parent.mkdir(parents=True, exist_ok=True)
        self._initialize()

    def _connect(self) -> sqlite3.Connection:
        if self._memory_connection is not None:
            return self._memory_connection
        return sqlite3.connect(self.path, timeout=5)

    def _close_if_file(self, connection: sqlite3.Connection) -> None:
        if self._memory_connection is None:
            connection.close()

    def _initialize(self) -> None:
        connection = self._connect()
        try:
            with connection:
                if self._memory_connection is None:
                    connection.execute("PRAGMA journal_mode=WAL")
                connection.execute(
                    """CREATE TABLE IF NOT EXISTS response_cache (
                        cache_key TEXT PRIMARY KEY,
                        source TEXT NOT NULL,
                        payload TEXT NOT NULL,
                        retrieved_at TEXT NOT NULL,
                        expires_at TEXT NOT NULL
                    )"""
                )
        finally:
            self._close_if_file(connection)

    def get(self, cache_key: str) -> CacheEntry | None:
        connection = self._connect()
        try:
            with connection:
                row = connection.execute(
                    "SELECT source, payload, retrieved_at, expires_at FROM response_cache WHERE cache_key = ?",
                    (cache_key,),
                ).fetchone()
        finally:
            self._close_if_file(connection)
        if row is None:
            return None
        return CacheEntry(
            data=json.loads(row[1]),
            source=row[0],
            retrieved_at=row[2],
            expires_at=row[3],
        )

    def put(
        self,
        cache_key: str,
        data: Any,
        source: str,
        ttl_seconds: int,
        now: datetime | None = None,
    ) -> CacheEntry:
        retrieved = _utc(now or datetime.now(timezone.utc))
        expires = _utc(_parse_time(retrieved) + timedelta(seconds=max(0, ttl_seconds)))
        payload = json.dumps(data, ensure_ascii=False, separators=(",", ":"))
        connection = self._connect()
        try:
            with connection:
                connection.execute(
                    """INSERT INTO response_cache(cache_key, source, payload, retrieved_at, expires_at)
                       VALUES (?, ?, ?, ?, ?)
                       ON CONFLICT(cache_key) DO UPDATE SET
                         source = excluded.source,
                         payload = excluded.payload,
                         retrieved_at = excluded.retrieved_at,
                         expires_at = excluded.expires_at""",
                    (cache_key, source, payload, retrieved, expires),
                )
        finally:
            self._close_if_file(connection)
        return CacheEntry(data, source, retrieved, expires)

    def close(self) -> None:
        if self._memory_connection is not None:
            self._memory_connection.close()
            self._memory_connection = None


def _utc(value: datetime) -> str:
    return value.astimezone(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


def _parse_time(value: str | datetime) -> datetime:
    if isinstance(value, datetime):
        return value.astimezone(timezone.utc)
    return datetime.fromisoformat(value.replace("Z", "+00:00")).astimezone(timezone.utc)
