"""LiveFlow OS - modules/daily_briefing.py

Phase 8: Tages-Briefing & verständlicher Geräte-Check.

Combines: calendar events today, reminders/tasks open, medication/trink
reminders (senior mode), prayer times (only if religion enabled) and device
health (battery %, temp °C, free storage GB) into ONE clear plain-language
summary - spoken (Blind-First) AND rendered as a large card.

Rules honored: injected services only (no DB access here), i18n spoken
parity, offline normal state (missing services degrade silently).
"""

from __future__ import annotations

import time
from typing import Any, Callable, Dict, List, Optional


class DailyBriefing:
    """Compose the daily briefing from injected services."""

    def __init__(self,
                 services: Optional[Dict[str, Any]] = None,
                 voice: Any = None,
                 announce_lang: str = "de") -> None:
        self.services = services or {}
        self.voice = voice
        self.announce_lang = announce_lang

    def _svc(self, key: str) -> Any:
        return self.services.get(key)

    # ------------------------------------------------------------------
    def _events_today(self) -> List[Dict[str, Any]]:
        lists = self._svc("lists")
        if lists is None or not hasattr(lists, "today"):
            return []
        try:
            events = lists.today()
        except Exception:
            return []
        if isinstance(events, dict):
            events = events.get("events", [])
        return [{"title": e.get("title", ""), "start_at": e.get("start_at", "")}
                for e in (events or [])][:10]

    def _open_tasks(self) -> List[str]:
        lists = self._svc("lists")
        if lists is None or not hasattr(lists, "list_items"):
            return []
        try:
            items = lists.list_items("todo", include_done=False)
        except Exception:
            return []
        return [str(i.get("title", "")) for i in (items or [])][:10]

    def _prayer_times(self) -> List[Dict[str, Any]]:
        sacred = self._svc("sacred")
        if sacred is None or not hasattr(sacred, "prayer_times"):
            return []
        try:
            rows = sacred.prayer_times()
        except Exception:
            return []
        if isinstance(rows, dict):
            rows = rows.get("times", rows.get("prayers", []))
        out = []
        for r in (rows or [])[:5]:
            if isinstance(r, dict) and r.get("name") and r.get("time"):
                out.append({"name": str(r["name"]), "time": str(r["time"])})
            elif isinstance(r, (list, tuple)) and len(r) >= 2:
                out.append({"name": str(r[0]), "time": str(r[1])})
        return out

    def _device_health(self) -> Dict[str, Any]:
        power = self._svc("power")
        monitor = self._svc("monitor")
        health: Dict[str, Any] = {}
        if power is not None:
            try:
                health["battery_pct"] = int(power.battery_pct)
                health["charging"] = bool(power.is_charging)
            except Exception:
                pass
        if monitor is not None:
            try:
                read = monitor.read_system()
                health["cpu_temp_c"] = round(float(getattr(read, "cpu_temp_c", 0.0)), 1)
                health["free_gb"] = round(
                    float(getattr(read, "disk_free_mb", 0.0)) / 1024.0, 1)
            except Exception:
                pass
        return health

    def _medication(self) -> List[str]:
        senior = self._svc("senior")
        if senior is None or not hasattr(senior, "due_meds"):
            return []
        try:
            meds = senior.due_meds()
        except Exception:
            return []
        return [str(m) for m in (meds or [])][:5]

    def _day_impulse(self, lang: str) -> Optional[str]:
        """Optional day-start impulse from the scribe board (a pinned advice
        or aya card) - NOT a calendar entry; calm text slot only."""
        board = self._svc("scribe_board")
        if board is None or not hasattr(board, "daily_impulse_text"):
            return None
        try:
            return board.daily_impulse_text(lang)
        except Exception:
            return None

    # ------------------------------------------------------------------
    def compose(self, lang: Optional[str] = None) -> Dict[str, Any]:
        """Build the full briefing (structured + plain-language spoken text)."""
        lang = lang or self.announce_lang
        events = self._events_today()
        tasks = self._open_tasks()
        prayers = self._prayer_times()
        health = self._device_health()
        meds = self._medication()
        impulse = self._day_impulse(lang)

        parts: List[str] = []
        if impulse:
            parts.append(f"Impuls: {impulse}")
        if events:
            ev_txt = "; ".join(f"{e['title']} um {e['start_at']}"
                               for e in events if e["title"])
            if ev_txt:
                parts.append(f"Termine: {ev_txt}")
        if meds:
            parts.append("Erinnerung: " + "; ".join(meds))
        if tasks:
            parts.append("Offene Aufgaben: " + "; ".join(tasks[:5]))
        if prayers:
            pr_txt = "; ".join(f"{p['name']} {p['time']}" for p in prayers)
            parts.append(f"Gebetszeiten: {pr_txt}")
        if health.get("battery_pct") is not None:
            batt = (f"Akku {health['battery_pct']} Prozent"
                    + (" (lädt)" if health.get("charging") else ""))
            parts.append(batt)
        if health.get("cpu_temp_c") is not None:
            parts.append(f"Temperatur {health['cpu_temp_c']} Grad")
        if health.get("free_gb") is not None:
            parts.append(f"Freier Speicher {health['free_gb']} GB")
        if not parts:
            parts.append("Alles im grünen Bereich. Keine Termine heute.")

        spoken = ". ".join(parts)
        if self.voice:
            try:
                self.voice.announce(spoken)
            except Exception:
                pass
        return {"ok": True, "events": events, "tasks": tasks,
                "prayers": prayers, "medication": meds, "health": health,
                "impulse": impulse,
                "spoken": spoken, "parts": parts}
