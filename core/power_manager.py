"""LiveFlow OS - core/power_manager.py

Battery/power operating-mode logic (Phase 2b, item 6).

Inputs: update(battery_pct, is_charging). Derived policy per state:

  NETWORK_CHARGING  - on mains: no savings
  BATTERY_OK        - >= 20%: normal battery profile (dim display after 10 s)
  BATTERY_LOW       - 10% < pct < 20%: banner + LLM on request only + pause downloads
  BATTERY_CRITICAL  - 5% < pct <= 10%: reminder every 10 min + brightness cap 40%
  AUTO_SHUTDOWN     - pct <= 5% AND user opted in (constructor opt-in) only

Auto-shutdown is never recommended unless the user explicitly opted in
via opt_in_auto_shutdown_at_5=True (First-Boot wizard default: off).
"""

from __future__ import annotations
import threading
from typing import Any, Dict, Optional

STATE_NETWORK_CHARGING = "network_charging"
STATE_BATTERY_OK = "battery_ok"
STATE_BATTERY_LOW = "battery_low"
STATE_BATTERY_CRITICAL = "battery_critical"
STATE_AUTO_SHUTDOWN = "auto_shutdown"

STATES = (STATE_NETWORK_CHARGING, STATE_BATTERY_OK, STATE_BATTERY_LOW,
          STATE_BATTERY_CRITICAL, STATE_AUTO_SHUTDOWN)

THRESHOLD_LOW = 20
THRESHOLD_CRITICAL = 10
THRESHOLD_SHUTDOWN = 5

# Policy fields (per state):
#   display_dim_after_s  - seconds of inactivity before dim (None = UI default)
#   llm_on_request_only  - local LLM never prefetches/warms up
#   downloads_paused     - voice/model/recitation downloads paused
#   brightness_cap       - 0-100 cap for the Phase-4 UI (None = uncapped)
#   reminder_every_min   - "please plug in" reminder cadence (None = off)
#   shutdown_recommended - display-only recommendation flag (never actioned)
POLICIES: Dict[str, Dict[str, Any]] = {
    STATE_NETWORK_CHARGING: {
        "display_dim_after_s": None,
        "llm_on_request_only": False,
        "downloads_paused": False,
        "brightness_cap": None,
        "reminder_every_min": None,
        "shutdown_recommended": False,
    },
    STATE_BATTERY_OK: {
        "display_dim_after_s": 10,
        "llm_on_request_only": False,
        "downloads_paused": False,
        "brightness_cap": None,
        "reminder_every_min": None,
        "shutdown_recommended": False,
    },
    STATE_BATTERY_LOW: {
        "display_dim_after_s": 10,
        "llm_on_request_only": True,
        "downloads_paused": True,
        "brightness_cap": None,
        "reminder_every_min": None,
        "shutdown_recommended": False,
    },
    STATE_BATTERY_CRITICAL: {
        "display_dim_after_s": 10,
        "llm_on_request_only": True,
        "downloads_paused": True,
        "brightness_cap": 40,
        "reminder_every_min": 10,
        "shutdown_recommended": False,
    },
    STATE_AUTO_SHUTDOWN: {
        "display_dim_after_s": 10,
        "llm_on_request_only": True,
        "downloads_paused": True,
        "brightness_cap": 40,
        "reminder_every_min": 10,
        "shutdown_recommended": True,
      },
}


class PowerManager:
    """Battery/net operating-mode state machine with opt-in auto-shutdown."""

    def __init__(self,
                 opt_in_auto_shutdown_at_5: bool = False,
                 hysteresis_pct: int = 2) -> None:
        if not isinstance(opt_in_auto_shutdown_at_5, bool):
            raise ValueError("opt_in_auto_shutdown_at_5 must be bool")
        if not isinstance(hysteresis_pct, int) or hysteresis_pct < 0:
            raise ValueError("hysteresis_pct must be a non-negative int")
        self._opt_in = opt_in_auto_shutdown_at_5
        self._hysteresis_percent = hysteresis_pct
        self._lock = threading.Lock()
        self._battery_pct: Optional[int] = None
        self._is_charging: Optional[bool] = None
        self._state = STATE_NETWORK_CHARGING  # sensible pre-update default
        self._history: list = []

    # ------------------------------------------------------------------
    def update(self, battery_pct: Optional[int],
               is_charging: bool) -> Dict[str, Any]:
        """Feed one telemetry sample; returns the effective policy dict."""
        if battery_pct is not None:
            if not isinstance(battery_pct, int) or isinstance(battery_pct, bool):
                raise ValueError(f"battery_pct must be int or None, got {type(battery_pct).__name__}")
            if not 0 <= battery_pct <= 100:
                raise ValueError(f"battery_pct must be 0-100, got {battery_pct}")
        if not isinstance(is_charging, bool):
            raise ValueError(f"is_charging must be bool, got {type(is_charging).__name__}")
        with self._lock:
            prev = self._state
            self._battery_pct = battery_pct
            self._is_charging = is_charging
            self._state = self._classify(battery_pct, is_charging, prev)
            self._history.append({"battery_pct": battery_pct,
                                  "is_charging": is_charging,
                                  "state": self._state})
            policy = dict(POLICIES[self._state])
            policy["state"] = self._state
            policy["battery_pct"] = battery_pct
            policy["is_charging"] = is_charging
            return policy

    def _classify(self, battery_pct: Optional[int], is_charging: bool,
                  prev_state: str) -> str:
        if is_charging:
            return STATE_NETWORK_CHARGING
        if battery_pct is None:
            # no telemetry: keep battery_ok profile, no savings
            return STATE_BATTERY_OK
        pct = battery_pct
        # Simple monotone classification: thresholds are evaluated on the
        # raw percentage every update (bounded hysteresis is layered on top
        # by the recovery guard below: a state must be clearly re-entered,
        # pct >= threshold + hysteresis, before stepping UP one level).
        if pct <= THRESHOLD_SHUTDOWN and self._opt_in:
            return STATE_AUTO_SHUTDOWN
        if pct <= THRESHOLD_CRITICAL:
            return STATE_BATTERY_CRITICAL
        if pct < THRESHOLD_LOW:
            return STATE_BATTERY_LOW
        # pct >= THRESHOLD_LOW: step up to OK only past threshold + hysteresis
        if (prev_state == STATE_BATTERY_LOW
                and prev_state != STATE_NETWORK_CHARGING
                and pct < THRESHOLD_LOW + self._hysteresis_percent):
            return STATE_BATTERY_LOW
        return STATE_BATTERY_OK

    # ------------------------------------------------------------------
    @property
    def state(self) -> str:
        with self._lock:
            return self._state

    @property
    def battery_pct(self) -> Optional[int]:
        with self._lock:
            return self._battery_pct

    @property
    def is_charging(self) -> Optional[bool]:
        with self._lock:
            return self._is_charging

    def history(self) -> list:
        with self._lock:
            return list(self._history)

    def should_pause_downloads(self) -> bool:
        return self.current_policy()["downloads_paused"]

    def current_policy(self) -> Dict[str, Any]:
        with self._lock:
            return dict(POLICIES[self._state])

    def as_row(self) -> Dict[str, Any]:
        """Diagnostics-view row for the phase-2b diagnostics contract."""
        with self._lock:
            return {"state": self._state,
                    "battery_pct": self._battery_pct,
                    "is_charging": self._is_charging}
