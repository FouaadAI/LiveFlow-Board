"""LiveFlow OS - modules/kids_mode.py

LiveFlow Kids - Kinder-Sprach-, Bild- & Schreibtrainer incl. intelligent Kids-Focus-Mode.

Kids-Focus-Mode architecture (Phase 3 runtime): when activated, all non-essential
background processes are paused/unloaded so the CM5 devotes 100% capacity to the kids
UI (minimal CPU, no thermal rise, maximum UI speed):
  - local LLM (llama.cpp) unloaded/paused
  - vector search (diary embeddings) paused
  - background syncs paused
  - adult notifications suppressed
  - private areas locked (diary, notes, settings, quran bookmarks)
Exit requires parent PIN (4-digit) or parent math challenge.

This module is runtime-facing; data comes from storage/kids_learn.db
(built by tools/build_kids_db.py).
"""

from __future__ import annotations

import hashlib
import secrets
import sqlite3
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional

KIDS_DB_FILENAME = "kids_learn.db"

# Activities (per workflow step 1.4)
ACTIVITY_TYPES = {"vocab_picture", "vocab_repeat", "alphabet_trace", "quiz_picture", "syllable"}

PRIVATE_MODULES_LOCKED = ("diary", "notes", "settings", "quran_bookmarks", "lists", "calendar")

BACKGROUND_PROCESSES = ("llama_cpp", "vector_search", "background_sync", "adult_notifications")


@dataclass
class KidsFocusState:
    """Runtime state of the kids-mode."""
    active: bool = False
    locked_modules: List[str] = field(default_factory=list)
    paused_processes: List[str] = field(default_factory=list)
    entered_at: Optional[str] = None
    pin_hash: Optional[str] = None
    math_answer: Optional[int] = None  # parental challenge fallback


def _utcnow() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


class KidsMode:
    """Service class over kids_learn.db + system guard hooks.

    Phase-3 runtime API; the UI (Phase 4) calls: activate(), deactivate(),
    get_word(), get_alphabet(), record_progress(), etc.
    """

    def __init__(self, kids_db_path: Path, system_guard: Any = None) -> None:
        self.db_path = Path(kids_db_path)
        self.system_guard = system_guard  # brain/system_guard.py hook (Phase 3 wiring)
        self.state = KidsFocusState()

    # ------------------------------------------------------------------
    # DB helpers
    # ------------------------------------------------------------------
    def _connect(self) -> sqlite3.Connection:
        conn = sqlite3.connect(str(self.db_path))
        conn.execute("PRAGMA foreign_keys=ON")
        return conn

    # ------------------------------------------------------------------
    # Focus mode lifecycle
    # ------------------------------------------------------------------
    def activate(self, parent_pin: str) -> Dict[str, Any]:
        """Activate the kids focus mode. PIN is required to exit later."""
        if not parent_pin or len(parent_pin) != 4 or not parent_pin.isdigit():
            return {"ok": False, "error": "parent_pin_must_be_4_digits"}
        salt = secrets.token_hex(8)
        digest = hashlib.sha256((salt + parent_pin).encode()).hexdigest()
        self.state = KidsFocusState(
            active=True,
            locked_modules=list(PRIVATE_MODULES_LOCKED),
            paused_processes=[],
            entered_at=_utcnow(),
            pin_hash=f"{salt}${digest}",
        )
        # hook: pause background processes via system_guard (llama, embeddings, syncs...)
        if self.system_guard is not None:
            for proc in BACKGROUND_PROCESSES:
                self.system_guard.pause_process(proc)
            self.state.paused_processes = list(BACKGROUND_PROCESSES)
        else:
            self.state.paused_processes = list(BACKGROUND_PROCESSES)
        return {"ok": True, "locked": self.state.locked_modules,
                "paused": self.state.paused_processes, "entered_at": self.state.entered_at}

    def create_math_challenge(self) -> Dict[str, Any]:
        """Parental fallback: simple math challenge in case PIN is forgotten."""
        a, b = secrets.randbelow(40) + 10, secrets.randbelow(9) + 2
        self.state.math_answer = a * b
        return {"question": f"{a} × {b} = ?", "kind": "parents_only"}

    def deactivate(self, parent_pin: str, math_answer: Optional[int] = None) -> Dict[str, Any]:
        """Exit kids mode: requires correct parent PIN OR correct math answer."""
        if not self.state.active:
            return {"ok": True, "already": True}
        verified = False
        if self.state.pin_hash and parent_pin:
            salt, digest = self.state.pin_hash.split("$", 1)
            check = hashlib.sha256((salt + parent_pin).encode()).hexdigest()
            verified = secrets.compare_digest(check, digest)
        if not verified and math_answer is not None and self.state.math_answer is not None:
            verified = math_answer == self.state.math_answer
        if not verified:
            return {"ok": False, "error": "parent_verification_failed"}
        self._resume_processes()
        self.state.active = False
        self.state.locked_modules = []
        self.state.pin_hash = None
        self.state.math_answer = None
        return {"ok": True, "resumed": self.state.paused_processes}

    def _resume_processes(self) -> None:
        if self.system_guard is not None:
            for proc in self.state.paused_processes:
                self.system_guard.resume_process(proc)
        self.state.paused_processes = []

    def is_module_unlocked(self, module: str) -> bool:
        return not self.state.active or module not in self.state.locked_modules

    # ------------------------------------------------------------------
    # kids profile PIN (child-safety) + personal-data isolation
    # ------------------------------------------------------------------
    def _pin_table(self, conn: sqlite3.Connection) -> None:
        """Dedicated dedicated kid-PIN table inside kids_learn.db (private data
        stays out of liveflow.db/session_checkpoints per isolation contract)."""
        conn.execute("""CREATE TABLE IF NOT EXISTS kids_profile_pins(
            kid_profile_id INTEGER PRIMARY KEY,
            pin_salt TEXT NOT NULL,
            pin_hash TEXT NOT NULL,
            updated_at TEXT NOT NULL)""")

    def set_kid_profile_pin(self, kid_profile_id: int, pin: str) -> Dict[str, Any]:
        """4-digit PIN per kid profile (salted SHA-256, constant-time verify)."""
        import hashlib, secrets as _s
        if not isinstance(pin, str) or len(pin) != 4 or not pin.isdigit():
            return {"ok": False, "error": "pin_must_be_4_digits"}
        salt = _s.token_hex(8)
        digest = hashlib.sha256((salt + pin).encode()).hexdigest()
        conn = self._connect()
        try:
            self._pin_table(conn)
            conn.execute("INSERT OR REPLACE INTO kids_profile_pins(kid_profile_id, pin_salt, "
                         "pin_hash, updated_at) VALUES(?,?,?,?)",
                         (kid_profile_id, salt, digest, _utcnow()))
            conn.commit()
        finally:
            conn.close()
        return {"ok": True, "kid_profile_id": kid_profile_id}

    def verify_kid_profile_pin(self, kid_profile_id: int, pin: str) -> bool:
        import hashlib
        conn = self._connect()
        try:
            self._pin_table(conn)
            row = conn.execute("SELECT pin_salt, pin_hash FROM kids_profile_pins "
                               "WHERE kid_profile_id=?", (kid_profile_id,)).fetchone()
            conn.commit()
        finally:
            conn.close()
        if not row:
            return False
        salt, digest = row
        check = hashlib.sha256((salt + pin).encode()).hexdigest()
        return __import__("secrets").compare_digest(check, digest)

    def personal_data_isolation(self) -> Dict[str, Any]:
        """Contract: tables kids mode must NEVER touch (liveflow privacy)."""
        return {"isolated_tables": ["diary_entries", "lists_items", "calendar_events",
                                    "diary_embeddings", "reading_clips", "flashcards"],
                "allowed_dbs": ["kids_learn.db"],
                "private_reads": False}

    # ------------------------------------------------------------------
    # Content API

    # ------------------------------------------------------------------
    def get_word(self, lang_code: str, concept_key: Optional[str] = None,
                 category: Optional[str] = None) -> Optional[Dict[str, Any]]:
        conn = self._connect()
        try:
            if concept_key:
                row = conn.execute(
                    "SELECT concept_key, category, emoji_char, asset_path, word, article, "
                    "syllabified, tts_text FROM kids_vocabulary "
                    "WHERE lang_code=? AND concept_key=?",
                    (lang_code, concept_key)).fetchone()
                cols = ("concept_key", "category", "emoji_char", "asset_path", "word",
                        "article", "syllabified", "tts_text")
                if not row:
                    return None
                return dict(zip(cols, row))
            rows = conn.execute(
                "SELECT concept_key, category, emoji_char, asset_path, word, article, "
                "syllabified, tts_text FROM kids_vocabulary "
                "WHERE lang_code=? AND category=? ORDER BY RANDOM() LIMIT 1",
                (lang_code, category or "animals")).fetchall()
            cols = ("concept_key", "category", "emoji_char", "asset_path", "word",
                    "article", "syllabified", "tts_text")
            if not rows:
                return None
            return dict(zip(cols, rows[0]))
        finally:
            conn.close()

    def get_alphabet(self, script: str, lang_code: str) -> List[Dict[str, Any]]:
        conn = self._connect()
        try:
            rows = conn.execute(
                "SELECT script, lang_code, letter, letter_order, sound_value, example_word, "
                "example_concept_key, svg_path FROM kids_alphabet "
                "WHERE script=? AND lang_code=? ORDER BY letter_order",
                (script, lang_code)).fetchall()
            cols = ("script", "lang_code", "letter", "letter_order", "sound_value",
                    "example_word", "example_concept_key", "svg_path")
            return [dict(zip(cols, r)) for r in rows]
        finally:
            conn.close()

    # ------------------------------------------------------------------
    # progress (kids_progress)
    # ------------------------------------------------------------------
    def record_progress(self, kid_profile_id: int, activity_type: str, item_key: str,
                        stars_earned: int = 1) -> Dict[str, Any]:
        if activity_type not in ACTIVITY_TYPES:
            return {"ok": False, "error": "invalid_activity_type"}
        if not (0 <= stars_earned <= 3):
            return {"ok": False, "error": "stars_out_of_range"}
        conn = self._connect()
        try:
            conn.execute(
                "INSERT INTO kids_progress(kid_profile_id, activity_type, item_key, stars, attempts, last_practice_at) "
                "VALUES(?,?,?,1,1,?) ON CONFLICT(kid_profile_id, activity_type, item_key) DO UPDATE SET "
                "stars=MAX(stars, excluded.stars), attempts=attempts+1, last_practice_at=excluded.last_practice_at",
                (kid_profile_id, activity_type, item_key, _utcnow()))
            conn.commit()
            row = conn.execute(
                "SELECT stars, attempts FROM kids_progress WHERE kid_profile_id=? AND activity_type=? AND item_key=?",
                (kid_profile_id, activity_type, item_key)).fetchone()
            return {"ok": True, "stars": row[0], "attempts": row[1]}
        finally:
            conn.close()

    def get_progress(self, kid_profile_id: int, activity_type: Optional[str] = None) -> List[Dict[str, Any]]:
        conn = self._connect()
        try:
            if activity_type:
                rows = conn.execute(
                    "SELECT activity_type, item_key, stars, attempts, last_practice_at FROM kids_progress "
                    "WHERE kid_profile_id=? AND activity_type=?",
                    (kid_profile_id, activity_type)).fetchall()
            else:
                rows = conn.execute(
                    "SELECT activity_type, item_key, stars, attempts, last_practice_at FROM kids_progress "
                    "WHERE kid_profile_id=?", (kid_profile_id,)).fetchall()
            return [dict(zip(("activity_type", "item_key", "stars", "attempts", "last_practice_at"), r))
                    for r in rows]
        finally:
            conn.close()

    def total_stars(self, kid_profile_id: int) -> int:
        conn = self._connect()
        try:
            row = conn.execute("SELECT COALESCE(SUM(stars),0) FROM kids_progress WHERE kid_profile_id=?",
                               (kid_profile_id,)).fetchone()
            return row[0]
        finally:
            conn.close()


# whisper.cpp single-word repeat-check (wired in Phase 3 by audio/stt_whisper.py)
def check_repeat_match(spoken_text: str, target_word: str, similarity: float = 0.75) -> Dict[str, Any]:
    """Compare a whisper-transcribed single word with the target vocabulary word.

    Normalizes both (Arabic diacritics stripped), then computes a simple
    Levenshtein ratio. Returns reward decision for the kids UI.
    """
    def norm(s: str) -> str:
        import unicodedata
        s = unicodedata.normalize("NFKD", s or "")
        s = "".join(c for c in s if not unicodedata.combining(c))
        return "".join(ch for ch in s.casefold() if ch.isalnum())

    a, b = norm(spoken_text), norm(target_word)
    if not a or not b:
        return {"ok": False, "error": "empty_input"}
    # Levenshtein
    dp = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        prev, dp[0] = dp[0], i
        for j, cb in enumerate(b, 1):
            cur = dp[j]
            dp[j] = min(dp[j] + 1, dp[j - 1] + 1, prev + (ca != cb))
            prev = cur
    max_len = max(len(a), len(b))
    ratio = 1 - dp[-1] / max_len
    return {"ok": True, "ratio": round(ratio, 3), "match": ratio >= similarity,
            "spoken": spoken_text, "target": target_word}
