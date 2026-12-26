"""LiveFlow OS - modules/health_coach.py

Health coach service (Phase 3b, item 8) over liveflow.db tables
health_routines + health_logs, plus in-memory focus sessions.

Features:
  - routines(): parsed titles_json/steps_json views of health_routines
  - start_routine(slug): step list with per-step timer_sec; a session
    object tracks per-step completion in memory (log_step_completion)
  - log()/logs(): health_logs insert + filtered reads
  - pomodoro_schedule(cycles): calendar-free in-memory generator
    (25 min work / 5 min break / 15-min long break every 4 cycles)
  - breathing_478(cycles): 4-7-8 step timings from the DB routine or
    fallback timings (4s/7s/8s per cycle)
  - weekly_summary(): last-7-day aggregates (workouts count/minutes,
    water total, weight delta)

Parameterized SQL everywhere; ValueError validation.
"""

from __future__ import annotations

import json
import sqlite3
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from typing import Any, Dict, List, Optional, Union
from pathlib import Path

ROUTINE_CATEGORIES = ("workout", "stretch", "breathing", "focus")
LOG_TYPES = ("weight", "workout", "water", "sleep", "heart_rate", "mood",
             "supplement", "other")

POMODORO_WORK_MIN = 25
POMODORO_BREAK_MIN = 5
POMODORO_LONG_BREAK_MIN = 15
POMODORO_LONG_EVERY = 4

BREATHING_INHALE_SEC = 4
BREATHING_HOLD_SEC = 7
BREATHING_EXHALE_SEC = 8


def _now() -> datetime:
    return datetime.now()


def _utcnow_iso() -> str:
    return datetime.utcnow().strftime("%Y-%m-%dT%H:%M:%SZ")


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


@dataclass
class RoutineSession:
    """In-memory routine session: which steps were completed."""
    routine_id: int
    slug: str
    steps: List[Dict[str, Any]] = field(default_factory=list)
    completions: Dict[int, bool] = field(default_factory=dict)  # step_idx -> ok
    started_at: str = ""

    def progress(self) -> Dict[str, Any]:
        done = [i for i, ok in sorted(self.completions.items()) if ok]
        failed = [i for i, ok in sorted(self.completions.items()) if not ok]
        return {"routine_id": self.routine_id, "slug": self.slug,
                "total_steps": len(self.steps), "completed": done,
                "failed": failed, "pct": round(100.0 * len(done)
                                               / max(1, len(self.steps)), 1)}


@dataclass
class FocusSession:
    """In-memory pomodoro focus session."""
    session_id: int
    cycles: int
    schedule: List[Dict[str, Any]] = field(default_factory=list)
    started_at: str = ""


class HealthCoachService:
    """Health routines, logs, focus + breathing timers (voice parity)."""

    def __init__(self, liveflow_db: Union[str, Path], voice: Any = None) -> None:
        self.db_path = Path(liveflow_db)
        if not self.db_path.exists():
            raise FileNotFoundError(f"liveflow db not found: {self.db_path}")
        self.voice = voice
        self._sessions: Dict[int, RoutineSession] = {}
        self._focus_sessions: Dict[int, FocusSession] = {}
        self._next_focus_id = 1

    def _connect(self) -> sqlite3.Connection:
        conn = sqlite3.connect(str(self.db_path))
        conn.execute("PRAGMA foreign_keys=ON")
        return conn

    # ------------------------------------------------------------------
    # routines
    # ------------------------------------------------------------------
    @staticmethod
    def _parse_steps(steps_json: str, lang_code: str = "de") -> List[Dict[str, Any]]:
        """steps_json rows -> [{step, text, timer_sec}] using the requested
        language (de preferred, en fallback) for the text field."""
        try:
            raw = json.loads(steps_json or "[]")
        except json.JSONDecodeError:
            return []
        steps = []
        for s in raw:
            if not isinstance(s, dict):
                continue
            text_de = s.get("text_de")
            text_en = s.get("text_en")
            text_plain = s.get("text")
            text = text_plain if isinstance(text_plain, str) else (
                (text_de if lang_code == "de" and text_de else None)
                or text_en or text_de or "")
            timer = s.get("timer_sec")
            try:
                timer_s = int(timer) if timer is not None else None
            except (TypeError, ValueError):
                timer_s = None
            try:
                num = int(s.get("step") or len(steps) + 1)
            except (TypeError, ValueError):
                num = len(steps) + 1
            steps.append({"step": num, "text": text, "timer_sec": timer_s})
        return steps

    def routines(self) -> List[Dict[str, Any]]:
        """Parsed routine list (title from titles_json first language)."""
        conn = self._connect()
        try:
            rows = conn.execute(
                "SELECT id, slug, title_json, category, duration_sec, steps_json "
                "FROM health_routines ORDER BY id").fetchall()
        finally:
            conn.close()
        out = []
        for r in rows:
            try:
                titles = json.loads(r[2] or "{}")
            except json.JSONDecodeError:
                titles = {}
            title = (titles.get("de") or titles.get("en")
                     or next(iter(titles.values()), r[1]))
            steps = self._parse_steps(r[5])
            out.append({"id": r[0], "slug": r[1], "title": title,
                        "category": r[3], "duration_sec": r[4],
                        "steps": steps, "step_count": len(steps)})
        return out

    def start_routine(self, slug: str) -> Dict[str, Any]:
        """Return steps with timer metadata and open a session object."""
        if not isinstance(slug, str) or not slug.strip():
            raise ValueError("slug must be a non-empty string")
        conn = self._connect()
        try:
            row = conn.execute(
                "SELECT id, slug, title_json, category, duration_sec, steps_json "
                "FROM health_routines WHERE slug=?", (slug.strip(),)).fetchone()
        finally:
            conn.close()
        if row is None:
            raise ValueError(f"unknown routine slug '{slug}'")
        try:
            titles = json.loads(row[2] or "{}")
        except json.JSONDecodeError:
            titles = {}
        title = titles.get("de") or titles.get("en") or row[1]
        steps = self._parse_steps(row[5])
        session = RoutineSession(routine_id=row[0], slug=row[1], steps=steps,
                                 started_at=_utcnow_iso())
        self._sessions[row[0]] = session
        summary = f"Routine gestartet: {title}, {len(steps)} Schritte"
        _announce(self.voice, summary)
        return {"routine_id": row[0], "slug": row[1], "title": title,
                "category": row[3], "duration_sec": row[4],
                "steps": steps, "session": session,
                "spoken_summary": summary}

    def log_step_completion(self, routine_id: int, step_idx: int, ok: bool = True) -> Dict[str, Any]:
        """Record per-step completion in the in-memory session object."""
        if not isinstance(routine_id, int) or isinstance(routine_id, bool) or routine_id < 1:
            raise ValueError("routine_id must be int >= 1")
        if not isinstance(step_idx, int) or isinstance(step_idx, bool) or step_idx < 0:
            raise ValueError("step_idx must be int >= 0")
        if not isinstance(ok, bool):
            raise ValueError("ok must be bool")
        session = self._sessions.get(routine_id)
        if session is None:
            raise ValueError(f"no active session for routine {routine_id}"
                             " - call start_routine() first")
        if step_idx >= len(session.steps):
            raise ValueError(f"step_idx must be 0..{len(session.steps) - 1}")
        session.completions[step_idx] = ok
        return session.progress()

    # ------------------------------------------------------------------
    # logs
    # ------------------------------------------------------------------
    def log(self, log_type: str, numeric_value: Optional[float] = None,
            unit: Optional[str] = None, note: Optional[str] = None,
            routine_id: Optional[int] = None,
            logged_at: Optional[str] = None) -> Dict[str, Any]:
        """Insert a health_logs row (weight/workout/water/...)."""
        if log_type not in LOG_TYPES:
            raise ValueError(f"log_type must be one of {LOG_TYPES}")
        if numeric_value is not None and (isinstance(numeric_value, bool)
                                          or not isinstance(numeric_value, (int, float))):
            raise ValueError("numeric_value must be number or None")
        if unit is not None and not isinstance(unit, str):
            raise ValueError("unit must be string or None")
        if note is not None and not isinstance(note, str):
            raise ValueError("note must be string or None")
        if routine_id is not None and (not isinstance(routine_id, int)
                                       or isinstance(routine_id, bool) or routine_id < 1):
            raise ValueError("routine_id must be int >= 1 or None")
        conn = self._connect()
        try:
            cur = conn.execute(
                "INSERT INTO health_logs(log_type, numeric_value, unit, note, "
                "routine_id, logged_at) VALUES(?,?,?,?,?,?)",
                (log_type, numeric_value, unit, note, routine_id,
                 logged_at or _utcnow_iso()))
            conn.commit()
            entry_id = cur.lastrowid
            verb = {"weight": "Gewicht erfasst", "workout": "Workout erfasst",
                    "water": "Trinkmenge erfasst"}.get(log_type,
                                                       f"{log_type} erfasst")
            summary = verb + (f": {numeric_value:g} {unit}"
                              if numeric_value is not None and unit else "")
            _announce(self.voice, summary)
            return {"id": entry_id, "log_type": log_type,
                    "spoken_summary": summary}
        finally:
            conn.close()

    def logs(self, log_type: Optional[str] = None, since_days: int = 7) -> List[Dict[str, Any]]:
        """Filtered health_logs rows newest-first."""
        if log_type is not None and log_type not in LOG_TYPES:
            raise ValueError(f"log_type must be one of {LOG_TYPES} or None")
        if not isinstance(since_days, int) or isinstance(since_days, bool) or since_days < 1:
            raise ValueError("since_days must be int >= 1")
        cutoff = (_now() - timedelta(days=since_days)).strftime("%Y-%m-%dT%H:%M:%SZ")
        conn = self._connect()
        try:
            base = ("SELECT id, log_type, numeric_value, unit, note, routine_id, "
                    "logged_at FROM health_logs WHERE logged_at >= ?")
            params: List[Any] = [cutoff]
            if log_type:
                base += " AND log_type=?"
                params.append(log_type)
            base += " ORDER BY logged_at DESC, id DESC"
            return [dict(zip(("id", "log_type", "numeric_value", "unit", "note",
                              "routine_id", "logged_at"), r))
                    for r in conn.execute(base, params).fetchall()]
        finally:
            conn.close()

    # ------------------------------------------------------------------
    # focus / pomodoro
    # ------------------------------------------------------------------
    def pomodoro_schedule(self, cycles: int) -> List[Dict[str, Any]]:
        """Pure in-memory generator: work/break blocks (25/5, long break 15
        after every 4th cycle). No calendar dependency."""
        if not isinstance(cycles, int) or isinstance(cycles, bool) \
                or not 1 <= cycles <= 12:
            raise ValueError("cycles must be int 1..12")
        blocks: List[Dict[str, Any]] = []
        minute_cursor = 0
        for cycle in range(1, cycles + 1):
            blocks.append({"phase": "work", "cycle": cycle,
                           "start_min": minute_cursor,
                           "duration_min": POMODORO_WORK_MIN})
            minute_cursor += POMODORO_WORK_MIN
            if cycle % POMODORO_LONG_EVERY == 0:
                blocks.append({"phase": "long_break", "cycle": cycle,
                               "start_min": minute_cursor,
                               "duration_min": POMODORO_LONG_BREAK_MIN})
                minute_cursor += POMODORO_LONG_BREAK_MIN
            elif cycle < cycles:
                blocks.append({"phase": "break", "cycle": cycle,
                               "start_min": minute_cursor,
                               "duration_min": POMODORO_BREAK_MIN})
                minute_cursor += POMODORO_BREAK_MIN
        return blocks

    def create_focus_session(self, cycles: int = 4) -> Dict[str, Any]:
        """Open a focus (pomodoro) session; in-memory only."""
        schedule = self.pomodoro_schedule(cycles)
        session = FocusSession(session_id=self._next_focus_id, cycles=cycles,
                               schedule=schedule, started_at=_utcnow_iso())
        self._focus_sessions[session.session_id] = session
        self._next_focus_id += 1
        total_min = sum(b["duration_min"] for b in schedule)
        summary = (f"Fokus-Session gestartet: {cycles} Zyklen, "
                   f"insgesamt {total_min} Minuten")
        _announce(self.voice, summary)
        return {"session_id": session.session_id, "cycles": cycles,
                "schedule": schedule, "total_minutes": total_min,
                "session": session, "spoken_summary": summary}

    # ------------------------------------------------------------------
    # breathing
    # ------------------------------------------------------------------
    def breathing_478(self, cycles: int = 4) -> Dict[str, Any]:
        """4-7-8 step timings: prefer the DB routine's step durations, fall
        back to the classic 4s/7s/8s pattern."""
        if not isinstance(cycles, int) or isinstance(cycles, bool) \
                or not 1 <= cycles <= 10:
            raise ValueError("cycles must be int 1..10")
        timings: Dict[str, Any] = {"inhale_sec": BREATHING_INHALE_SEC,
                                   "hold_sec": BREATHING_HOLD_SEC,
                                   "exhale_sec": BREATHING_EXHALE_SEC}
        conn = self._connect()
        try:
            row = conn.execute(
                "SELECT steps_json FROM health_routines WHERE slug='4-7-8-atmung'"
            ).fetchone()
        finally:
            conn.close()
        steps = self._parse_steps(row[0], "de") if row else []
        if len(steps) >= 3:
            timings["inhale_sec"] = steps[0]["timer_sec"] or BREATHING_INHALE_SEC
            timings["hold_sec"] = steps[1]["timer_sec"] or BREATHING_HOLD_SEC
            timings["exhale_sec"] = steps[2]["timer_sec"] or BREATHING_EXHALE_SEC
        seq = []
        for c in range(cycles):
            seq.append({"cycle": c + 1, "phase": "inhale",
                        "timer_sec": timings["inhale_sec"]})
            seq.append({"cycle": c + 1, "phase": "hold",
                        "timer_sec": timings["hold_sec"]})
            seq.append({"cycle": c + 1, "phase": "exhale",
                        "timer_sec": timings["exhale_sec"]})
        total = sum(s["timer_sec"] for s in seq)
        summary = f"4-7-8 Atmung: {cycles} Zyklen, insgesamt {total // 60}:{total % 60:02d}"
        _announce(self.voice, summary)
        return {"cycles": cycles, "timings": timings, "sequence": seq,
                "total_sec": total, "spoken_summary": summary}

    # ------------------------------------------------------------------
    def weekly_summary(self) -> Dict[str, Any]:
        """Last-7-day aggregates: workouts count + minutes, water total,
        weight delta (first vs last weight entry)."""
        cutoff = (_now() - timedelta(days=7)).strftime("%Y-%m-%dT%H:%M:%SZ")
        conn = self._connect()
        try:
            workouts = conn.execute(
                "SELECT COUNT(*), COALESCE(SUM(numeric_value),0) FROM health_logs "
                "WHERE log_type='workout' AND logged_at >= ?",
                (cutoff,)).fetchone()
            water = conn.execute(
                "SELECT COALESCE(SUM(numeric_value),0) FROM health_logs "
                "WHERE log_type='water' AND logged_at >= ?", (cutoff,)).fetchone()
            weights = conn.execute(
                "SELECT numeric_value FROM health_logs WHERE log_type='weight' "
                "AND numeric_value IS NOT NULL AND logged_at >= ? "
                "ORDER BY logged_at", (cutoff,)).fetchall()
        finally:
            conn.close()
        weight_delta = None
        if len(weights) >= 2:
            weight_delta = round(float(weights[-1][0]) - float(weights[0][0]), 2)
        out = {"workouts": workouts[0],
               "workout_minutes": round(float(workouts[1]), 1),
               "water_total": round(float(water[0]), 1),
               "weight_entries": len(weights),
               "weight_delta": weight_delta,
               "spoken_summary": (f"Woche: {workouts[0]} Workouts, "
                                  f"{round(float(water[0]), 1)} Liter Wasser")
               }
        _announce(self.voice, "Wochenübersicht erstellt")
        return out


# ---------------------------------------------------------------------------
# Phase 14 wiring: 50+ / joint-friendly routines (attach to the service)
# ---------------------------------------------------------------------------
from modules.health_coach_senior_ext import (  # noqa: E402
    SENIOR50_ROUTINES, SENIOR50_SAFETY_NOTE_DE,
    HealthCoachSeniorMixin as _import_senior_mixin)

for _name, _method in vars(_import_senior_mixin()).items():
    if not _name.startswith("__") and callable(_method):
        setattr(HealthCoachService, _name, _method)
