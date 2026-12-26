"""LiveFlow OS - modules/quick_finder.py

Phase 8: "Was habe ich verlegt?"-Schnellmerker.

Save item + storage place via voice or touch (e.g. "Merke: Reisepass in der
blauen Mappe"), answer queries ("Wo liegt der Reisepass?") instantly per
voice + large display. Local SQLite storage in its own DB file
(kids/quickfinder-style; isolated, own table, FTS-like LIKE search).

Rules honored: i18n spoken parity, offline normal state, PanicStop-safe
(no runtime resources), parameterized SQL only, no personal-data exports.
"""

from __future__ import annotations

import re
import sqlite3
import threading
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple


def _utcnow_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


# voice parse patterns (de/en/ar minimal, FastRouter-style)
RE_REMEMBER = re.compile(
    r"\b(?:merke|notiere|remember)\b[:,]?\s*(?P<item>.+?)\s+"
    r"(?:in|im|am|on|في)\s+(?:(?:der|die|das|den|dem|the|a|an)\s+)?"
    r"(?P<place>.+)",
    re.IGNORECASE)
RE_QUERY = re.compile(
    r"\bwo\s+(?:liegt|ist|steckt)\s+(?:(?:der|die|das|den|dem|the)\s+)?"
    r"(?P<item>[^?]+?)\s*\??\s*$",
    re.IGNORECASE)
RE_FIND = re.compile(r"\b(?:find|finde|where|wo)\b", re.IGNORECASE)


class QuickFinder:
    """Item-place memory with voice/text query interface."""

    def __init__(self, db_path: Optional[Path] = None, voice: Any = None,
                 announce_lang: str = "de") -> None:
        self.db_path = Path(db_path) if db_path else Path("storage/quickfinder.db")
        self.voice = voice
        self.announce_lang = announce_lang
        self._lock = threading.Lock()
        self._ensure_schema()

    def _connect(self) -> sqlite3.Connection:
        conn = sqlite3.connect(str(self.db_path))
        conn.execute("PRAGMA foreign_keys=ON")
        return conn

    def _ensure_schema(self) -> None:
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        with self._lock, self._connect() as conn:
            conn.execute("""
                CREATE TABLE IF NOT EXISTS remembered_items (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    item TEXT NOT NULL,
                    place TEXT NOT NULL,
                    lang_code TEXT DEFAULT 'de',
                    created_at TEXT NOT NULL,
                    UNIQUE(item)
                )
            """)

    # ------------------------------------------------------------------
    def remember(self, item: str, place: str,
                 lang_code: str = "de") -> Dict[str, Any]:
        """Store one item -> place (upsert: re-remembering updates place)."""
        item = (item or "").strip()
        place = (place or "").strip()
        if not item or len(item) > 120:
            raise ValueError("item must be a non-empty string (max 120)")
        if not place or len(place) > 200:
            raise ValueError("place must be a non-empty string (max 200)")
        with self._lock, self._connect() as conn:
            conn.execute(
                "INSERT INTO remembered_items(item, place, lang_code, created_at) "
                "VALUES(?,?,?,?) "
                "ON CONFLICT(item) DO UPDATE SET place=excluded.place, "
                "lang_code=excluded.lang_code, created_at=excluded.created_at",
                (item, place, (lang_code or "de")[:12], _utcnow_iso()))
        spoken = f"{i18n_t('finder.saved')}: {item}, {place}"
        if self.voice:
            try:
                self.voice.announce(spoken)
            except Exception:
                pass
        return {"ok": True, "item": item, "place": place, "spoken": spoken}

    def parse_and_remember(self, text: str,
                           lang_code: str = "de") -> Dict[str, Any]:
        """Voice parse one 'Merke: X in Y' utterance."""
        m = RE_REMEMBER.search((text or "").strip())
        if not m:
            return {"ok": False, "reason": "no_remember_pattern"}
        return self.remember(m.group("item").strip(" .,"),
                             m.group("place").strip(" .,"), lang_code)

    # ------------------------------------------------------------------
    def where(self, item: str) -> Dict[str, Any]:
        """Answer 'Wo liegt X?': exact match, then LIKE fallback."""
        needle = (item or "").strip().strip("?")
        if not needle:
            raise ValueError("item required")
        with self._lock, self._connect() as conn:
            row = conn.execute(
                "SELECT place FROM remembered_items WHERE item = ?",
                (needle,)).fetchone()
            if row is None:
                rows = conn.execute(
                    "SELECT item, place FROM remembered_items "
                    "WHERE item LIKE ? ORDER BY created_at DESC LIMIT 3",
                    (f"%{needle}%",)).fetchall()
        spoken: Optional[str] = None
        if row:
            spoken = f"{needle}: {row[0]}"
            return {"ok": True, "item": needle, "place": row[0],
                    "spoken": spoken}
        if rows:
            cands = [f"{i}: {p}" for i, p in rows]
            return {"ok": False, "reason": "not_exact",
                    "candidates": [{"item": i, "place": p} for i, p in rows],
                    "spoken": "; ".join(cands)}
        return {"ok": False, "reason": "unknown_item",
                "spoken": f"{needle} nicht gemerkt"}

    def parse_and_query(self, text: str) -> Dict[str, Any]:
        """Voice parse one 'Wo liegt X?' question."""
        m = RE_QUERY.search((text or "").strip())
        if not m:
            return {"ok": False, "reason": "no_query_pattern"}
        return self.where(m.group("item"))

    def list_all(self, limit: int = 50) -> List[Tuple[str, str]]:
        with self._lock, self._connect() as conn:
            rows = conn.execute(
                "SELECT item, place FROM remembered_items "
                "ORDER BY created_at DESC LIMIT ?", (int(limit),)).fetchall()
        return rows

    def forget(self, item: str) -> bool:
        with self._lock, self._connect() as conn:
            cur = conn.execute("DELETE FROM remembered_items WHERE item = ?",
                               ((item or "").strip(),))
            return cur.rowcount > 0


def i18n_t(key: str, lang: str = "de") -> str:
    from modules import i18n
    return i18n.t(key, lang)
