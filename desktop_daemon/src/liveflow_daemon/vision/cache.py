"""Lane B result cache: hash-keyed, LRU, SQLite (plan SS6.2 step 1).

The cache key is the SHA-256 of the captured ROI raster (dimensions +
pixel format + bytes), so a pixel-identical screen region answers
from the cache without running OCR. Stored values are OCR RESULTS
(text + blocks) - never image bytes. The cache file lives in the
daemon runtime directory next to daemon.json.

Policy per plan: at most 500 entries, entries older than 30 days are
treated as misses, eviction is least-recently-used. Hit/miss counters
are exposed for the daemon status and the benchmark.
"""

from __future__ import annotations

import hashlib
import json
import sqlite3
import threading
import time
from pathlib import Path

from .frames import Frame
from .ocr import OcrResult

MAX_ENTRIES = 500
TTL_S = 30 * 24 * 3600

CACHE_FILE_NAME = "lane_b_cache.sqlite3"


def frame_cache_key(frame: Frame) -> str:
    digest = hashlib.sha256()
    digest.update(f"{frame.width}x{frame.height}:{frame.pixel_format}:".encode())
    digest.update(frame.pixels)
    return digest.hexdigest()


class ScreenResultCache:
    def __init__(self, db_path: Path, max_entries: int = MAX_ENTRIES,
                 ttl_s: float = TTL_S):
        self._db_path = Path(db_path)
        self._max_entries = max_entries
        self._ttl_s = ttl_s
        self._lock = threading.Lock()
        self._conn: sqlite3.Connection | None = None
        self.hits = 0
        self.misses = 0

    def _connection(self) -> sqlite3.Connection:
        if self._conn is None:
            self._db_path.parent.mkdir(parents=True, exist_ok=True)
            self._conn = sqlite3.connect(str(self._db_path), check_same_thread=False)
            self._conn.execute(
                "CREATE TABLE IF NOT EXISTS lane_b_cache ("
                " key TEXT PRIMARY KEY, result TEXT NOT NULL,"
                " created_at REAL NOT NULL, accessed_at REAL NOT NULL)"
            )
            self._conn.commit()
        return self._conn

    def get(self, key: str, now: float | None = None) -> OcrResult | None:
        now = time.time() if now is None else now
        with self._lock:
            conn = self._connection()
            row = conn.execute(
                "SELECT result, created_at FROM lane_b_cache WHERE key = ?",
                (key,),
            ).fetchone()
            if row is None or now - float(row[1]) > self._ttl_s:
                if row is not None:
                    conn.execute("DELETE FROM lane_b_cache WHERE key = ?", (key,))
                    conn.commit()
                self.misses += 1
                return None
            conn.execute(
                "UPDATE lane_b_cache SET accessed_at = ? WHERE key = ?",
                (now, key),
            )
            conn.commit()
            self.hits += 1
            return OcrResult.from_wire(json.loads(row[0]))

    def put(self, key: str, result: OcrResult, now: float | None = None) -> None:
        now = time.time() if now is None else now
        with self._lock:
            conn = self._connection()
            conn.execute(
                "INSERT OR REPLACE INTO lane_b_cache"
                " (key, result, created_at, accessed_at) VALUES (?, ?, ?, ?)",
                (key, json.dumps(result.to_wire()), now, now),
            )
            count = conn.execute("SELECT COUNT(*) FROM lane_b_cache").fetchone()[0]
            excess = int(count) - self._max_entries
            if excess > 0:
                conn.execute(
                    "DELETE FROM lane_b_cache WHERE key IN ("
                    " SELECT key FROM lane_b_cache"
                    " ORDER BY accessed_at ASC LIMIT ?)",
                    (excess,),
                )
            conn.commit()

    @property
    def entries(self) -> int:
        with self._lock:
            if self._conn is None and not self._db_path.exists():
                return 0
            conn = self._connection()
            return int(conn.execute("SELECT COUNT(*) FROM lane_b_cache").fetchone()[0])

    def close(self) -> None:
        with self._lock:
            if self._conn is not None:
                self._conn.close()
                self._conn = None
