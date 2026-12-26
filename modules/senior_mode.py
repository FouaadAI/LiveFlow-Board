"""LiveFlow OS - modules/senior_mode.py

Phase 8: Senioren- & Motorik-Modus (Calm-Touch & Senior Mode).

  - Touch debounce: tremor/double-tap suppression (same target within the
    debounce window counts as ONE activation, not two).
  - Reduced home: 4-6 extra-large tiles (subset of modules).
  - Medication / drink reminders with a REAL confirm step ("Einnahme
    bestätigen" - not auto-dismissed), i18n spoken parity.

Pure in-memory + injected clock; no DB writes needed (reminder state lives
in liveflow.db via health routines elsewhere); stdlib only.
"""

from __future__ import annotations

import threading
from typing import Any, Callable, Dict, List, Optional

from modules import i18n

DEFAULT_DEBOUNCE_S = 1.2
MAX_TILES = 6


class CalmTouchDebouncer:
    """Touch debounce against tremor: rapid re-taps collapse to one event."""

    def __init__(self, debounce_s: float = DEFAULT_DEBOUNCE_S,
                 clock: Optional[Callable[[], float]] = None) -> None:
        self.debounce_s = float(debounce_s)
        self.clock = clock or (lambda: __import__("time").monotonic())
        self._lock = threading.Lock()
        self._last: Dict[str, float] = {}

    def tap(self, target: str) -> Dict[str, Any]:
        """Returns accepted=True for the FIRST tap; repeats inside the
        window are rejected (accepted=False) and counted."""
        now = self.clock()
        target = str(target or "")
        with self._lock:
            last = self._last.get(target)
            if last is not None and (now - last) < self.debounce_s:
                return {"accepted": False, "target": target,
                        "cooldown_s": round(self.debounce_s - (now - last), 3)}
            self._last[target] = now
            return {"accepted": True, "target": target}


class SeniorMode:
    """Reduced-UI mode with medication/drink reminders + confirm flow."""

    def __init__(self, voice: Any = None, announce_lang: str = "de",
                 tiles: Optional[List[str]] = None) -> None:
        self.voice = voice
        self.announce_lang = announce_lang
        self.tiles = (tiles or ["mushaf", "recipes", "reader", "briefing",
                                "photos_family", "call_help"])[:MAX_TILES]
        self.debounce = CalmTouchDebouncer()
        self._lock = threading.Lock()
        # meds schedule: [{name, at_hour, taken_day_flags}]
        self._meds: List[Dict[str, Any]] = []
        self._pending_confirm: List[Dict[str, Any]] = []
        self._drink_interval_min = 120

    # ------------------------------------------------------------------
    def home_tiles(self) -> List[Dict[str, Any]]:
        """Extra-large reduced home layout (4-6 tiles)."""
        return [{"tile": t, "index": i, "font_scale": "xl"}
                for i, t in enumerate(self.tiles)]

    # ------------------------------------------------------------------
    # medication ("Einnahme bestätigen" flow)
    # ------------------------------------------------------------------
    def add_medication(self, name: str, at_hour: int) -> Dict[str, Any]:
        name = str(name or "").strip()
        if not name or len(name) > 60:
            raise ValueError("med name required (max 60)")
        if not isinstance(at_hour, int) or not 0 <= at_hour <= 23:
            raise ValueError("at_hour must be int 0..23")
        with self._lock:
            self._meds.append({"name": name, "at_hour": at_hour,
                               "last_confirmed_day": None})
        return {"ok": True, "name": name, "at_hour": at_hour}

    def due_meds(self, now_hour: Optional[int] = None) -> List[str]:
        now_hour = now_hour if now_hour is not None else 12
        with self._lock:
            return [m["name"] for m in self._meds
                    if m["last_confirmed_day"] is None
                    and m["at_hour"] <= now_hour]

    def med_due_now(self, now_hour: Optional[int] = None,
                    today: Optional[str] = None) -> Dict[str, Any]:
        """First unconfirmed med at/before this hour -> confirmation flow."""
        now_hour = now_hour if now_hour is not None else 12
        today = today or "day"
        with self._lock:
            for m in self._meds:
                if m["at_hour"] <= now_hour and m["last_confirmed_day"] != today:
                    spoken = (f"{m['name']} time. "
                              + i18n.t("senior.med_confirm", self.announce_lang))
                    entry = {"name": m["name"],
                             "confirm_required": True,
                             "confirm_token": f"med:{m['name']}",
                             "spoken": spoken}
                    if self.voice:
                        try:
                            self.voice.announce(spoken)
                        except Exception:
                            pass
                    return entry
        return {"name": None, "confirm_required": False}

    def confirm_med(self, name: str, today: Optional[str] = None) -> Dict[str, Any]:
        """REAL confirmation ('Einnahme bestätigen') - marks day as taken."""
        today = today or "day"
        name = str(name or "").strip()
        with self._lock:
            for m in self._meds:
                if m["name"].casefold() == name.casefold():
                    m["last_confirmed_day"] = today
                    if self.voice:
                        try:
                            self.voice.announce(
                                f"{m['name']} bestätigt.")
                        except Exception:
                            pass
                    return {"ok": True, "name": m["name"], "confirmed": True}
        return {"ok": False, "reason": "unknown_med"}

    # ------------------------------------------------------------------
    # water reminders
    # ------------------------------------------------------------------
    def drink_check(self, minutes_since_last: Optional[int]) -> Dict[str, Any]:
        mins = int(minutes_since_last or self._drink_interval_min)
        if mins >= self._drink_interval_min:
            return {"drink_reminder": True,
                    "spoken": "Zeit zu trinken. Ein Glas Wasser."}
        return {"drink_reminder": False,
                "next_in_min": self._drink_interval_min - mins}

    # ------------------------------------------------------------------
    # touch integration
    # ------------------------------------------------------------------
    def touch(self, target: str) -> Dict[str, Any]:
        """Debounced touch (motor tremor safety)."""
        return self.debounce.tap(target)
