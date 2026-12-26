"""LiveFlow OS - modules/demo_seed.py

Demo seed function (Phase 2b, item 10): a "prototype booster" that fills
REAL liveflow.db tables with clearly-marked sample rows and removes them
again with one call - clean separation from real user data.

Markers (contract):
  calendar_events.title -> prefix '[Demo] '
  lists_items.title     -> prefix '[Demo] '
  diary_entries.tags_json contains 'demo_seed'

Safety contract:
  - parameterized SQL only, never string interpolation
  - inserts exactly the documented columns, commits per table
  - refuses to seed twice (idempotent guard is_seeded)
  - unseed_all() deletes exactly the tracked ids AND, as a safety net,
    rows matching the marker prefix/tag (belt & braces)
  - NEVER touches tables outside the init_liveflow_db.py schema, never
    touches recipes.db / sacred_*.db / kids_learn.db (read-only: demo
    recipes/quran/kids entries are returned as dicts only)
  - input values are validated before use (types, lengths)
"""

from __future__ import annotations
import json
import sqlite3
import threading
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional

DEMO_PREFIX = "[Demo] "
DEMO_TAG = "demo_seed"

# allowed table->column whitelist (subset of init_liveflow_db.py schema)
TABLES = {
    "calendar_events": {"id", "title", "description", "start_at", "end_at",
                        "all_day", "reminder_minutes", "is_active", "created_at"},
    "lists_items": {"id", "list_type", "title", "quantity", "category",
                    "is_done", "priority", "lang_code", "created_at", "updated_at"},
    "diary_entries": {"id", "lang_code", "text_dir", "content", "summary",
                      "mood_score", "tags_json", "created_at"},
}


def _utcnow() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _validate_str(value: Any, field: str, max_len: int = 300) -> str:
    if not isinstance(value, str) or not value.strip():
        raise ValueError(f"{field} must be a non-empty string")
    if len(value) > max_len:
        raise ValueError(f"{field} too long (max {max_len})")
    return value


class DemoSeeder:
    """Seeds/unseeds '[Demo]'-marked rows into liveflow.db. Thread-safe."""

    def __init__(self, db_path: str, kids_db_path: Optional[str] = None) -> None:
        if not isinstance(db_path, (str, Path)) or not str(db_path).strip():
            raise ValueError("db_path must be a non-empty path string")
        self.db_path = Path(db_path)
        self.kids_db_path = Path(kids_db_path) if kids_db_path else None
        self._lock = threading.RLock()  # reentrant: seed_all() calls is_seeded()
        self._ids: Dict[str, List[int]] = {"calendar_events": [], "lists_items": [],
                                           "diary_entries": []}
        # demo payload lookups for read-only DBs (return-only, no writes)
        self._demo_recipe = {
            "name": f"{DEMO_PREFIX}Hummus mit Flatbread",
            "servings": 2, "time_min": 25, "demo_seed": True,
        }
        self._demo_quran = {
            "surah": 1, "ayah_range": "1:1-1:7",
            "name": "Al-Fatiha (Demo-Auszug)", "demo_seed": True,
        }
        self._demo_kids_word = {
            "word": "Katze", "lang_code": "de-de",
            "article": "die", "syllables": ["Kat", "ze"],
            "demo": True, "demo_seed": True,
        }
        if self.kids_db_path is not None and not self.kids_db_path.exists():
            raise FileNotFoundError(f"kids db not found: {self.kids_db_path}")

    # ------------------------------------------------------------------
    # introspection
    # ------------------------------------------------------------------
    def is_seeded(self) -> bool:
        """True when THIS instance (or any [Demo] rows in the DB) already seeded."""
        with self._lock:
            if any(self._ids.values()):
                return True
        # marker scan catches a seed from an older process/instance
        conn = sqlite3.connect(str(self.db_path))
        try:
            found = conn.execute(
                "SELECT COUNT(*) FROM calendar_events WHERE title LIKE ?",
                (f"{DEMO_PREFIX}%",)).fetchone()[0]
            found += conn.execute(
                "SELECT COUNT(*) FROM lists_items WHERE title LIKE ?",
                (f"{DEMO_PREFIX}%",)).fetchone()[0]
            found += conn.execute(
                "SELECT COUNT(*) FROM diary_entries WHERE tags_json LIKE ?",
                (f'%"{DEMO_TAG}"%',)).fetchone()[0]
        finally:
            conn.close()
        return found > 0

    def demo_ids(self) -> Dict[str, List[int]]:
        with self._lock:
            return {table: list(ids) for table, ids in self._ids.items()}

    # ------------------------------------------------------------------
    # seeding
    # ------------------------------------------------------------------
    def seed_all(self) -> Dict[str, Any]:
        """Insert the demo rows. Refuses when already seeded.

        Returns {'calendar_events': [ids], 'lists_items': [ids],
                 'diary_entries': [ids], 'recipes': {...}, 'quran': {...},
                 'kids': {...}} - the last three are demo payloads ONLY
        (no writes to read-only DBs).
        """
        if not self.db_path.exists():
            raise FileNotFoundError(f"liveflow db not found: {self.db_path}")
        with self._lock:
            if self.is_seeded():
                raise RuntimeError("demo seed already present; refusing to seed twice")
            now = _utcnow()
            base = datetime.now(timezone.utc).replace(
                hour=9, minute=0, second=0, microsecond=0)
            ids: Dict[str, List[int]] = {k: [] for k in self._ids}

            conn = sqlite3.connect(str(self.db_path))
            conn.execute("PRAGMA foreign_keys=ON")
            try:
                # ---- calendar_events: 3 entries, commit per table ----
                tomorrow = (base + timedelta(days=1)).strftime("%Y-%m-%dT%H:%M:%SZ")
                cal_rows = [
                    (f"{DEMO_PREFIX}Arzttermin", "Routine check (demo)",
                     tomorrow, None, 0, 30),
                    (f"{DEMO_PREFIX}Team-Standup", "Daily sync (demo)",
                     (base + timedelta(days=2)).strftime("%Y-%m-%dT%H:%M:%SZ"),
                     None, 0, 15),
                    (f"{DEMO_PREFIX}Musikschule Kinder", "Pickup 16:30 (demo)",
                     (base + timedelta(days=3)).strftime("%Y-%m-%dT%H:%M:%SZ"),
                     None, 0, 45),
                ]
                for title, desc, start, end, all_day, reminder in cal_rows:
                    cur = conn.execute(
                        "INSERT INTO calendar_events(title, description, start_at, "
                        "end_at, all_day, reminder_minutes, is_active, created_at) "
                        "VALUES(?,?,?,?,?,?,1,?)",
                        (title, desc, start, end, all_day, reminder, now))
                    ids["calendar_events"].append(int(cur.lastrowid))
                conn.commit()

                # ---- lists_items: 5 shopping items ----
                for title, qty in (("Milch", "1 L"), ("Eier", "6 Stueck"),
                                   ("Brot", "1"), ("Aepfel", "500 g"),
                                   ("Kaffee", "250 g")):
                    cur = conn.execute(
                        "INSERT INTO lists_items(list_type, title, quantity, "
                        "category, is_done, priority, lang_code, created_at, updated_at) "
                        "VALUES('shopping', ?, ?, 'demo', 0, 0, 'de', ?, ?)",
                        (f"{DEMO_PREFIX}{title}", qty, now, now))
                    ids["lists_items"].append(int(cur.lastrowid))
                conn.commit()

                # ---- diary_entries: 3 entries tagged demo_seed ----
                diary_rows = [
                    ("de", "ltr", f"{DEMO_PREFIX}Erster Eintrag im LiveFlow-Tagebuch. "
                     "Prototyp-Test, gut geschlafen.", "Gut geschlafen (demo)", 4),
                    ("en", "ltr", f"{DEMO_PREFIX}Tested the voice diary today. "
                     "Whisper understood everything.", "Voice test ok (demo)", 5),
                    ("ar", "rtl", f"{DEMO_PREFIX}فحص تجريبي لسجل اليوميات. "
                     "كل شيء يعمل بشكل جيد.", "Demo diary entry", 3),
                ]
                for lang, tdir, content, summary, mood in diary_rows:
                    tags = json.dumps([DEMO_TAG])
                    cur = conn.execute(
                        "INSERT INTO diary_entries(lang_code, text_dir, content, "
                        "summary, mood_score, tags_json, created_at) "
                        "VALUES(?,?,?,?,?,?,?)",
                        (lang, tdir, content, summary, mood, tags, now))
                    ids["diary_entries"].append(int(cur.lastrowid))
                conn.commit()
            except Exception:
                conn.rollback()
                raise
            finally:
                conn.close()

            self._ids = ids
            return {"calendar_events": ids["calendar_events"],
                    "lists_items": ids["lists_items"],
                    "diary_entries": ids["diary_entries"],
                    "recipes": dict(self._demo_recipe),
                    "quran": dict(self._demo_quran),
                    "kids": dict(self._demo_kids_word)}

    # ------------------------------------------------------------------
    # cleanup
    # ------------------------------------------------------------------
    def unseed_all(self) -> Dict[str, int]:
        """Delete exactly the seeded rows (tracked ids + marker safety net).

        Returns per-table deleted-row counts. Safe to call when nothing is
        seeded (returns zeros; never raises for empty state). Belt-and-
        braces: tracked ids are deleted by primary key; additionally any
        remaining marker rows (from crashed runs / other instances) are
        removed by the marker prefix/tag so no demo data can leak.
        """
        if not self.db_path.exists():
            raise FileNotFoundError(f"liveflow db not found: {self.db_path}")
        with self._lock:
            deleted: Dict[str, int] = {"calendar_events": 0, "lists_items": 0,
                                       "diary_entries": 0}
            conn = sqlite3.connect(str(self.db_path))
            conn.execute("PRAGMA foreign_keys=ON")
            counts: Dict[str, int] = {k: 0 for k in self._ids}
            try:
                # 1) tracked ids (parameterized IN clauses, chunked)
                for table, ids in self._ids.items():
                    if not ids:
                        continue
                    chunk = 100
                    for i in range(0, len(ids), chunk):
                        slice_ids = ids[i:i + chunk]
                        placeholders = ",".join("?" for _ in slice_ids)
                        cur = conn.execute(
                            f"DELETE FROM {table} WHERE id IN ({placeholders})",
                            [int(x) for x in slice_ids])
                        # table name from a fixed whitelist literal, not user input
                        counts[table] += cur.rowcount if cur.rowcount > 0 else 0
                    conn.commit()

                # 2) marker safety net (rows created before tracking existed)
                cur = conn.execute(
                    "DELETE FROM calendar_events WHERE title LIKE ?",
                    (f"{DEMO_PREFIX}%",))
                counts["calendar_events"] += cur.rowcount if cur.rowcount > 0 else 0
                conn.commit()
                cur = conn.execute(
                    "DELETE FROM lists_items WHERE title LIKE ?",
                    (f"{DEMO_PREFIX}%",))
                counts["lists_items"] += cur.rowcount if cur.rowcount > 0 else 0
                conn.commit()
                cur = conn.execute(
                    "DELETE FROM diary_entries WHERE tags_json LIKE ?",
                    (f'%"{DEMO_TAG}"%',))
                counts["diary_entries"] += cur.rowcount if cur.rowcount > 0 else 0
                conn.commit()
            except Exception:
                conn.rollback()
                raise
            finally:
                conn.close()
            deleted = dict(counts)
            self._ids = {"calendar_events": [], "lists_items": [],
                         "diary_entries": []}
            return deleted

    # ------------------------------------------------------------------
    # demo payloads (return-only: recipes/kids/quran are read-only DBs)
    # ------------------------------------------------------------------
    def demo_recipe(self) -> Dict[str, Any]:
        return dict(self._demo_recipe)

    def demo_quran_excerpt(self) -> Dict[str, Any]:
        return dict(self._demo_quran)

    def demo_kids_word(self) -> Dict[str, Any]:
        return dict(self._demo_kids_word)

    def as_rows(self) -> Dict[str, Any]:
        """Diagnostics/binding hook: counts of demo rows per table."""
        return {"demo_ids": self.demo_ids(),
                "is_seeded": self.is_seeded()}
