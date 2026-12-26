"""LiveFlow OS - modules/flashcards.py

Flashcard service (Phase 3b, item 7) over liveflow.db tables
flashcard_decks + flashcards with SM-2 style spaced repetition.

SM-2 mapping (quality q = 0..5):
  q < 3 (fail):        repetitions=0, interval=1 day, ease -= 0.20 (min 1.3)
  q >= 3 (pass, rep 0):interval = 1 day
  pass, rep 1:         interval = 6 days
  pass, rep >= 2:      interval = prev_interval * ease
  ease update:         EF' = EF + 0.1 - (5-q)*(0.08 + (5-q)*0.02), min 1.3
  next_review_at:      now + interval days, stored as ISO date.

Parameterized SQL everywhere; due ordering by next_review_at.
"""

from __future__ import annotations

import sqlite3
from datetime import date, datetime, timedelta, timezone
from typing import Any, Dict, List, Optional, Tuple, Union
from pathlib import Path

MIN_EASE = 1.3
DEFAULT_EASE = 2.5
MIN_QUALITY = 0
MAX_QUALITY = 5
MAX_INTERVAL_DAYS = 365 * 2


def _now_dt() -> datetime:
    return datetime.now()


def _iso_date(d: date) -> str:
    """Uniform stamp format for next_review_at ('YYYY-MM-DD HH:MM:SS') so that
    date-only and datetime cuts compare correctly lexicographically."""
    return d.strftime("%Y-%m-%d 00:00:00")


def _announce(voice: Any, text: str) -> None:
    if not voice:
        return
    try:
        announce = getattr(voice, "announce", None)
        if callable(announce):
            announce(text)
        elif callable(voice):
            voice(text)
    except Exception:
        pass


class FlashcardsService:
    """Decks + cards + SM-2 scheduling (voice parity via injection)."""

    def __init__(self, liveflow_db: Union[str, Path], voice: Any = None) -> None:
        self.db_path = Path(liveflow_db)
        if not self.db_path.exists():
            raise FileNotFoundError(f"liveflow db not found: {self.db_path}")
        self.voice = voice

    def _connect(self) -> sqlite3.Connection:
        conn = sqlite3.connect(str(self.db_path))
        conn.execute("PRAGMA foreign_keys=ON")
        return conn

    # ------------------------------------------------------------------
    @staticmethod
    def _deck_dict(row: Tuple) -> Dict[str, Any]:
        return {"id": row[0], "name": row[1], "front_lang": row[2],
                "back_lang": row[3], "category": row[4], "created_at": row[5]}

    _DECK_COLS = "id, name, front_lang, back_lang, category, created_at"

    @staticmethod
    def _card_dict(row: Tuple) -> Dict[str, Any]:
        return {"id": row[0], "deck_id": row[1], "front": row[2], "back": row[3],
                "example": row[4], "ease_factor": row[5], "interval_days": row[6],
                "repetitions": row[7], "next_review_at": row[8]}

    _CARD_COLS = ("id, deck_id, front_text, back_text, example_text, ease_factor, "
                  "interval_days, repetitions, next_review_at")

    # ------------------------------------------------------------------
    def create_deck(self, name: str, front_lang: str, back_lang: str,
                    category: Optional[str] = None) -> Dict[str, Any]:
        if not isinstance(name, str) or not name.strip():
            raise ValueError("name must be a non-empty string")
        for lang in (front_lang, back_lang):
            if not isinstance(lang, str) or not lang.strip():
                raise ValueError("front_lang and back_lang must be non-empty strings")
        conn = self._connect()
        try:
            cur = conn.execute(
                "INSERT INTO flashcard_decks(name, front_lang, back_lang, category, "
                "created_at) VALUES(?,?,?,?,?)",
                (name.strip(), front_lang.strip().lower(), back_lang.strip().lower(),
                 category, datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")))
            conn.commit()
            deck_id = cur.lastrowid
            summary = f"Stapel erstellt: {name.strip()}"
            _announce(self.voice, summary)
            return {"id": deck_id, "name": name.strip(), "spoken_summary": summary}
        finally:
            conn.close()

    def add_card(self, deck_id: int, front: str, back: str,
                 example: Optional[str] = None) -> Dict[str, Any]:
        if not isinstance(deck_id, int) or isinstance(deck_id, bool) or deck_id < 1:
            raise ValueError("deck_id must be int >= 1")
        if not isinstance(front, str) or not front.strip():
            raise ValueError("front must be a non-empty string")
        if not isinstance(back, str) or not back.strip():
            raise ValueError("back must be a non-empty string")
        if example is not None and not isinstance(example, str):
            raise ValueError("example must be string or None")
        conn = self._connect()
        try:
            deck = conn.execute("SELECT id FROM flashcard_decks WHERE id=?",
                                (deck_id,)).fetchone()
            if deck is None:
                raise ValueError(f"unknown deck id {deck_id}")
            cur = conn.execute(
                "INSERT INTO flashcards(deck_id, front_text, back_text, example_text, "
                "ease_factor, interval_days, repetitions, next_review_at) "
                "VALUES(?,?,?,?,?,?,?,?)",
                (deck_id, front.strip(), back.strip(), example, DEFAULT_EASE, 0, 0,
                 _now_dt().strftime("%Y-%m-%d %H:%M:%S")))
            conn.commit()
            card_id = cur.lastrowid
            summary = f"Karte hinzugefügt: {front.strip()}"
            _announce(self.voice, summary)
            return {"id": card_id, "deck_id": deck_id, "spoken_summary": summary}
        finally:
            conn.close()

    def decks(self) -> List[Dict[str, Any]]:
        conn = self._connect()
        try:
            rows = conn.execute(
                f"SELECT {self._DECK_COLS} FROM flashcard_decks ORDER BY id").fetchall()
            return [self._deck_dict(r) for r in rows]
        finally:
            conn.close()

    # ------------------------------------------------------------------
    def due_cards(self, deck_id: Optional[int] = None,
                  now: Optional[Union[datetime, date, str]] = None) -> List[Dict[str, Any]]:
        """Cards whose next_review_at <= now, ordered for review."""
        if deck_id is not None and (not isinstance(deck_id, int)
                                    or isinstance(deck_id, bool) or deck_id < 1):
            raise ValueError("deck_id must be int >= 1 or None")
        if now is None:
            cutoff = _now_dt()
            cutoff_str = cutoff.strftime("%Y-%m-%d %H:%M:%S")
        elif isinstance(now, str):
            cutoff_str = now
        elif isinstance(now, datetime):
            cutoff_str = now.strftime("%Y-%m-%d %H:%M:%S")
        elif isinstance(now, date):
            cutoff_str = now.isoformat()
        else:
            raise ValueError("now must be datetime/date/str or None")
        conn = self._connect()
        try:
            base = (f"SELECT {self._CARD_COLS} FROM flashcards "
                    "WHERE next_review_at <= ?")
            params: List[Any] = [cutoff_str]
            if deck_id is not None:
                base += " AND deck_id=?"
                params.append(deck_id)
            base += " ORDER BY next_review_at, id LIMIT 200"
            return [self._card_dict(r) for r in conn.execute(base, params).fetchall()]
        finally:
            conn.close()

    # ------------------------------------------------------------------
    # SM-2 scheduling
    # ------------------------------------------------------------------
    @staticmethod
    def sm2_update(ease_factor: float, interval_days: int, repetitions: int,
                   quality: int) -> Tuple[float, int, int]:
        """Pure SM-2 step: returns (new_ease, new_interval_days, new_repetitions)."""
        if not MIN_QUALITY <= quality <= MAX_QUALITY:
            raise ValueError(f"quality must be {MIN_QUALITY}..{MAX_QUALITY}")
        ease = float(ease_factor)
        if ease < MIN_EASE:
            ease = MIN_EASE
        if quality < 3:
            ease = max(MIN_EASE, ease - 0.2)
            return round(ease, 4), 1, 0
        q = quality
        ease = ease + (0.1 - (5 - q) * (0.08 + (5 - q) * 0.02))
        ease = max(MIN_EASE, round(ease, 4))
        reps = repetitions + 1
        if reps == 1:
            interval = 1
        elif reps == 2:
            interval = 6
        else:
            interval = int(round(max(1, interval_days) * ease))
        interval = min(MAX_INTERVAL_DAYS, max(1, interval))
        return ease, interval, reps

    def answer(self, card_id: int, quality: int, now: Optional[datetime] = None) -> Dict[str, Any]:
        """Apply one SM-2 answer and persist; returns updated scheduling."""
        if not isinstance(card_id, int) or isinstance(card_id, bool) or card_id < 1:
            raise ValueError("card_id must be int >= 1")
        if not isinstance(quality, int) or isinstance(quality, bool) \
                or not MIN_QUALITY <= quality <= MAX_QUALITY:
            raise ValueError(f"quality must be int {MIN_QUALITY}..{MAX_QUALITY}")
        if now is not None and not isinstance(now, datetime):
            raise ValueError("now must be a datetime or None")
        now = now or _now_dt()
        conn = self._connect()
        try:
            row = conn.execute(
                "SELECT ease_factor, interval_days, repetitions FROM flashcards "
                "WHERE id=?", (card_id,)).fetchone()
            if row is None:
                raise ValueError(f"unknown card id {card_id}")
            ease, interval, reps = self.sm2_update(row[0], row[1], row[2], quality)
            next_review = now + timedelta(days=interval)
            conn.execute(
                "UPDATE flashcards SET ease_factor=?, interval_days=?, "
                "repetitions=?, next_review_at=? WHERE id=?",
                (ease, interval, reps, next_review.strftime("%Y-%m-%d %H:%M:%S"),
                 card_id))
            conn.commit()
            verdict = "richtig" if quality >= 3 else "nochmal üben"
            summary = f"Karte {verdict}, nächste Wiederholung in {interval} Tagen"
            _announce(self.voice, summary)
            return {"card_id": card_id, "ease_factor": ease,
                    "interval_days": interval, "repetitions": reps,
                    "next_review_at": next_review.strftime("%Y-%m-%d 00:00:00"),
                    "passed": quality >= 3,
                    "spoken_summary": summary}
        finally:
            conn.close()

    # ------------------------------------------------------------------
    def stats(self) -> Dict[str, Any]:
        """Per-deck card counts + aggregate scheduling state."""
        conn = self._connect()
        try:
            rows = conn.execute(
                "SELECT d.id, d.name, COUNT(c.id), "
                "SUM(CASE WHEN c.repetitions > 0 THEN 1 ELSE 0 END) "
                "FROM flashcard_decks d LEFT JOIN flashcards c ON c.deck_id=d.id "
                "GROUP BY d.id ORDER BY d.id").fetchall()
            total = sum(r[2] for r in rows)
            learned = sum(r[3] or 0 for r in rows)
            return {"decks": [{"deck_id": r[0], "name": r[1], "cards": r[2],
                               "in_learning": r[3] or 0} for r in rows],
                    "total_cards": total, "total_in_learning": learned,
                    "spoken_summary":
                        f"{len(rows)} Stapel, {total} Karten insgesamt"}
        finally:
            conn.close()
