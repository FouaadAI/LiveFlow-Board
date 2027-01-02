"""Lane C scan index: SQLite + FTS5 full-text search (plan SS6.3).

Every completed full-screen scan stores one row per text-bearing tile
(OCR text, heuristic kind, position) in the daemon's own SQLite index
in the runtime directory. The index is the ONLY persistent trace of a
scan: full text lives here and nowhere else, and frame bytes are
never written anywhere (Lane C privacy construction rule, mirroring
Lane A SS5.5).

Rotation: after each scan, if the database files exceed the cap
(default 1 GB, plan SS6.4) the oldest scans are deleted until the
index is back at or below 90 % of the cap, then the file is compacted
so the freed space is actually returned.
"""

from __future__ import annotations

import os
import re
import sqlite3
import threading
import time
from datetime import datetime, timezone
from pathlib import Path

INDEX_FILE_NAME = "lane_c_index.sqlite3"

#: Index size cap from the plan's storage budget (SS6.4).
DEFAULT_CAP_BYTES = 1_000_000_000

_TOKEN_RE = re.compile(r"[^\W_]+", re.UNICODE)


def _utc_iso(epoch: float) -> str:
    return datetime.fromtimestamp(epoch, timezone.utc).isoformat(timespec="milliseconds")


def _fts_query(raw: str) -> str | None:
    """Build a safe FTS5 MATCH expression from a free-text query.

    Every token is double-quoted (embedded quotes doubled), so user
    input can never inject FTS5 operators; tokens are AND-combined.
    Returns None when the query carries no searchable token.
    """
    tokens = _TOKEN_RE.findall(raw)
    if not tokens:
        return None
    return " AND ".join('"' + token.replace('"', '""') + '"' for token in tokens)


class ScanIndex:
    """Thread-safe scan index with size-capped rotation."""

    def __init__(self, db_path: Path, cap_bytes: int = DEFAULT_CAP_BYTES):
        if cap_bytes < 1:
            raise ValueError("cap_bytes must be positive")
        self._db_path = Path(db_path)
        self._cap_bytes = int(cap_bytes)
        self._lock = threading.Lock()
        self._conn: sqlite3.Connection | None = None

    # -- storage ---------------------------------------------------------

    def _connection(self) -> sqlite3.Connection:
        if self._conn is None:
            self._db_path.parent.mkdir(parents=True, exist_ok=True)
            conn = sqlite3.connect(
                str(self._db_path), check_same_thread=False, isolation_level=None
            )
            conn.execute("PRAGMA journal_mode=WAL")
            conn.execute(
                "CREATE TABLE IF NOT EXISTS scans ("
                " scan_id INTEGER PRIMARY KEY AUTOINCREMENT,"
                " ts REAL NOT NULL, ts_iso TEXT NOT NULL,"
                " frame_hash TEXT NOT NULL,"
                " tiles_total INTEGER NOT NULL, tiles_changed INTEGER NOT NULL)"
            )
            conn.execute(
                "CREATE TABLE IF NOT EXISTS tiles ("
                " id INTEGER PRIMARY KEY AUTOINCREMENT,"
                " scan_id INTEGER NOT NULL REFERENCES scans(scan_id),"
                " col INTEGER NOT NULL, row INTEGER NOT NULL,"
                " kind TEXT NOT NULL, text TEXT NOT NULL,"
                " confidence REAL, tile_hash TEXT NOT NULL)"
            )
            conn.execute(
                "CREATE INDEX IF NOT EXISTS tiles_by_scan ON tiles(scan_id)"
            )
            conn.execute(
                "CREATE VIRTUAL TABLE IF NOT EXISTS tiles_fts"
                " USING fts5(text)"
            )
            self._conn = conn
        return self._conn

    def add_scan(self, *, frame_hash: str, tiles_total: int, tiles_changed: int,
                 entries: list[dict], ts: float | None = None) -> int:
        """Store one scan and its tile entries; returns the scan_id.

        Each entry: {col, row, kind, text, confidence (float|None),
        tile_hash}. Rotation runs after the insert (see module docs).
        """
        ts = time.time() if ts is None else ts
        with self._lock:
            conn = self._connection()
            conn.execute("BEGIN")
            try:
                cursor = conn.execute(
                    "INSERT INTO scans (ts, ts_iso, frame_hash, tiles_total,"
                    " tiles_changed) VALUES (?, ?, ?, ?, ?)",
                    (ts, _utc_iso(ts), frame_hash, tiles_total, tiles_changed),
                )
                scan_id = int(cursor.lastrowid)
                for entry in entries:
                    cursor = conn.execute(
                        "INSERT INTO tiles (scan_id, col, row, kind, text,"
                        " confidence, tile_hash) VALUES (?, ?, ?, ?, ?, ?, ?)",
                        (scan_id, int(entry["col"]), int(entry["row"]),
                         str(entry["kind"]), str(entry["text"]),
                         entry.get("confidence"), str(entry["tile_hash"])),
                    )
                    conn.execute(
                        "INSERT INTO tiles_fts (rowid, text) VALUES (?, ?)",
                        (int(cursor.lastrowid), str(entry["text"])),
                    )
                conn.execute("COMMIT")
            except Exception:
                conn.execute("ROLLBACK")
                raise
            self._rotate_locked(conn)
            return scan_id

    def _rotate_locked(self, conn: sqlite3.Connection) -> None:
        """Delete oldest scans until the files fit 90 % of the cap."""
        if self.size_bytes <= self._cap_bytes:
            return
        target = int(self._cap_bytes * 0.9)
        # Deleting rows alone does not shrink the file, so rotate in
        # rounds: drop a batch of the oldest scans, compact (VACUUM),
        # then re-measure - until the files fit the target or nothing
        # is left to delete.
        for _round in range(100):
            if self.size_bytes <= target:
                return
            count = int(conn.execute("SELECT COUNT(*) FROM scans").fetchone()[0])
            if count == 0:
                return
            batch = max(1, count // 10)
            conn.execute(
                "DELETE FROM tiles_fts WHERE rowid IN"
                " (SELECT id FROM tiles WHERE scan_id IN"
                "  (SELECT scan_id FROM scans ORDER BY scan_id ASC LIMIT ?))",
                (batch,),
            )
            conn.execute(
                "DELETE FROM tiles WHERE scan_id IN"
                " (SELECT scan_id FROM scans ORDER BY scan_id ASC LIMIT ?)",
                (batch,),
            )
            conn.execute(
                "DELETE FROM scans WHERE scan_id IN"
                " (SELECT scan_id FROM scans ORDER BY scan_id ASC LIMIT ?)",
                (batch,),
            )
            conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
            conn.execute("VACUUM")
            conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")

    # -- reads -------------------------------------------------------------

    def search(self, query: str, limit: int = 20) -> list[dict]:
        """Full-text search over tile text, newest scan first.

        Returns result dicts in the screen_search_response shape:
        {scan_id, ts, tile{col,row}, kind, text_excerpt (<= 500)}.
        """
        match = _fts_query(query)
        if match is None:
            return []
        limit = max(1, min(int(limit), 1000))
        with self._lock:
            conn = self._connection()
            rows = conn.execute(
                "SELECT t.scan_id, s.ts_iso, t.col, t.row, t.kind, t.text"
                " FROM tiles_fts f JOIN tiles t ON t.id = f.rowid"
                " JOIN scans s ON s.scan_id = t.scan_id"
                " WHERE tiles_fts MATCH ?"
                " ORDER BY t.scan_id DESC, t.id DESC LIMIT ?",
                (match, limit),
            ).fetchall()
        return [
            {
                "scan_id": int(r[0]),
                "ts": str(r[1]),
                "tile": {"col": int(r[2]), "row": int(r[3])},
                "kind": str(r[4]),
                "text_excerpt": str(r[5])[:500],
            }
            for r in rows
        ]

    def latest_tiles(self) -> dict[tuple[int, int], dict]:
        """Tile entries of the most recent scan, keyed by (col, row).

        Lane C uses this to reuse unchanged tiles' findings across a
        daemon restart as well as within one run.
        """
        with self._lock:
            conn = self._connection()
            row = conn.execute(
                "SELECT scan_id FROM scans ORDER BY scan_id DESC LIMIT 1"
            ).fetchone()
            if row is None:
                return {}
            rows = conn.execute(
                "SELECT col, row, kind, text, confidence, tile_hash"
                " FROM tiles WHERE scan_id = ?", (int(row[0]),),
            ).fetchall()
        return {
            (int(r[0]), int(r[1])): {
                "col": int(r[0]), "row": int(r[1]), "kind": str(r[2]),
                "text": str(r[3]), "confidence": r[4],
                "tile_hash": str(r[5]),
            }
            for r in rows
        }

    @property
    def entries(self) -> int:
        """Number of stored tile rows."""
        with self._lock:
            if self._conn is None and not self._db_path.exists():
                return 0
            conn = self._connection()
            return int(conn.execute("SELECT COUNT(*) FROM tiles").fetchone()[0])

    @property
    def size_bytes(self) -> int:
        """On-disk size of the index (main file + WAL + shared memory)."""
        total = 0
        for suffix in ("", "-wal", "-shm"):
            try:
                total += os.path.getsize(str(self._db_path) + suffix)
            except OSError:
                pass
        return total

    def close(self) -> None:
        with self._lock:
            if self._conn is not None:
                try:
                    self._conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
                except sqlite3.Error:
                    pass  # closing must not fail on a checkpoint hiccup
                self._conn.close()
                self._conn = None
