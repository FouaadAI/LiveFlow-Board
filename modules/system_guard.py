"""LiveFlow OS - modules/system_guard.py

System guard (Phase 3b, item 9): touch lock, PIN privacy, sleep timer,
shutdown delegation, telemetry, kid-safety visibility.

Injected components (all optional, defensively invoked):
  monitor - brain/agent_self_monitor.AgentSelfMonitor (read_system())
  power   - brain/power_manager.PowerManager
  offline - brain/offline_state.OfflineState
  kids    - modules/kids_mode.KidsMode (kids focus state)
  voice   - AccessibilityVoiceEngine-style hook (announce())

Features:
  - 2s-Touch-Lock state machine ('down'/'up' events with timestamps,
    thread-safe, on_lock_activated callback dict) - the blind-mode gesture.
  - PIN: salted sha256 in user_profile.pin_hash, constant-time compare;
    privacy_lock()/privacy_unlock(pin) toggles user_profile.privacy_locked.
  - Sleep timer: start_sleep_timer(minutes, actions) schedule with countdown
    steps + cancel (pure in-memory, injectable clock for tests).
  - shutdown(): delegates to setup/shutdown_protocol.execute_shutdown_sequence
    and annotates its report with power-manager battery warnings.
  - telemetry_sample(): system_telemetry row from monitor.read_system().
  - is_module_visible(module): private modules hidden while privacy_locked
    OR kids focus active (delegates to injected kids state).

Parameterized SQL everywhere. Shutdown defaults to dry_run=True.
"""

from __future__ import annotations

import hashlib
import secrets
import sqlite3
import threading
import time as _time
from datetime import datetime, timedelta, timezone
from typing import Any, Callable, Dict, List, Optional, Tuple, Union
from pathlib import Path

from setup.shutdown_protocol import execute_shutdown_sequence

TOUCH_LOCK_SECONDS = 2.0
SLEEP_TIMER_STEP_MIN = 1
MAX_SLEEP_MINUTES = 720

PRIVATE_MODULES = ("diary", "notes", "settings", "quran_bookmarks",
                   "lists", "calendar")

DEFAULT_DB_PATHS_TEMPLATE = [
    "storage/liveflow.db", "storage/recipes.db", "storage/sacred_islam.db",
    "storage/kids_learn.db",
]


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


class TouchLockState:
    """Finite state machine for the 2s-Touch-Lock gesture (blind mode)."""

    IDLE = "idle"
    ARMED = "armed"       # touch down, counting
    LOCKED = "locked"     # >= 2 s held -> lock activated

    def __init__(self, hold_seconds: float = TOUCH_LOCK_SECONDS) -> None:
        # injectable clock for deterministic tests; monotonic preferred
        self._clock: Callable[[], float] = _time.monotonic
        self.hold_seconds = float(hold_seconds)
        self._lock = threading.Lock()
        self._state = self.IDLE
        self._down_since: Optional[float] = None
        self._activated_at: Optional[float] = None

    def _now(self) -> float:
        return self._clock()

    # ------------------------------------------------------------------
    def touch_lock(self, event: str) -> Optional[Dict[str, Any]]:
        """Feed one touch event ('down'/'up'); returns an activation dict
        exactly when the hold crossed 2.0 s (edge-triggered), else None."""
        if event == "down":
            with self._lock:
                self._state = self.ARMED
                self._down_since = self._now()
                self._activated_at = None
            return None
        if event == "up":
            with self._lock:
                since = self._down_since
                self._down_since = None
                if since is None or self._state == self.LOCKED:
                    self._state = self.IDLE
                    return None
                held = self._now() - since
                if held >= self.hold_seconds:
                    self._state = self.LOCKED
                    self._activated_at = self._now()
                    return {"event": "lock_activated",
                            "held_seconds": round(held, 3),
                            "gesture": "2s_touch_lock",
                            "state": self.LOCKED}
                self._state = self.IDLE
                return None
        raise ValueError("event must be 'down' or 'up'")

    # ------------------------------------------------------------------
    def reset(self) -> None:
        with self._lock:
            self._state = self.IDLE
            self._down_since = None
            self._activated_at = None

    def state(self) -> str:
        with self._lock:
            return self._state

    def is_locked(self) -> bool:
        with self._lock:
            return self._state == self.LOCKED

    def unlock(self) -> None:
        """Clear the LOCKED latch (e.g. after blind-mode session started)."""
        with self._lock:
            if self._state == self.LOCKED:
                self._state = self.IDLE
                self._activated_at = None


class SleepTimer:
    """In-memory sleep timer with countdown steps (injectable clock)."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._clock: Callable[[], float] = _time.monotonic
        self.end_at: Optional[float] = None
        self.total_minutes = 0
        self.actions: List[Callable[[], Any]] = []
        self.cancelled = False

    def start(self, minutes: int, actions: Optional[List[Callable[[], Any]]] = None
              ) -> Dict[str, Any]:
        if not isinstance(minutes, int) or isinstance(minutes, bool) \
                or not 1 <= minutes <= MAX_SLEEP_MINUTES:
            raise ValueError(f"minutes must be int 1..{MAX_SLEEP_MINUTES}")
        for action in (actions or []):
            if not callable(action):
                raise ValueError("actions must all be callables")
        with self._lock:
            self.end_at = self._clock() + minutes * 60.0
            self.total_minutes = minutes
            self.actions = list(actions or [])
            self.cancelled = False
            now = self._clock()
            steps = self._countdown_steps_locked(now)
        return {"minutes": minutes, "end_at": self.end_at, "steps": steps,
                "spoken_summary": f"Einschlaf-Timer: {minutes} Minuten"}

    def _countdown_steps_locked(self, now: float) -> List[Dict[str, Any]]:
        # caller must hold the lock
        remaining = max(0.0, (self.end_at or now) - now)
        steps: List[Dict[str, Any]] = []
        # countdown marks: every quarter of the window plus the final moment
        for quarter in range(1, 5):
            t = remaining * quarter / 4.0
            steps.append({"at_sec": round(t, 1),
                          "label": f"{round((remaining - t) / 60.0)} min left"})
        steps.append({"at_sec": round(remaining, 1), "label": "Timer fertig"})
        steps.sort(key=lambda s: s["at_sec"])
        return steps

    def cancel(self) -> bool:
        with self._lock:
            was_running = self.end_at is not None and not self.cancelled
            self.end_at = None
            self.actions = []
            self.cancelled = was_running
            return was_running

    def remaining_seconds(self) -> float:
        with self._lock:
            if self.end_at is None:
                return 0.0
            return max(0.0, self.end_at - self._clock())

    def expired(self) -> bool:
        with self._lock:
            return self.end_at is not None and self._clock() >= self.end_at


class SystemGuard:
    """System-level safety: lock, PIN, timers, shutdown, telemetry."""

    def __init__(self, liveflow_db: Union[str, Path],
                 monitor: Any = None, power: Any = None, offline: Any = None,
                 kids: Any = None, voice: Any = None,
                 mic_mute: Any = None) -> None:
        self.db_path = Path(liveflow_db)
        if not self.db_path.exists():
            raise FileNotFoundError(f"liveflow db not found: {self.db_path}")
        self.monitor = monitor
        self.power = power
        self.offline = offline
        self.kids = kids
        self.voice = voice
        self.mic_mute = mic_mute          # core/shortcuts.MicMuteController (Phase 8)
        self.touch_lock_state = TouchLockState()
        self.sleep_timer = SleepTimer()
        self._installed_sleep_actions: List[Callable[[], Any]] = []

    # ------------------------------------------------------------------
    def _connect(self) -> sqlite3.Connection:
        conn = sqlite3.connect(str(self.db_path))
        conn.execute("PRAGMA foreign_keys=ON")
        return conn

    # ------------------------------------------------------------------
    # touch lock (blind-mode gesture)
    # ------------------------------------------------------------------
    def touch_lock(self, event: str) -> Optional[Dict[str, Any]]:
        """Proxy to the 2s-Touch-Lock state machine.

        When the gesture activates, the injected voice announces the
        blind-mode hint (defensively).
        """
        activation = self.touch_lock_state.touch_lock(event)
        if activation:
            _announce(self.voice, "Blindmodus aktiviert")
        return activation

    @property
    def touch_lock_active(self) -> bool:
        return self.touch_lock_state.is_locked()

    def release_touch_lock(self) -> None:
        self.touch_lock_state.unlock()

    # ------------------------------------------------------------------
    # PIN / privacy
    # ------------------------------------------------------------------
    @staticmethod
    def _hash_pin(pin: str, salt: Optional[str] = None) -> Tuple[str, str]:
        if not isinstance(pin, str) or not pin.strip():
            raise ValueError("pin must be a non-empty string")
        if len(pin) != 4 or not pin.isdigit():
            raise ValueError("pin must be 4 digits")
        salt = salt or secrets.token_hex(8)
        digest = hashlib.sha256((salt + pin).encode("utf-8")).hexdigest()
        return salt, digest

    def set_pin(self, pin: str) -> Dict[str, Any]:
        """Store salted sha256 into user_profile.pin_hash (user id=1)."""
        salt, digest = self._hash_pin(pin)
        conn = self._connect()
        try:
            user = conn.execute("SELECT id FROM user_profile WHERE id=1").fetchone()
            if user is None:
                raise RuntimeError("user_profile id=1 missing - run tools/"
                                   "init_liveflow_db.py")
            conn.execute(
                "UPDATE user_profile SET pin_hash=?, updated_at=? WHERE id=1",
                (f"{salt}${digest}", _utcnow_iso()))
            conn.commit()
            return {"ok": True,
                    "spoken_summary": "PIN gespeichert"}
        finally:
            conn.close()

    def verify_pin(self, pin: str) -> bool:
        """Constant-time PIN verification."""
        conn = self._connect()
        try:
            row = conn.execute(
                "SELECT pin_hash FROM user_profile WHERE id=1").fetchone()
        finally:
            conn.close()
        if row is None or not row[0]:
            return False
        try:
            salt, stored = row[0].split("$", 1)
        except ValueError:
            return False
        try:
            _, candidate = self._hash_pin(pin, salt)
        except ValueError:
            return False
        return secrets.compare_digest(candidate, stored)

    def privacy_lock(self) -> Dict[str, Any]:
        """Set user_profile.privacy_locked=1 - private modules hide."""
        conn = self._connect()
        try:
            conn.execute(
                "UPDATE user_profile SET privacy_locked=1, updated_at=? WHERE id=1",
                (_utcnow_iso(),))
            conn.commit()
        finally:
            conn.close()
        summary = "Privatsphäre-Sperre aktiv"
        _announce(self.voice, summary)
        return {"privacy_locked": True, "spoken_summary": summary}

    def privacy_unlock(self, pin: str) -> Dict[str, Any]:
        """Clear privacy_locked after PIN check (False on wrong PIN)."""
        if not self.verify_pin(pin):
            return {"privacy_locked": True, "ok": False,
                    "spoken_summary": "Falsche PIN"}
        conn = self._connect()
        try:
            conn.execute(
                "UPDATE user_profile SET privacy_locked=0, updated_at=? WHERE id=1",
                (_utcnow_iso(),))
            conn.commit()
        finally:
            conn.close()
        return {"privacy_locked": False, "ok": True,
                "spoken_summary": "Privatsphäre-Sperre aufgehoben"}

    @staticmethod
    def privacy_is_locked_state(pin_hash_value: Optional[str],
                                privacy_locked_value: int) -> bool:
        """Pure helper for tests: derives locked state from row values."""
        return bool(privacy_locked_value) and bool(pin_hash_value)

    # ------------------------------------------------------------------
    # sleep timer
    # ------------------------------------------------------------------
    def start_sleep_timer(self, minutes: int,
                          actions: Optional[List[Callable[[], Any]]] = None
                          ) -> Dict[str, Any]:
        """Start the sleep timer; actions run when it expires (caller drives
        expiration via sleep_timer.remaining_seconds()/expired())."""
        schedule = self.sleep_timer.start(minutes, actions)
        self._installed_sleep_actions = list(actions or [])
        _announce(self.voice, schedule["spoken_summary"])
        return schedule

    def cancel_sleep_timer(self) -> bool:
        was_running = self.sleep_timer.cancel()
        self._installed_sleep_actions = []
        if was_running:
            _announce(self.voice, "Einschlaf-Timer abgebrochen")
        return was_running

    def fire_sleep_timer_if_expired(self) -> List[Any]:
        """Run installed actions when the timer expired (idempotent)."""
        results: List[Any] = []
        if not self.sleep_timer.expired():
            return results
        for action in self._installed_sleep_actions:
            try:
                results.append(action())
            except Exception:
                results.append(None)
        self._installed_sleep_actions = []
        self.sleep_timer.cancel()
        return results

    # ------------------------------------------------------------------
    # Phase 8: mic mute passthrough + shutdown confirmation overlay hook
    # ------------------------------------------------------------------
    def mic_mute_status(self) -> Dict[str, Any]:
        """Current mic mute state (badge + spoken flag) for UI/diagnostics.
        Delegates to the injected MicMuteController when present."""
        if self.mic_mute is None:
            return {"mic_muted": False, "available": False}
        return {"mic_muted": bool(getattr(self.mic_mute, "muted", False)),
                "available": True,
                "badge": self.mic_mute.badge()}

    def shutdown_confirmation(self, lang: str = "de") -> Dict[str, Any]:
        """Long-press power flow: build the ordered shutdown confirmation
        (spoken prompt in Blind-First mode + plan preview, NOT executing)."""
        from modules import i18n
        spoken = i18n.t("power.long_press", lang)
        _announce(self.voice, spoken)
        return {"confirm_required": True, "spoken": spoken,
                "steps": ["stop systemd services", "wal_checkpoint(TRUNCATE)",
                          "sync/umount", "poweroff"]}

    # ------------------------------------------------------------------
    # shutdown (delegating)
    # ------------------------------------------------------------------
    def shutdown(self, db_paths: List[str], reboot: bool = False,
                 dry_run: bool = True) -> Dict[str, Any]:
        """Delegate the WAL-safe shutdown sequence and annotate the report:
        - 'battery_warning' when power state is BATTERY_CRITICAL/AUTO_SHUTDOWN
        - 'paths_absent' listing missing db paths
        Reboot/shutdown commands are always issued by the caller, never here.
        """
        if not isinstance(db_paths, (list, tuple)) or not db_paths:
            raise ValueError("db_paths must be a non-empty list")
        report = execute_shutdown_sequence(list(db_paths), reboot=reboot,
                                           dry_run=dry_run)
        battery_warning = False
        power_state = None
        if self.power is not None:
            try:
                power_state = self.power.state
                if power_state in ("battery_critical", "auto_shutdown"):
                    battery_warning = True
                    _announce(self.voice, "Achtung: Akku kritisch vor dem "
                                          "Herunterfahren")
            except Exception:
                power_state = None
        report["battery_warning"] = battery_warning
        report["power_state"] = power_state
        report["reboot_requested"] = bool(reboot)
        report["missing_paths"] = [d["path"] for d in
                                   report.get("checkpoints", {}).get("dbs", [])
                                   if d.get("integrity") == "missing"]
        return report

    # ------------------------------------------------------------------
    # telemetry
    # ------------------------------------------------------------------
    def telemetry_sample(self) -> Dict[str, Any]:
        """Write one system_telemetry row from monitor.read_system() (or
        zeroed dev-host fallbacks); battery falls back to power manager."""
        temp = used = free = disk = 0.0
        battery_pct: Optional[int] = None
        is_charging: Optional[int] = None
        if self.monitor is not None:
            try:
                read = self.monitor.read_system()
                temp = float(getattr(read, "cpu_temp_c", 0.0) or 0.0)
                used = int(getattr(read, "ram_used_mb", 0) or 0)
                free = int(getattr(read, "ram_free_mb", 0) or 0)
                disk = int(getattr(read, "disk_free_mb", 0) or 0)
                battery_pct = getattr(read, "battery_pct", None)
                charging = getattr(read, "is_charging", None)
                is_charging = None if charging is None else int(bool(charging))
            except Exception:
                pass
        if battery_pct is None and self.power is not None:
            try:
                battery_pct = self.power.battery_pct
                charging = self.power.is_charging
                is_charging = None if charging is None else int(bool(charging))
            except Exception:
                pass
        # NEVER persist non-int battery into the NOT NULL-safe INTEGER col
        if battery_pct is not None:
            battery_pct = int(max(0, min(100, int(battery_pct))))
        conn = self._connect()
        try:
            conn.execute(
                "INSERT INTO system_telemetry(cpu_temp_c, ram_used_mb, ram_free_mb, "
                "disk_free_mb, battery_pct, is_charging, recorded_at) "
                "VALUES(?,?,?,?,?,?,?)",
                (round(temp, 1), used, free, disk, battery_pct, is_charging,
                 _utcnow_iso()))
            conn.commit()
        finally:
            conn.close()
        return {"cpu_temp_c": round(temp, 1), "ram_used_mb": used,
                "ram_free_mb": free, "disk_free_mb": disk,
                "battery_pct": battery_pct, "is_charging": is_charging,
                "recorded_at": _utcnow_iso(),
                "spoken_summary": "Telemetrie gespeichert"}

    # ------------------------------------------------------------------
    # kid safety / module visibility
    # ------------------------------------------------------------------
    def is_module_visible(self, module: str) -> bool:
        """False when: privacy_locked AND module is private, OR kids focus
        is active (delegates to the injected kids state when provided)."""
        if not isinstance(module, str) or not module.strip():
            raise ValueError("module must be a non-empty string")
        # kids mode gate has priority (parental verification governs exits)
        if self.kids is not None:
            try:
                state = getattr(self.kids, "state", None)
                if state is not None and getattr(state, "active", False):
                    locked = list(getattr(state, "locked_modules", [])
                                  or PRIVATE_MODULES)
                    if module in locked:
                        return False
            except Exception:
                pass
        conn = self._connect()
        try:
            row = conn.execute(
                "SELECT privacy_locked FROM user_profile WHERE id=1").fetchone()
        finally:
            conn.close()
        if row and row[0] and module in PRIVATE_MODULES:
            return False
        return True
