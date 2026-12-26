"""LiveFlow OS - modules/lists_calendar.py

Lists + calendar service (Phase 3b, item 6) over liveflow.db tables
lists_items and calendar_events.

Lists: shopping / todo / note items with check-toggle semantics.
Calendar: validated ISO-8601 events, minimal .ics import (VCALENDAR/VEVENT
with SUMMARY/DTSTART/DTEND/DESCRIPTION, DATE-TIME and DATE values, unfolded
continuation lines), upcoming/today queries, due reminders, recurring
alarm helper (RRULE FREQ=DAILY;BYHOUR=H;BYMINUTE=M).

Parameterized SQL everywhere; ValueError validation on external input.
"""

from __future__ import annotations

import re
import sqlite3
from datetime import datetime, timedelta, timezone
from typing import Any, Dict, List, Optional, Tuple, Union
from pathlib import Path

LIST_TYPES = ("shopping", "todo", "note")
MAX_TITLE_CHARS = 300
MAX_ICS_CHARS = 200000
DEFAULT_REMINDER_MINUTES = 15
REMINDER_LOOKAHEAD_HOURS = 24

# daily alarm recurrence rule template (alarm_tone is a separate column)
_DAILY_ALARM_RE = re.compile(r"^FREQ=DAILY(;BYHOUR=\d{1,2})?(;BYMINUTE=\d{1,2})?$", re.I)


def _utcnow_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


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


def _parse_iso(value: str, field: str) -> datetime:
    if not isinstance(value, str) or not value.strip():
        raise ValueError(f"{field} must be a non-empty ISO 8601 string")
    try:
        dt = datetime.fromisoformat(value.strip().replace("Z", "+00:00"))
    except ValueError as exc:
        raise ValueError(f"{field} is not a valid ISO 8601 timestamp: {value!r}") from exc
    return dt


class ListsCalendarService:
    """Shopping/todo/note lists + calendar events (voice parity via injection)."""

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
    # lists
    # ------------------------------------------------------------------
    @staticmethod
    def _item_dict(row: Tuple) -> Dict[str, Any]:
        return {"id": row[0], "list_type": row[1], "title": row[2],
                "quantity": row[3], "category": row[4], "is_done": bool(row[5]),
                "due_at": row[6], "priority": row[7], "lang_code": row[8],
                "created_at": row[9], "updated_at": row[10]}

    _ITEM_COLS = ("id, list_type, title, quantity, category, is_done, due_at, "
                  "priority, lang_code, created_at, updated_at")

    def add_list_item(self, list_type: str, title: str, quantity: Optional[str] = None,
                      category: Optional[str] = None, lang_code: str = "en",
                      priority: int = 0) -> Dict[str, Any]:
        """Create a shopping/todo/note item."""
        if list_type not in LIST_TYPES:
            raise ValueError(f"list_type must be one of {LIST_TYPES}")
        if not isinstance(title, str) or not title.strip():
            raise ValueError("title must be a non-empty string")
        if len(title) > MAX_TITLE_CHARS:
            raise ValueError(f"title too long (max {MAX_TITLE_CHARS} chars)")
        if quantity is not None and not isinstance(quantity, str):
            raise ValueError("quantity must be string or None")
        if category is not None and not isinstance(category, str):
            raise ValueError("category must be string or None")
        if not isinstance(lang_code, str) or not lang_code.strip():
            raise ValueError("lang_code must be a non-empty string")
        if not isinstance(priority, int) or isinstance(priority, bool) \
                or not 0 <= priority <= 9:
            raise ValueError("priority must be int 0..9")
        now = _utcnow_iso()
        conn = self._connect()
        try:
            cur = conn.execute(
                "INSERT INTO lists_items(list_type, title, quantity, category, "
                "due_at, priority, lang_code, created_at, updated_at) "
                "VALUES(?,?,?,?,NULL,?,?,?,?)",
                (list_type, title.strip(), quantity, category, priority,
                 lang_code.strip().lower(), now, now))
            item_id = cur.lastrowid
            conn.commit()
            summary = f"{(title.strip()).capitalize()} zur {list_type}-Liste hinzugefügt"
            _announce(self.voice, summary)
            return {"id": item_id, "list_type": list_type,
                    "spoken_summary": summary}
        finally:
            conn.close()

    def check_item(self, item_id: int) -> Dict[str, Any]:
        """Toggle is_done; returns the new state."""
        if not isinstance(item_id, int) or isinstance(item_id, bool) or item_id < 1:
            raise ValueError("item_id must be int >= 1")
        conn = self._connect()
        try:
            row = conn.execute("SELECT is_done FROM lists_items WHERE id=?",
                               (item_id,)).fetchone()
            if row is None:
                raise ValueError(f"unknown item id {item_id}")
            new_state = 0 if row[0] else 1
            conn.execute(
                "UPDATE lists_items SET is_done=?, updated_at=? WHERE id=?",
                (new_state, _utcnow_iso(), item_id))
            conn.commit()
            summary = "Abgehakt" if new_state else "Wieder geöffnet"
            return {"id": item_id, "is_done": bool(new_state),
                    "spoken_summary": summary}
        finally:
            conn.close()

    def remove_item(self, item_id: int) -> Dict[str, Any]:
        if not isinstance(item_id, int) or isinstance(item_id, bool) or item_id < 1:
            raise ValueError("item_id must be int >= 1")
        conn = self._connect()
        try:
            cur = conn.execute("DELETE FROM lists_items WHERE id=?", (item_id,))
            conn.commit()
            if cur.rowcount == 0:
                raise ValueError(f"unknown item id {item_id}")
            return {"removed": item_id, "spoken_summary": "Eintrag entfernt"}
        finally:
            conn.close()

    def list_items(self, list_type: str, include_done: bool = False) -> List[Dict[str, Any]]:
        if list_type not in LIST_TYPES:
            raise ValueError(f"list_type must be one of {LIST_TYPES}")
        conn = self._connect()
        try:
            base = (f"SELECT {self._ITEM_COLS} FROM lists_items WHERE list_type=?")
            params: List[Any] = [list_type]
            if not include_done:
                base += " AND is_done=0"
            base += " ORDER BY is_done, priority DESC, id"
            return [self._item_dict(r) for r in conn.execute(base, params).fetchall()]
        finally:
            conn.close()

    # ------------------------------------------------------------------
    # calendar
    # ------------------------------------------------------------------
    @staticmethod
    def _event_dict(row: Tuple) -> Dict[str, Any]:
        return {"id": row[0], "title": row[1], "description": row[2],
                "start_at": row[3], "end_at": row[4], "all_day": bool(row[5]),
                "recurrence_rule": row[6], "reminder_minutes": row[7],
                "alarm_tone": row[8], "is_active": bool(row[9]),
                "external_uid": row[10], "created_at": row[11]}

    _EVENT_COLS = ("id, title, description, start_at, end_at, all_day, "
                   "recurrence_rule, reminder_minutes, alarm_tone, is_active, "
                   "external_uid, created_at")

    def add_event(self, title: str, start_at: str, end_at: Optional[str] = None,
                  all_day: bool = False, reminder_minutes: int = DEFAULT_REMINDER_MINUTES,
                  alarm_tone: str = "chime_soft",
                  recurrence_rule: Optional[str] = None,
                  description: Optional[str] = None,
                  external_uid: Optional[str] = None) -> Dict[str, Any]:
        """Create an event; timestamps validated via datetime.fromisoformat."""
        if not isinstance(title, str) or not title.strip():
            raise ValueError("title must be a non-empty string")
        if len(title) > MAX_TITLE_CHARS:
            raise ValueError(f"title too long (max {MAX_TITLE_CHARS} chars)")
        if not isinstance(all_day, bool):
            raise ValueError("all_day must be bool")
        if not isinstance(reminder_minutes, int) or isinstance(reminder_minutes, bool) \
                or reminder_minutes < 0 or reminder_minutes > 10080:
            raise ValueError("reminder_minutes must be int 0..10080 (one week)")
        if not isinstance(alarm_tone, str) or not alarm_tone.strip():
            raise ValueError("alarm_tone must be a non-empty string")
        if recurrence_rule is not None:
            if not isinstance(recurrence_rule, str) or not _DAILY_ALARM_RE.match(
                    recurrence_rule.strip()):
                raise ValueError("recurrence_rule must be 'FREQ=DAILY;BYHOUR=H;BYMINUTE=M'"
                                 " (or a variant without BYHOUR/BYMINUTE)")
        start_dt = _parse_iso(start_at, "start_at")
        end_dt = _parse_iso(end_at, "end_at") if end_at else None
        if end_dt and end_dt < start_dt:
            raise ValueError("end_at must not be before start_at")
        if all_day:
            start_at = start_dt.date().isoformat()
            end_at = end_dt.date().isoformat() if end_dt else None
        else:
            start_at = start_dt.isoformat(timespec="seconds")
            end_at = end_dt.isoformat(timespec="seconds") if end_dt else None
        conn = self._connect()
        try:
            cur = conn.execute(
                "INSERT INTO calendar_events(title, description, start_at, end_at, "
                "all_day, recurrence_rule, reminder_minutes, alarm_tone, is_active, "
                "external_uid, created_at) VALUES(?,?,?,?,?,?,?,?,1,?,?)",
                (title.strip(), description, start_at, end_at, int(all_day),
                 recurrence_rule, reminder_minutes, alarm_tone.strip(),
                 external_uid, _utcnow_iso()))
            event_id = cur.lastrowid
            conn.commit()
            summary = f"Termin {title.strip()} gespeichert"
            _announce(self.voice, summary)
            return {"id": event_id, "title": title.strip(),
                    "spoken_summary": summary}
        finally:
            conn.close()

    def remove_event(self, event_id: int) -> Dict[str, Any]:
        """Soft-delete (is_active=0); re-removing an inactive event raises."""
        if not isinstance(event_id, int) or isinstance(event_id, bool) or event_id < 1:
            raise ValueError("event_id must be int >= 1")
        conn = self._connect()
        try:
            row = conn.execute(
                "SELECT id, is_active FROM calendar_events WHERE id=?",
                (event_id,)).fetchone()
            if row is None:
                raise ValueError(f"unknown event id {event_id}")
            if not row[1]:
                raise ValueError(f"event {event_id} is already removed")
            conn.execute("UPDATE calendar_events SET is_active=0 WHERE id=?",
                         (event_id,))
            conn.commit()
            return {"removed": event_id, "spoken_summary": "Termin entfernt"}
        finally:
            conn.close()

    def upcoming(self, n: int = 10, now: Optional[datetime] = None) -> List[Dict[str, Any]]:
        """Active events ordered by start_at (optionally from a custom now)."""
        if not isinstance(n, int) or isinstance(n, bool) or n < 1:
            raise ValueError("n must be int >= 1")
        conn = self._connect()
        try:
            rows = conn.execute(
                f"SELECT {self._EVENT_COLS} FROM calendar_events WHERE is_active=1 "
                "ORDER BY start_at LIMIT ?", (n,)).fetchall()
            return [self._event_dict(r) for r in rows]
        finally:
            conn.close()

    def today(self, now: Optional[datetime] = None) -> List[Dict[str, Any]]:
        """Active events whose start_at falls on the local calendar day."""
        ref = now or datetime.now().astimezone()
        day = ref.strftime("%Y-%m-%d")
        conn = self._connect()
        try:
            rows = conn.execute(
                f"SELECT {self._EVENT_COLS} FROM calendar_events WHERE is_active=1 "
                "AND substr(start_at, 1, 10)=? ORDER BY start_at", (day,)).fetchall()
            return [self._event_dict(r) for r in rows]
        finally:
            conn.close()

    def due_reminders(self, now: Optional[datetime] = None,
                      lookahead_hours: int = REMINDER_LOOKAHEAD_HOURS
                      ) -> List[Dict[str, Any]]:
        """Events whose (start_at - reminder_minutes) falls inside the
        [now, now + lookahead] window (recurring alarms count per rule)."""
        ref = (now or datetime.now()).astimezone()
        conn = self._connect()
        try:
            rows = conn.execute(
                f"SELECT {self._EVENT_COLS} FROM calendar_events "
                "WHERE is_active=1 AND reminder_minutes IS NOT NULL").fetchall()
        finally:
            conn.close()
        due: List[Dict[str, Any]] = []
        for row in rows:
            event = self._event_dict(row)
            start = _parse_iso(event["start_at"], "start_at")
            if start.tzinfo is None:
                start = start.astimezone()
            mins = event["reminder_minutes"] or 0
            alarm_at = start - timedelta(minutes=mins)
            if alarm_at.tzinfo is None:
                alarm_at = alarm_at.astimezone()
            delta_start = (alarm_at - ref).total_seconds()
            # recurring daily alarm: roll forward to today/next occurrence
            if event["recurrence_rule"] and delta_start + mins * 60 < 0:
                try:
                    hh = int(re.search(r"BYHOUR=(\d{1,2})", event["recurrence_rule"],
                                       re.I).group(1))
                    mm = int(re.search(r"BYMINUTE=(\d{1,2})", event["recurrence_rule"],
                                      re.I).group(1))
                except (AttributeError, ValueError):
                    hh, mm = start.hour, start.minute
                candidate = ref.replace(hour=hh, minute=mm, second=0, microsecond=0)
                if candidate < ref:
                    candidate += timedelta(days=1)
                alarm_at = candidate - timedelta(minutes=mins)
                delta_start = (alarm_at - ref).total_seconds()
            if 0 <= delta_start <= lookahead_hours * 3600:
                event["alarm_at"] = alarm_at.isoformat(timespec="seconds")
                event["in_minutes"] = round(delta_start / 60.0, 1)
                due.append(event)
        due.sort(key=lambda e: e["in_minutes"])
        return due

    # ------------------------------------------------------------------
    # .ics import (minimal, defensive)
    # ------------------------------------------------------------------
    def import_ics(self, text: str) -> Dict[str, Any]:
        """Minimal VCALENDAR/VEVENT parser; returns {'count': N, 'ids': [...]}.

        Handles: folded lines (continuation with leading space/tab),
        SUMMARY/DTSTART/DTEND/DESCRIPTION, 'DATE-TIME' (with Z or tz suffix)
        and 'DATE' (VALUE=DATE or 8-digit) values. Skips malformed events.
        """
        if not isinstance(text, str) or not text.strip():
            raise ValueError("ics text must be a non-empty string")
        if len(text) > MAX_ICS_CHARS:
            raise ValueError("ics text too large")
        # unfold: continuation lines start with a single space or tab
        text = text.replace("\r\n", "\n").replace("\r", "\n")
        lines: List[str] = []
        for raw in text.split("\n"):
            if raw[:1] in (" ", "\t") and lines:
                lines[-1] += raw[1:]
            else:
                lines.append(raw)
        events: List[Dict[str, Optional[str]]] = []
        current: Optional[Dict[str, Optional[str]]] = None
        for line in lines:
            stripped = line.strip()
            if stripped.upper().startswith("BEGIN:VEVENT"):
                current = {"summary": None, "dtstart": None, "dtend": None,
                           "description": None}
            elif stripped.upper().startswith("END:VEVENT"):
                if current and current["dtstart"]:
                    events.append(current)
                current = None
            elif current is not None and ":" in stripped:
                name_part, _, value = stripped.partition(":")
                name = name_part.split(";", 1)[0].upper()
                params = name_part.upper()
                value = value.strip()
                if name == "SUMMARY":
                    current["summary"] = value
                elif name == "DESCRIPTION":
                    current["description"] = value
                elif name == "DTSTART":
                    current["dtstart"] = value
                    current["dtstart_is_date"] = "VALUE=DATE" in params
                elif name == "DTEND":
                    current["dtend"] = value
                    current["dtend_is_date"] = "VALUE=DATE" in params
        ids: List[int] = []
        skipped = 0
        for ev in events:
            if not ev["dtstart"]:
                skipped += 1
                continue
            try:
                result = self.add_event(
                    title=ev["summary"] or "(ohne Titel)",
                    start_at=ev["dtstart"],
                    end_at=ev["dtend"],
                    all_day=bool(ev.get("dtstart_is_date")),
                    description=ev["description"])
                ids.append(result["id"])
            except ValueError:
                skipped += 1
        summary = f"{len(ids)} Termine importiert"
        _announce(self.voice, summary)
        return {"count": len(ids), "ids": ids, "skipped": skipped,
                "spoken_summary": summary}

    # ------------------------------------------------------------------
    # recurring alarms convenience
    # ------------------------------------------------------------------
    def create_daily_alarm(self, hour: int, minute: int,
                           label: Optional[str] = None,
                           reminder_minutes: int = 0,
                           alarm_tone: str = "chime_soft") -> Dict[str, Any]:
        """Recurring daily alarm as a calendar event with
        recurrence_rule='FREQ=DAILY;BYHOUR=H;BYMINUTE=M'."""
        if not isinstance(hour, int) or isinstance(hour, bool) \
                or not 0 <= hour <= 23:
            raise ValueError("hour must be int 0..23")
        if not isinstance(minute, int) or isinstance(minute, bool) \
                or not 0 <= minute <= 59:
            raise ValueError("minute must be int 0..59")
        title = label or f"Wecker {hour:02d}:{minute:02d}"
        rule = f"FREQ=DAILY;BYHOUR={hour};BYMINUTE={minute}"
        # anchor at the next occurrence so upcoming()/due_reminders() see it
        ref = datetime.now().astimezone()
        anchor = ref.replace(hour=hour, minute=minute, second=0, microsecond=0)
        if anchor <= ref:
            anchor += timedelta(days=1)
        return self.add_event(title=title, start_at=anchor.isoformat(timespec="seconds"),
                              reminder_minutes=reminder_minutes, alarm_tone=alarm_tone,
                              recurrence_rule=rule)
