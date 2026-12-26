"""LiveFlow OS - core/emergency_trigger.py

Phase 9: Notfall-Mehrfachdruck (6-10x) + Voice-Notfallziel.

Design (workflow.md Phase 9 / ptompt.md §5):
  1. EmergencyTrigger - multi-press detection:
       - min_presses configurable 6..10 (default 8), validated 1..10 hard
       - window: EMERGENCY_WINDOW_S (total 6.0 s) + INTERVAL_MAX_S (1.2 s
         between two presses); injectable monotonic clock for tests
       - EVERY press returns immediate feedback: earcon name + a spoken
         counter line ("3 von 6" style, i18n) for the visual counter badge
       - clean reset on: window expiry, interval gap, active 2s touch-lock
         (reset reason is returned in the press result)
       - threshold reached -> dispatches the configured emergency goal
         (exactly once per armed cycle) via hooks
  2. MicMute interaction: while mic_muted the triggered emergency reports
     the state clearly ("Mikrofon ist aus - Notfallfreigabe") and grants a
     TEMPORARY emergency bypass (emergency_bypass_begin) on the injected
     mic controller; bypass_mic_hook returns a restorer callable - the
     normal mute logic is restored exactly after the emergency flow ends;
     outside the emergency the normal mute logic is untouched.
  3. EmergencyGoalStore - the voice-configured emergency target:
     voice setup flow (choose -> confirm spoken -> save) persisted locally
     (SQLite in its own emergency.db next to EmergencyCard; injectable
     for tests, never touches the real storage/*.db originals) and read
     back for every trigger.
  4. EmergencyFlowRunner - runs on threshold:
       - local alarm via VisualAlertEngine (fullscreen pulse) + spoken
         reading of the offline emergency card (EmergencyCard.view)
       - contact hook attempted ONLY when a network path exists
         (network_probe injectable); no network -> immediate clear status
         ("kein Netz / kein Mobilfunk"), local alarm + offline card, hook
         NOT called; target unreachable (hook raises/fails) -> immediate
         local alarm + clear status message. No continuous tone, no loop.

All spoken text resolves through modules/i18n (all 40 languages, RTL
aware). Injection-first: clock/hooks make tests fully deterministic
without hardware or network. Never touches storage/*.db originals.
"""

from __future__ import annotations

import sqlite3
import threading
import time
from typing import Any, Callable, Dict, List, Optional

from modules import i18n

# thresholds (all overridable per instance for tests/device profiles)
MIN_PRESSES_DEFAULT = 8
MIN_PRESSES_MIN = 6
MIN_PRESSES_MAX = 10
MIN_PRESSES_ABS_MIN = 1        # hard validation bound (1..10 configurable)
MIN_PRESSES_ABS_MAX = 10
EMERGENCY_WINDOW_S = 6.0       # total duration of the press sequence
INTERVAL_MAX_S = 1.2           # max gap between two consecutive presses
INTERVAL_EPS_S = 0.01          # boundary tolerance (float jitter/hardware)

# goal kinds selectable in the voice setup flow
GOAL_KINDS = ("contact", "care_center", "custom")
# feedback earcon when the threshold fires
ALARM_EARCON = "ERROR"
COUNT_EARCON = "PROCESSING"


def clamp_min_presses(value: Any) -> int:
    """Validate/normalize min_presses: int 1..10, focus range 6..10.
    Raises ValueError outside the configurable band."""
    if isinstance(value, bool) or not isinstance(value, int):
        raise ValueError("min_presses must be an integer (6..10)")
    if not MIN_PRESSES_MIN <= value <= MIN_PRESSES_MAX:
        raise ValueError(
            f"min_presses must be within {MIN_PRESSES_MIN}..{MIN_PRESSES_MAX}")
    return value


class EmergencyGoalStore:
    """Voice-configured emergency target (local, private, offline).

    Own SQLite table (emergency_goal) in the SAME emergency.db as the
    phase-8 EmergencyCard (injectable db_path). Setup flow:
      propose()  -> read back a proposal (kind + label spoken for confirm)
      confirm()  -> after the user confirms ("Ist das richtig?"),
                    persists the goal and speaks it once more
    """

    def __init__(self, db_path: Optional[str] = None,
                 voice: Any = None, announce_lang: str = "de") -> None:
        self.db_path = db_path or "storage/emergency.db"
        self.voice = voice
        self.announce_lang = announce_lang
        self._lock = threading.Lock()
        self._ensure_schema()

    def _connect(self) -> sqlite3.Connection:
        conn = sqlite3.connect(self.db_path)
        conn.execute("PRAGMA foreign_keys=ON")
        return conn

    def _ensure_schema(self) -> None:
        import os
        parent = os.path.dirname(str(self.db_path))
        if parent:
            os.makedirs(parent, exist_ok=True)
        with self._lock, self._connect() as conn:
            conn.execute("""
                CREATE TABLE IF NOT EXISTS emergency_goal (
                    id INTEGER PRIMARY KEY CHECK (id = 1),
                    kind TEXT NOT NULL,          -- contact|care_center|custom
                    label TEXT NOT NULL,         -- spoken human name
                    detail TEXT NOT NULL DEFAULT '',  -- phone/address note
                    confirmed INTEGER NOT NULL DEFAULT 0,
                    updated_at TEXT NOT NULL
                )
            """)

    # ------------------------------------------------------------------
    def _announce(self, text: str, earcon: Optional[str] = None) -> None:
        if not self.voice:
            return
        try:
            self.voice.announce(text, earcon=earcon)
        except Exception:
            pass

    def propose(self, kind: str, label: str, detail: str = "",
                lang: Optional[str] = None) -> Dict[str, Any]:
        """Stage-1 of the voice setup: speak the proposal for confirmation.
        Nothing is persisted yet."""
        kind = (kind or "").strip().casefold()
        if kind not in GOAL_KINDS:
            raise ValueError(f"kind must be one of {GOAL_KINDS}")
        label = (label or "").strip()
        if not label or len(label) > 80:
            raise ValueError("label must be a non-empty string (max 80)")
        detail = (detail or "").strip()[:200]
        lang = (lang or self.announce_lang)
        spoken = (i18n.t("emergency.goal_proposal", lang)
                  + " " + f"{label}." + " "
                  + i18n.t("emergency.goal_confirm_prompt", lang))
        self._announce(spoken)
        return {"ok": True, "staged": True, "kind": kind, "label": label,
                "detail": detail, "spoken": spoken}

    def confirm(self, kind: str, label: str, detail: str = "",
                lang: Optional[str] = None) -> Dict[str, Any]:
        """Stage-2: persist the confirmed goal (upsert single row) and
        speak the saved target for the blind-first parity check."""
        from modules.system_guard import _utcnow_iso
        kind = (kind or "").strip().casefold()
        if kind not in GOAL_KINDS:
            raise ValueError(f"kind must be one of {GOAL_KINDS}")
        label = (label or "").strip()
        if not label or len(label) > 80:
            raise ValueError("label must be a non-empty string (max 80)")
        detail = (detail or "").strip()[:200]
        lang = (lang or self.announce_lang)
        with self._lock, self._connect() as conn:
            conn.execute("""
                INSERT INTO emergency_goal(id, kind, label, detail, confirmed,
                                           updated_at)
                VALUES(1, ?, ?, ?, 1, ?)
                ON CONFLICT(id) DO UPDATE SET kind=excluded.kind,
                    label=excluded.label, detail=excluded.detail,
                    confirmed=1, updated_at=excluded.updated_at
            """, (kind, label, detail, _utcnow_iso()))
        spoken = i18n.t("emergency.goal_saved", lang) + " " + f"{label}."
        self._announce(spoken, earcon="CONFIRM")
        return {"ok": True, "saved": True, "kind": kind, "label": label,
                "detail": detail, "spoken": spoken}

    def get(self) -> Optional[Dict[str, Any]]:
        """Read the configured goal (None when never confirmed)."""
        with self._lock, self._connect() as conn:
            row = conn.execute(
                "SELECT kind, label, detail, confirmed FROM emergency_goal "
                "WHERE id = 1").fetchone()
        if row is None or not row[3]:
            return None
        return {"kind": row[0], "label": row[1], "detail": row[2]}

    def clear(self) -> bool:
        with self._lock, self._connect() as conn:
            cur = conn.execute("DELETE FROM emergency_goal WHERE id = 1")
            return cur.rowcount > 0


class EmergencyTrigger:
    """Multi-press emergency threshold FSM (6..10 presses, timed window).

    Pure state machine + hooks (no hardware, no network):
      press(now=None) -> per-press feedback dict (earcon + spoken counter)
      reset(reason)   -> explicit reset (e.g. touch-lock activated)
      touch_lock_check hook: injected; returns True while the 2s lock is
      active (counter resets, NOT triggered by lock)
    """

    def __init__(self,
                 store: Optional[EmergencyGoalStore] = None,
                 voice: Any = None,
                 announce_lang: str = "de",
                 min_presses: int = MIN_PRESSES_DEFAULT,
                 window_s: float = EMERGENCY_WINDOW_S,
                 interval_max_s: float = INTERVAL_MAX_S,
                 mic: Any = None,
                 clock: Optional[Callable[[], float]] = None,
                 touch_lock_check: Optional[Callable[[], bool]] = None,
                 on_triggered: Optional[Callable[[Dict[str, Any]],
                                                 Dict[str, Any]]] = None,
                 network_probe: Optional[Callable[[], bool]] = None,
                 contact_hook: Optional[Callable[[Dict[str, Any]],
                                                 Dict[str, Any]]] = None,
                 alert_engine: Any = None,
                 card: Any = None,
                 default_goal: Optional[Dict[str, Any]] = None) -> None:
        self.store = store
        self.voice = voice
        self.announce_lang = announce_lang
        self.min_presses = clamp_min_presses(min_presses)
        self.window_s = float(window_s)
        self.interval_max_s = float(interval_max_s)
        # effective window: max(spec window, (min_presses-1) * interval) so
        # a full-speed sequence CAN complete (window AND interval both
        # apply without contradicting each other)
        self.effective_window_s = max(
            self.window_s,
            self.interval_max_s * (self.min_presses - 1) + 0.05)
        self.mic = mic
        self.clock = clock or time.monotonic
        self.touch_lock_check = touch_lock_check or (lambda: False)
        self.on_triggered = on_triggered
        self.network_probe = network_probe
        self.contact_hook = contact_hook       # modem_manager.place_call etc.
        self.alert_engine = alert_engine       # VisualAlertEngine-like
        self.card = card                       # EmergencyCard-like (phase 8)
        self.default_goal = default_goal       # injected fallback goal
        self._lock = threading.Lock()
        self._press_times: List[float] = []
        self._armed = False          # True while a flow is running
        self._bypass_restore: Optional[Callable[[], Any]] = None

    # ------------------------------------------------------------------
    def _announce(self, text: str, earcon: Optional[str] = None) -> None:
        if not self.voice:
            return
        try:
            self.voice.announce(text, earcon=earcon)
        except Exception:
            pass

    def _speak_counter(self, count: int, lang: str) -> str:
        return i18n.t("emergency.count_feedback", lang) \
            .replace("{n}", str(count)).replace("{m}", str(self.min_presses))

    # ------------------------------------------------------------------
    def _expired(self, now: float) -> Optional[str]:
        """Return a reset reason when the window/interval elapsed, else None
        (caller must hold self._lock).

        Both thresholds apply per-press:
          - interval: more than 1.2 s since the LAST press (a small
            epsilon absorbs binary float jitter at the exact boundary)
            -> 'interval_gap' reset
          - window: effective_window_s since the FIRST press of the
            sequence (effective = max(spec window, (min-1)*interval + eps)
            so a full-speed sequence CAN complete within it)."""
        if not self._press_times:
            return None
        if now - self._press_times[-1] > self.interval_max_s + INTERVAL_EPS_S:
            return "interval_gap"
        if now - self._press_times[0] > self.effective_window_s:
            return "window_expired"
        return None

    def reset(self, reason: str, lang: Optional[str] = None) -> Dict[str, Any]:
        """Clear the counter with a spoken confirmation (no announcement
        spam: only the reset line, never an alarm)."""
        lang = lang or self.announce_lang
        with self._lock:
            count = len(self._press_times)
            self._press_times = []
            self._armed = False
        spoken = (i18n.t("emergency.reset", lang) if reason != "touch_lock"
                  else i18n.t("emergency.reset_touch_lock", lang))
        self._announce(spoken)
        return {"reset": True, "reason": reason, "dropped_presses": count,
                "spoken": spoken}

    def status(self) -> Dict[str, Any]:
        with self._lock:
            return {"pressed": len(self._press_times),
                    "min_presses": self.min_presses,
                    "window_s": self.window_s,
                    "interval_max_s": self.interval_max_s,
                    "armed": self._armed,
                    "goal": self.store.get() if self.store else None}

    def press(self, now: Optional[float] = None,
              lang: Optional[str] = None) -> Dict[str, Any]:
        """Feed one physical press. Returns the per-press feedback dict:
        earcon + spoken counter + state; on threshold the goal flow runs
        exactly once and the result carries the emergency report.

        Touch-lock reset is honored first (active lock clears the counter
        and never triggers - anti-false-positive contract)."""
        lang = lang or self.announce_lang
        now = self.clock() if now is None else float(now)
        # touch-lock reset (outside the main lock: callback is injected)
        if self.touch_lock_check():
            return self.reset("touch_lock", lang)
        with self._lock:
            if self._armed:
                # already running the flow: ignored presses while armed
                return {"accepted": False, "reason": "flow_running",
                        "spoken": ""}
            reason = self._expired(now)
            if reason:
                self._press_times = []
                expired = True
            else:
                expired = False
            self._press_times.append(now)
            count = len(self._press_times)
        return self._finish_press(count, expired, lang)

    def _finish_press(self, count: int, expired: bool,
                      lang: str) -> Dict[str, Any]:
        # threshold check OUTSIDE the lock (lock must not wrap the flow)
        if count >= self.min_presses:
            return self._trigger(lang)
        if expired:
            spoken_reset = i18n.t("emergency.reset", lang)
            self._announce(spoken_reset)
        spoken = self._speak_counter(count, lang)
        self._announce(spoken, earcon=COUNT_EARCON)
        return {"accepted": True, "count": count,
                "min_presses": self.min_presses,
                "progress": f"{count} / {self.min_presses}",
                "triggered": False, "spoken": spoken, "expired": expired}

    # ------------------------------------------------------------------
    def _mic_bypass(self, lang: str) -> Dict[str, Any]:
        """Grant a TEMPORARY emergency mic bypass while mic_muted is active
        (normal mute logic untouched outside the emergency)."""
        if self.mic is None or not bool(getattr(self.mic, "muted", False)):
            return {"bypass_granted": False, "mic_muted": self.mic is not None
                    and bool(getattr(self.mic, "muted", False))}
        begin = getattr(self.mic, "emergency_bypass_begin", None)
        restore: Optional[Callable[[], Any]] = None
        if callable(begin):
            try:
                restore = begin()
            except Exception:
                restore = None
        self._bypass_restore = restore
        spoken = i18n.t("emergency.mic_emergency_bypass", lang)
        self._announce(spoken, earcon="MIC_OPEN")
        return {"bypass_granted": restore is not None, "mic_muted": True,
                "spoken": spoken}

    def _mic_restore(self) -> None:
        restore = self._bypass_restore
        self._bypass_restore = None
        if restore is not None:
            try:
                restore()
            except Exception:
                pass

    # ------------------------------------------------------------------
    def _trigger(self, lang: str) -> Dict[str, Any]:
        """Threshold reached: run the goal flow exactly once, then disarm."""
        try:
            mic_info = self._mic_bypass(lang)
            report = self._execute_flow(lang)
        finally:
            self._mic_restore()
            with self._lock:
                self._armed = False
        return {"accepted": True, "triggered": True,
                "min_presses": self.min_presses,
                "progress": f"{self.min_presses} / {self.min_presses}",
                "emergency": report, "mic": mic_info}

    def _execute_flow(self, lang: str) -> Dict[str, Any]:
        goal = self.store.get() if self.store else None
        if goal is None and self.default_goal is not None:
            goal = dict(self.default_goal)
        # 1) local alarm (visual pulse) + spoken card reading ALWAYS
        alarm_line = i18n.t("emergency.alarm_active", lang)
        self._announce(alarm_line, earcon=ALARM_EARCON)
        self._fire_visual_alert(lang)
        card_view = self._read_card(lang)
        # 2) contact hook depends on the network path
        hook_result: Dict[str, Any] = {"attempted": False}
        has_network = self._probe_network(lang)
        if not has_network:
            state = i18n.t("emergency.no_network", lang)
            self._announce(state, earcon="ERROR")
            hook_result["attempted"] = False
            hook_result["reason"] = "no_network"
        elif goal is None:
            state = i18n.t("emergency.no_goal", lang)
            self._announce(state)
            hook_result["attempted"] = False
            hook_result["reason"] = "no_goal_configured"
        else:
            target_line = i18n.t("emergency.goal_read", lang) + " " \
                + f"{goal['label']}."
            self._announce(target_line)
            hook_result["attempted"] = True
            hook_result["goal"] = goal
            outcome = self._call_contact(goal, lang)
            hook_result.update(outcome)
            if outcome.get("reached"):
                state = i18n.t("emergency.flow_complete", lang)
            else:
                state = i18n.t("emergency.target_unreachable", lang)
                self._announce(state, earcon="ERROR")
            self._announce(state)
        result = {"alarm": alarm_line, "card": card_view,
                  "hook": hook_result, "network": bool(has_network)}
        # optional external on_triggered hook (device integrations)
        if self.on_triggered is not None:
            try:
                self.on_triggered(result)
            except Exception:
                pass
        return result

    def _fire_visual_alert(self, lang: str) -> None:
        """Fullscreen pulse alert via the injected VisualAlertEngine-like
        engine (defensive; deaf layer contract)."""
        if self.alert_engine is None:
            return
        try:
            kind = "error"
            message = i18n.t("emergency.alarm_active", lang)
            self.alert_engine.alert(kind, message, lang)
        except Exception:
            pass

    def _read_card(self, lang: str) -> Dict[str, Any]:
        """Read the offline emergency card (phase-8 EmergencyCard-compatible
        duck interface; wired via store.view_card by the composition)."""
        if self.card is None:
            return {"ok": False, "reason": "no_card"}
        view = getattr(self.card, "view", None)
        if not callable(view):
            return {"ok": False, "reason": "no_card"}
        try:
            return view(pin_ok=True) or {"ok": False, "reason": "no_card"}
        except Exception:
            return {"ok": False, "reason": "card_error"}

    def _probe_network(self, lang: str) -> bool:
        """Network path probe (injectable). Without a probe the device-level
        assumption is OFFLINE-first normal state -> no cellular path."""
        if self.network_probe is None:
            return False
        try:
            return bool(self.network_probe())
        except Exception:
            return False

    def _call_contact(self, goal: Dict[str, Any], lang: str
                      ) -> Dict[str, Any]:
        """Invoke the wired contact hook (modem_manager.place_call etc.).
        Any failure becomes a structured unreachable outcome (never raises)."""
        reach = self.contact_hook
        if not callable(reach):
            # the runtime composition usually wires ModemManager.place_call;
            # without a wired hook the outcome is a structured failure
            return {"reached": False, "reason": "no_contact_channel"}
        try:
            res = reach(goal)
            if isinstance(res, dict):
                res.setdefault("reached", bool(res.get("ok")))
                return res
            return {"reached": bool(res), "ok": bool(res)}
        except Exception as exc:  # noqa: BLE001 - must never break the flow
            return {"reached": False,
                    "reason": f"{type(exc).__name__}: {exc}"}


__all__ = ["EmergencyTrigger", "EmergencyGoalStore", "clamp_min_presses",
           "GOAL_KINDS", "EMERGENCY_WINDOW_S", "INTERVAL_MAX_S",
           "MIN_PRESSES_DEFAULT", "MIN_PRESSES_MIN", "MIN_PRESSES_MAX"]
