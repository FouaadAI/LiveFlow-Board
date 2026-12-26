"""LiveFlow OS - modules/travel_emergency.py

Phase 8: Gast-Modus & Offline-Reise-/Notfall-Karte.

  - Guest mode: a fast, restricted session WITHOUT any access to personal
    user data (diary/notes/settings are hidden); guest can use sacred/
    recipes/reader only.
  - Emergency card: emergency contacts, allergies, blood type, preconditions
    - either PIN-protected on-device or lock-screen visible (user choice).
  - Offline currency converter (manual factors via QuickNotesCalc), local
    IANA timezone switching (zoneinfo), item finder passthrough.

Rules honored: privacy sandbox (guest never sees personal data), offline
normal state, parameterized SQL, i18n spoken parity.
"""

from __future__ import annotations

import sqlite3
import threading
from datetime import datetime
from pathlib import Path
from typing import Any, Dict, List, Optional

from modules import i18n
from modules.quick_notes_calc import QuickNotesCalc

# modules guests may access (privacy allowlist - everything else refused)
GUEST_MODULES = frozenset({"mushaf", "recipes", "reader", "prayer_times",
                           "calculator", "travel", "emergency"})


class GuestSession:
    """Stateless-ish guest session with personal-data lockdown."""

    def __init__(self, allowed: Optional[frozenset] = None) -> None:
        self.allowed = allowed or GUEST_MODULES
        self.started_at = datetime.now()

    def can_access(self, module: str) -> bool:
        return (module or "").casefold() in self.allowed


class EmergencyCard:
    """Local emergency card (contacts, allergies, blood type, conditions)."""

    def __init__(self, db_path: Optional[Path] = None,
                 voice: Any = None, announce_lang: str = "de") -> None:
        self.db_path = Path(db_path) if db_path else Path("storage/emergency.db")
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
                CREATE TABLE IF NOT EXISTS emergency_card (
                    id INTEGER PRIMARY KEY CHECK (id = 1),
                    blood_group TEXT,
                    allergies TEXT,
                    preconditions TEXT,
                    contacts TEXT,          -- JSON: [{"name":..., "phone":...}]
                    lockscreen_visible INTEGER NOT NULL DEFAULT 0,
                    pin_protected INTEGER NOT NULL DEFAULT 1,
                    updated_at TEXT
                )
            """)

    def set(self, blood_group: Optional[str] = None,
            allergies: Optional[List[str]] = None,
            preconditions: Optional[List[str]] = None,
            contacts: Optional[List[Dict[str, str]]] = None,
            lockscreen_visible: Optional[bool] = None,
            pin_protected: Optional[bool] = None) -> Dict[str, Any]:
        import json as _json
        from modules.system_guard import _utcnow_iso
        for lst in (allergies, preconditions, contacts):
            if lst is not None and not isinstance(lst, list):
                raise ValueError("allergies/preconditions/contacts must be lists")
        with self._lock, self._connect() as conn:
            conn.execute("""
                INSERT INTO emergency_card(id, blood_group, allergies,
                    preconditions, contacts, lockscreen_visible, pin_protected,
                    updated_at)
                VALUES(1, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    blood_group=COALESCE(excluded.blood_group, blood_group),
                    allergies=COALESCE(excluded.allergies, allergies),
                    preconditions=COALESCE(excluded.preconditions, preconditions),
                    contacts=COALESCE(excluded.contacts, contacts),
                    lockscreen_visible=COALESCE(excluded.lockscreen_visible,
                                                lockscreen_visible),
                    pin_protected=COALESCE(excluded.pin_protected, pin_protected),
                    updated_at=excluded.updated_at
            """, (blood_group,  # None -> COALESCE keeps existing on update
                  _json.dumps(allergies or [], ensure_ascii=False),
                  _json.dumps(preconditions or [], ensure_ascii=False),
                  _json.dumps(contacts or [], ensure_ascii=False),
                  int(lockscreen_visible) if lockscreen_visible is not None else 0,
                  int(pin_protected) if pin_protected is not None else 1,
                  _utcnow_iso()))
        return {"ok": True}

    def view(self, pin_ok: bool = False) -> Dict[str, Any]:
        """Read the card. pin_protected cards need pin_ok=True UNLESS the
        user chose lockscreenvisibility for the emergency summary."""
        import json as _json
        with self._lock, self._connect() as conn:
            row = conn.execute(
                "SELECT blood_group, allergies, preconditions, contacts, "
                "lockscreen_visible, pin_protected FROM emergency_card WHERE id=1"
            ).fetchone()
        if row is None:
            return {"ok": False, "reason": "card_not_configured"}
        blood, allergies_json, precond_json, contacts_json, lock_vis, pin_prot = row
        lockscreen_ok = bool(lock_vis)
        if pin_prot and not (pin_ok or lockscreen_ok):
            return {"ok": False, "reason": "pin_required",
                    "lockscreen_summary": self._lockscreen_summary(row)}
        card = {
            "blood_group": blood or None,
            "allergies": _json.loads(allergies_json or "[]"),
            "preconditions": _json.loads(precond_json or "[]"),
            "contacts": _json.loads(contacts_json or "[]"),
            "lockscreen_visible": bool(lock_vis),
            "pin_protected": bool(pin_prot),
        }
        spoken = i18n.t("travel.emergency", self.announce_lang)
        return {"ok": True, **card, "spoken": spoken}

    @staticmethod
    def _lockscreen_summary(row: tuple) -> str:
        import json as _json
        blood, allergies_json = row[0], row[1]
        parts = []
        if blood:
            parts.append(blood)
        try:
            al = _json.loads(allergies_json or "[]")
            if al:
                parts.append("Allergien: " + ", ".join(str(a) for a in al[:3]))
        except Exception:
            pass
        return " | ".join(parts) or "Keine Angaben"


class TravelUtilities:
    """Offline currency + IANA timezone switching."""

    def __init__(self, system_tz: str = "Europe/Berlin") -> None:
        self.system_tz = system_tz

    @staticmethod
    def currency(amount: float, from_cur: str, to_cur: str) -> Dict[str, Any]:
        return QuickNotesCalc.currency_convert(amount, from_cur, to_cur)

    def zone_time(self, iana_zone: str, at_utc: Optional[datetime] = None) -> Dict[str, Any]:
        """Local time in an IANA zone (offline: zoneinfo has the tables)."""
        from zoneinfo import ZoneInfo
        try:
            zone = ZoneInfo((iana_zone or "").strip())
        except Exception:
            return {"ok": False, "reason": "unknown_zone", "zone": iana_zone}
        utc = at_utc or datetime.now(__import__("zoneinfo").ZoneInfo("UTC"))
        local = utc.astimezone(zone)
        return {"ok": True, "zone": str(zone), "local": local.isoformat(),
                "utc_offset": local.strftime("%z"), "dst_active":
                    bool(local.dst())}

    def guest_handoff(self) -> GuestSession:
        return GuestSession()
