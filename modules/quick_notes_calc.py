"""LiveFlow OS - modules/quick_notes_calc.py

Phase 8: Vorlese-/Diktier-Notizblock & Einheiten-/Alltagsrechner.

Quick sticky notes (STRICTLY separate from diary) with dictation + read-aloud
and a local offline calculator for cooking units (g, ml, cups, tbsp/tsp),
percentages and manually maintained offline currency factors.

Rules honored: no network (currency factors manual), offline normal state,
i18n spoken parity, auto-close friendly (stateless), parameterized SQL.
"""

from __future__ import annotations

import re
import sqlite3
import threading
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

UNITS_G = ("g", "grams", "gramm", "جرام")
UNITS_ML = ("ml", "milliliter", "milliliters")
UNITS_CUP = ("cup", "cups", "tasse", "tassen", "فنجان")
UNITS_TBSP = ("tablespoon", "tablespoons", "tbsp", "essloeffel", "el",
              "esslöffel", "ملعقة كبيرة")
UNITS_TSP = ("teaspoon", "teaspoons", "tsp", "teeloeffel", "tl", "ملعقة صغيرة")

# cooking unit conversion factors relative to grams (volume via ml~g water)
G_PER: Dict[str, float] = {"g": 1.0, "ml": 1.0, "cup": 240.0, "tbsp": 15.0,
                           "tsp": 5.0}

PERCENT_RE = re.compile(r"(\d+(?:[.,]\d+)?)\s*(?:%|percent|prozent)\s*(?:of|von)\s*(\d+(?:[.,]\d+)?)", re.I)
UNIT_RE = re.compile(r"(\d+(?:[.,]\d+)?)\s*(g|grams|gramm|ml|cup|cups|tasse|tassen|tbsp|el|essloeffel|esslöffel|tsp|teeloeffel|tl)\b", re.I)


def _utcnow_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _norm_unit(u: str) -> Optional[str]:
    u = u.casefold()
    if u in UNITS_G:
        return "g"
    if u in UNITS_ML:
        return "ml"
    if u in UNITS_CUP:
        return "cup"
    if u in UNITS_TBSP or u == "el":
        return "tbsp"
    if u in UNITS_TSP or u == "tl":
        return "tsp"
    return None


class QuickNotesCalc:
    """Sticky notes + offline everyday calculator."""

    def __init__(self, db_path: Optional[Path] = None, voice: Any = None,
                 announce_lang: str = "de") -> None:
        self.db_path = Path(db_path) if db_path else Path("storage/quick_notes.db")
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
                CREATE TABLE IF NOT EXISTS quick_notes (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    text TEXT NOT NULL,
                    lang_code TEXT DEFAULT 'de',
                    read_aloud_count INTEGER NOT NULL DEFAULT 0,
                    created_at TEXT NOT NULL
                )
            """)

    # ------------------------------------------------------------------
    # notes (separate from diary, no auto-tags, no vector search)
    # ------------------------------------------------------------------
    def add_note(self, text: str, lang_code: str = "de") -> Dict[str, Any]:
        text = (text or "").strip()
        if not text or len(text) > 2000:
            raise ValueError("note text required (max 2000)")
        with self._lock, self._connect() as conn:
            cur = conn.execute(
                "INSERT INTO quick_notes(text, lang_code, created_at) "
                "VALUES(?,?,?)", (text, (lang_code or "de")[:12], _utcnow_iso()))
            nid = cur.lastrowid
        spoken = f"Zettel {int(nid)} gespeichert"
        if self.voice:
            try:
                self.voice.announce(spoken)
            except Exception:
                pass
        return {"ok": True, "id": nid, "text": text, "spoken": spoken}

    def recent_notes(self, n: int = 10) -> List[Dict[str, Any]]:
        with self._lock, self._connect() as conn:
            rows = conn.execute(
                "SELECT id, text, created_at FROM quick_notes "
                "ORDER BY id DESC LIMIT ?", (max(1, min(int(n), 50)),)).fetchall()
        return [{"id": r[0], "text": r[1], "created_at": r[2]} for r in rows]

    def read_note_aloud(self, note_id: int) -> Dict[str, Any]:
        """Bump the read counter and return the text for TTS."""
        with self._lock, self._connect() as conn:
            row = conn.execute(
                "SELECT text FROM quick_notes WHERE id = ?", (int(note_id),)
            ).fetchone()
            if row is None:
                return {"ok": False, "reason": "note_not_found"}
            conn.execute(
                "UPDATE quick_notes SET read_aloud_count = read_aloud_count + 1 "
                "WHERE id = ?", (int(note_id),))
        if self.voice:
            try:
                self.voice.announce(row[0])
            except Exception:
                pass
        return {"ok": True, "id": int(note_id), "text": row[0], "spoken": row[0]}

    def delete_note(self, note_id: int) -> bool:
        with self._lock, self._connect() as conn:
            cur = conn.execute("DELETE FROM quick_notes WHERE id = ?",
                               (int(note_id),))
            return cur.rowcount > 0

    # ------------------------------------------------------------------
    # offline calculators (pure functions, no DB)
    # ------------------------------------------------------------------
    @staticmethod
    def unit_convert(amount: float, from_unit: str,
                     to_unit: Optional[str] = None) -> Dict[str, Any]:
        """Cooking unit conversion: every unit -> g/ml base; optional target."""
        fu = _norm_unit(from_unit or "")
        if fu is None or fu not in G_PER:
            raise ValueError(f"unknown unit '{from_unit}', "
                             f"expected g|ml|cup|tbsp|tsp")
        if amount < 0 or amount > 1_000_000:
            raise ValueError("amount out of range")
        base = amount * G_PER[fu]
        out: Dict[str, Any] = {"ok": True, "amount": amount, "unit": fu,
                               "base_ml": base}
        if to_unit:
            tu = _norm_unit(to_unit)
            if tu is None or tu not in G_PER:
                raise ValueError(f"unknown unit '{to_unit}'")
            out["converted"] = base / G_PER[tu]
            out["target_unit"] = tu
        return out

    @staticmethod
    def parse_convert(text: str) -> Optional[Dict[str, Any]]:
        """Parse '250 gram in cups' / '2 tassen in ml' style voice questions."""
        m = UNIT_RE.search(text or "")
        if not m:
            return None
        n = float(m.group(1).replace(",", "."))
        unit = m.group(2)
        after = text[m.end():].casefold()
        to_unit = None
        for cand in ("cup", "cups", "tasse", "tassen", "ml", "g", "gramm",
                     "grams", "tbsp", "el", "esslöffel", "essloeffel", "tsp",
                     "tl", "teeloeffel"):
            if re.search(rf"\b{re.escape(cand)}\b", after):
                to_unit = cand
                break
        try:
            return QuickNotesCalc.unit_convert(n, unit, to_unit)
        except ValueError:
            return None

    @staticmethod
    def percentage(total: float, percent: float) -> float:
        """Percent-of with input validation."""
        if total < 0 or percent < 0 or percent > 1000:
            raise ValueError("values out of range")
        return round(total * percent / 100.0, 4)

    @staticmethod
    def parse_percentage(text: str) -> Optional[float]:
        m = PERCENT_RE.search(text or "")
        if not m:
            return None
        return QuickNotesCalc.percentage(float(m.group(2).replace(",", ".")),
                                         float(m.group(1).replace(",", ".")))

    # ------------------------------------------------------------------
    # offline currency factors (MANUALLY maintained - never fetched)
    # ------------------------------------------------------------------
    CURRENCY_FACTORS: Dict[str, float] = {
        # 1 EUR equals X (manual snapshot; updated by the user)
        "USD": 1.08, "GBP": 0.85, "TRY": 37.5, "SAR": 4.05, "AED": 3.97,
        "EGP": 53.0, "MAD": 10.6, "TND": 3.4, "JPY": 167.0, "CHF": 0.95,
    }

    @classmethod
    def currency_convert(cls, amount: float, from_cur: str,
                         to_cur: str) -> Dict[str, Any]:
        """Offline conversion via manual factors (EUR = pivot). No network."""
        f = (from_cur or "").strip().upper()
        t = (to_cur or "").strip().upper()
        if f not in cls.CURRENCY_FACTORS and f != "EUR":
            raise ValueError(f"no offline factor for {f}")
        if t not in cls.CURRENCY_FACTORS and t != "EUR":
            raise ValueError(f"no offline factor for {t}")
        eur = amount if f == "EUR" else amount / cls.CURRENCY_FACTORS[f]
        out = eur if t == "EUR" else eur * cls.CURRENCY_FACTORS[t]
        return {"ok": True, "amount": amount, "from": f, "to": t,
                "converted": round(out, 4), "offline": True}
