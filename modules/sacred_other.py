"""LiveFlow OS - modules/sacred_other.py

Sacred Christian + Sacred Judaism services (Phase 3b, item 2).

Stub-structured READ-ONLY modules: they serve daily reading references from
curated in-code tables until the optional ``sacred_christian.db`` /
``sacred_judaism.db`` databases ship (later phase). If such a DB exists next
to the given path metadata, its ``db_meta`` table is read for version info -
never written.

Contracts:
  - Christian: curated week lectionary references (Sonn- und Feiertags-
    Perikopen-Struktur: OT / Epistle / Gospel track per weekday slot).
  - Jewish: static weekly parasha cycle (Bereshit..Vezot HaBracha, 54
    portions) mapped to the ISO week number; holiday overrides kept as a
    small curated map.
  - readings_for(date) -> list of reference strings (e.g. 'Mt 5,1-12').
  - voice parity: injected voice hook, called defensively via announce().
  - Full primary texts ship with the optional DBs - this module NEVER
    synthesizes scripture text, only references.

No network, no secrets, parameterized SQL for the optional db_meta reads.
"""

from __future__ import annotations

import sqlite3
from datetime import date, timedelta
from pathlib import Path
from typing import Any, Dict, List, Optional, Union


def _announce(voice: Any, text: str) -> None:
    """Defensive voice hook invocation; failures never break a reading."""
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


def _iso_week_monday(d: date) -> date:
    """Monday of the ISO week containing ``d``."""
    return d - timedelta(days=d.isoweekday() - 1)


def _iso_week_number(monday: date) -> int:
    return monday.isocalendar()[1]


def _next_advent(year: int) -> date:
    """4th Sunday before Dec 25 (Advent 1) - start of the liturgical year."""
    christmas = date(year, 12, 25)
    offset = christmas.isoweekday() % 7  # Sun=0 -> 0 ... Sat=6 -> 6
    fourth_sunday = christmas - timedelta(days=offset)
    return fourth_sunday - timedelta(days=21)


# ---------------------------------------------------------------------------
# Christian: curated lectionary week (references only - no primary text)
# ---------------------------------------------------------------------------

CHRISTIAN_WEEK_SLOTS: Dict[str, str] = {
    # weekly rhythm as reference templates (curated sample cycle)
    "monday": "Ps 25,4-9",
    "tuesday": "Ps 26,2-8",
    "wednesday": "Ps 27,1-6",
    "thursday": "Ps 138,1-8",
    "friday": "Ps 141,1-9",
    "saturday": "Ps 16,1-11",
    "sunday": "Mt 5,1-12",
}

# Sundays of the year cycle (references only; full perikopen in the DB later)
CHRISTIAN_SUNDAY_REFS: List[str] = [
    "Mt 5,1-12", "Mt 11,2-11", "Joh 1,6-28", "Lk 2,1-14", "Mt 18,21-35",
    "Mt 20,1-16", "Mt 21,28-32", "Joh 4,5-42", "Joh 9,1-41", "Mt 22,34-46",
    "Mt 25,1-13", "Lk 21,25-33", "Mk 13,32-37", "Joh 6,24-35", "Joh 6,51-58",
    "Mk 4,26-34", "Mt 14,13-21", "Mt 15,21-28", "Mt 16,21-27", "Mt 25,14-30",
]

# feast overrides: (month, day) -> reference
CHRISTIAN_FEASTS: Dict[int, Dict[int, str]] = {
    12: {24: "Lk 2,1-20", 25: "Joh 1,1-14", 31: "Lk 2,21-32"},
    1: {1: "Lk 2,21-32", 6: "Mt 2,1-12"},
}


class SacredChristianService:
    """Daily Christian reading references (curated cycle until the optional
    sacred_christian.db with full texts ships)."""

    MODULE_KEY = "sacred_christian"
    OPTIONAL_DB_NAME = "sacred_christian.db"

    def __init__(self, voice: Any = None, optional_db: Optional[Union[str, Path]] = None) -> None:
        self.voice = voice
        self.optional_db = Path(optional_db) if optional_db else None

    # ------------------------------------------------------------------
    def db_meta(self) -> Dict[str, str]:
        """Read-only db_meta peek into the optional database (never writes)."""
        if not self.optional_db or not self.optional_db.exists():
            return {}
        try:
            conn = sqlite3.connect(str(self.optional_db))
            try:
                rows = conn.execute("SELECT key, value FROM db_meta").fetchall()
            except sqlite3.Error:
                rows = []
            finally:
                conn.close()
            return {k: v for k, v in rows}
        except sqlite3.Error:
            return {}

    def readings_for(self, d: date) -> Dict[str, Any]:
        """Reading references for one date: list of reference strings plus
        a composed spoken summary (German; caller handles EN fallback)."""
        if not isinstance(d, date):
            raise ValueError("d must be a datetime.date")
        weekday = d.isoweekday()  # 1=Mon .. 7=Sun
        feast = CHRISTIAN_FEASTS.get(d.month, {}).get(d.day)
        refs: List[str] = []
        basis: str
        if feast:
            basis = f"Fest {d.day}.{d.month}."
            refs = [feast]
        elif weekday == 7:
            monday = _iso_week_monday(d)
            idx = _iso_week_number(monday) % len(CHRISTIAN_SUNDAY_REFS)
            basis = f"Sonntag (ISO-KW {monday.isocalendar()[1]})"
            refs = [CHRISTIAN_SUNDAY_REFS[idx],
                    CHRISTIAN_SUNDAY_REFS[(idx + 7) % len(CHRISTIAN_SUNDAY_REFS)]]
        else:
            basis = "Alltag"
            refs = [CHRISTIAN_WEEK_SLOTS[
                ["monday", "tuesday", "wednesday", "thursday",
                 "friday", "saturday"][weekday - 1]]]
        summary = f"Lesungen für den {d.isoformat()}: " + ", ".join(refs)
        _announce(self.voice, summary)
        return {
            "date": d.isoformat(), "basis": basis, "references": refs,
            "texts_available": False,  # full text ships with optional DB
            "spoken_summary": summary,
        }

    def week_overview(self, d: date) -> Dict[str, Any]:
        """Seven-day overview (Monday..Sunday) of reading references."""
        monday = _iso_week_monday(d)
        days = {}
        for i in range(7):
            day = monday + timedelta(days=i)
            entry = self.readings_for(day)
            days[day.isoformat()] = entry["references"]
        announce = "Wochenübersicht Lesungen erstellt"
        _announce(self.voice, announce)
        return {"week_monday": monday.isoformat(), "days": days,
                "spoken_summary": announce}


# ---------------------------------------------------------------------------
# Jewish: parasha weekly cycle (54 static portions)
# ---------------------------------------------------------------------------

PARASHIOT: List[str] = [
    "Bereshit", "Noach", "Lech Lecha", "Vayera", "Chajei Sara", "Toldot",
    "Vajezzev", "Vajeschev", "Miketz", "Vajigasch", "Vajechi", "Schmot",
    "Vaera", "Bo", "Bschaini", "Jitro", "Mishpatim", "Terumah", "Tetsaveh",
    "Ki Tissa", "Vajakhel-Pekudei", "Wajikra", "Tzav", "Schmini",
    "Tasria-Metsora", "Acharei Mot-Kedoschim", "Emor", "Behar-Bechukotai",
    "Bamidbar", "Nasso", "Behaalotcha", "Schlach", "Korach", "Chukat-Balak",
    "Pinchas", "Matot-Masei", "Devarim", "Vaetchanan", "Ekev", "Reeh",
    "Schoftim", "Ki Teze", "Ki Tavo", "Nitzavim-Vajelech", "Haazinu",
    "Wesot HaBracha",
]

# extra weeks in leap years get doubled cycles; map: week % len(PARASHIOT)
# feast overrides (approx gregorian, curated): simchat torah re-boots cycle
JEWISH_FEAST_REFS: Dict[int, Dict[int, str]] = {
    1: {1: "Torah-Lesung zum Neujahr (Rosh Hashana): Bereshit 21-22"},
    3: {15: "Torah-Lesung Purim: Esther 7,1 - 8,17"},
}


class SacredJudaismService:
    """Weekly parasha cycle + holiday references (static curated cycle until
    the optional sacred_judaism.db ships)."""

    MODULE_KEY = "sacred_judaism"
    OPTIONAL_DB_NAME = "sacred_judaism.db"

    def __init__(self, voice: Any = None, optional_db: Optional[Union[str, Path]] = None,
                 cycle_start_monday: Optional[date] = None) -> None:
        """
        cycle_start_monday: Monday whose week carries parasha #1 (Bereshit).
        Default: the Monday in the week of Simchat-Torah-like Oct 26.
        """
        self.voice = voice
        self.optional_db = Path(optional_db) if optional_db else None
        self.cycle_start_monday = cycle_start_monday or date(2026, 10, 26)

    # ------------------------------------------------------------------
    def db_meta(self) -> Dict[str, str]:
        """Read-only db_meta peek into the optional database (never writes)."""
        if not self.optional_db or not self.optional_db.exists():
            return {}
        try:
            conn = sqlite3.connect(str(self.optional_db))
            try:
                rows = conn.execute("SELECT key, value FROM db_meta").fetchall()
            except sqlite3.Error:
                rows = []
            finally:
                conn.close()
            return {k: v for k, v in rows}
        except sqlite3.Error:
            return {}

    def parasha_for_date(self, d: date) -> str:
        """Static weekly cycle: ISO week distance from cycle start."""
        if not isinstance(d, date):
            raise ValueError("d must be a datetime.date")
        monday = _iso_week_monday(d)
        weeks = (monday - self.cycle_start_monday).days // 7
        idx = weeks % len(PARASHIOT)
        return PARASHIOT[idx]

    def readings_for(self, d: date) -> Dict[str, Any]:
        """Parasha reference (plus curated holiday override) for one date."""
        if not isinstance(d, date):
            raise ValueError("d must be a datetime.date")
        feast = JEWISH_FEAST_REFS.get(d.month, {}).get(d.day)
        refs: List[str]
        if feast:
            refs = [feast]
        else:
            parasha = self.parasha_for_date(d)
            refs = [f"Parascha {parasha}: Bereschit-Übersicht (Wochenabschnitt)"]
        summary = f"Jüdische Lesung für den {d.isoformat()}: {refs[0]}"
        _announce(self.voice, summary)
        return {
            "date": d.isoformat(), "references": refs,
            "parasha_week": self.parasha_for_date(d) if not feast else None,
            "texts_available": False,  # full text ships with optional DB
            "spoken_summary": summary,
        }

    def week_overview(self, d: date) -> Dict[str, Any]:
        """Parasha chain for the week (Shabbat focus)."""
        monday = _iso_week_monday(d)
        parasha = self.parasha_for_date(monday + timedelta(days=5))  # Shabbat
        summary = f"Parascha der Woche (Schabbat {monday.isoformat()}..): {parasha}"
        _announce(self.voice, summary)
        return {"week_monday": monday.isoformat(), "parasha": parasha,
                "spoken_summary": summary}
