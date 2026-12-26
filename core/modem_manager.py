"""LiveFlow OS - core/modem_manager.py

Phase 9: SIM/LTE modem interface (CM5 + external 4G modem, push-push SIM).

Software/schnittstellen architecture - injection-first:
  - ModemManager detects an attached modem via an injectable device probe
    (`probe_fn`: on the device = AT/usb query; in tests = fake). Without a
    probe (dev host): modem_detected=False, everything degrades gracefully
    (offline = normal state, nothing degrades).
  - SIM status FSM: no_sim -> sim_pin_required -> sim_ready -> registered /
    roaming / denied (transitions via injected `sim_read_fn`).
  - Signal quality: 0-5 bars derived from an injected RSSI (dBm) read.
  - Voice/call hook: place_call(number) -> structured result contract
    ({ok, reason, ...}); failures NEVER raise out of the manager.
  - status(): full status incl. the preferred emergency path
    (cellular > wlan > local_card) consistent with EmergencyTrigger
    fallback hierarchy.

No secrets, stdlib only; never touches storage/*.db originals.
"""

from __future__ import annotations

import threading
from typing import Any, Callable, Dict, Optional

# SIM states (FSM)
SIM_NO_SIM = "no_sim"
SIM_PIN_REQUIRED = "sim_pin_required"
SIM_READY = "sim_ready"
SIM_REGISTERED = "registered"
SIM_ROAMING = "roaming"
SIM_DENIED = "denied"
SIM_STATES = (SIM_NO_SIM, SIM_PIN_REQUIRED, SIM_READY, SIM_REGISTERED,
              SIM_ROAMING, SIM_DENIED)

# registration states (subset view of SIM_STATES)
REG_OK = (SIM_REGISTERED, SIM_ROAMING)

# emergency path preference (mirrors EmergencyTrigger fallback hierarchy)
PATH_CELLULAR = "cellular"
PATH_WLAN = "wlan"
PATH_LOCAL_CARD = "local_card"

# RSSI (dBm) -> bars mapping (0-5)
# values <= -100 dBm map to 0 bars (no usable signal, handled in rssm_to_bars)
_RSSI_BARS = (
    (-90.0, 1),    # very weak
    (-80.0, 2),
    (-70.0, 3),
    (-60.0, 4),
    (float("inf"), 5),   # > -60 dBm: excellent
)


def rssm_to_bars(rssi_dbm: Optional[float]) -> int:
    """Map an LTE RSSI (dBm) onto 0..5 signal bars (pure)."""
    if rssi_dbm is None:
        return 0
    try:
        val = float(rssi_dbm)
    except (TypeError, ValueError):
        return 0
    if val <= -100.0:      # very weak-or-worse: no usable signal
        return 0
    for floor, bars in _RSSI_BARS:
        if val <= floor:
            return bars
    return 0


class ModemManager:
    """SIM/LTE modem state + voice hook abstraction (injection-first)."""

    def __init__(self,
                 probe_fn: Optional[Callable[[], bool]] = None,
                 sim_read_fn: Optional[Callable[[], Dict[str, Any]]] = None,
                 signal_fn: Optional[Callable[[], Optional[float]]] = None,
                 wlan_probe: Optional[Callable[[], bool]] = None,
                 call_hook: Optional[Callable[[str], Dict[str, Any]]] = None,
                 voice: Any = None,
                 announce_lang: str = "de") -> None:
        self.probe_fn = probe_fn
        self.sim_read_fn = sim_read_fn
        self.signal_fn = signal_fn
        self.wlan_probe = wlan_probe
        self.call_hook = call_hook
        self.voice = voice
        self.announce_lang = announce_lang
        self._lock = threading.Lock()
        self._sim_state: str = SIM_NO_SIM

    # ------------------------------------------------------------------
    # detection
    # ------------------------------------------------------------------
    def modem_detected(self) -> bool:
        """True when an external modem probe succeeds (or probe returns
        True in tests). Without a probe: False (graceful degrade)."""
        if self.probe_fn is None:
            return False
        try:
            return bool(self.probe_fn())
        except Exception:
            return False

    # ------------------------------------------------------------------
    # SIM FSM
    # ------------------------------------------------------------------
    def refresh_sim(self) -> str:
        """Run one injected SIM read and derive the FSM state (returns the
        resulting state). Without probe/modem or reader: stays no_sim."""
        if not self.modem_detected() or self.sim_read_fn is None:
            with self._lock:
                self._sim_state = SIM_NO_SIM
            return self._sim_state
        try:
            raw = self.sim_read_fn() or {}
        except Exception:
            raw = {}
        state = str(raw.get("state", SIM_NO_SIM))
        if state not in SIM_STATES:
            state = SIM_NO_SIM
        with self._lock:
            self._sim_state = state
            self._last_read = dict(raw)
        return state

    @property
    def sim_state(self) -> str:
        with self._lock:
            return self._sim_state

    # ------------------------------------------------------------------
    # signal
    # ------------------------------------------------------------------
    def signal(self) -> Dict[str, Any]:
        """Signal quality view: raw RSSI (when readable) + 0-5 bars."""
        rssi: Optional[float] = None
        if self.signal_fn is not None and self.modem_detected():
            try:
                rssi = self.signal_fn()
            except Exception:
                rssi = None
        return {"rssi_dbm": rssi, "bars": rssm_to_bars(rssi)}

    # ------------------------------------------------------------------
    # calls
    # ------------------------------------------------------------------
    def place_call(self, number: str) -> Dict[str, Any]:
        """Structured call result contract. Never raises; a missing hook or
        a failed call is a structured outcome the emergency flow reports."""
        number = (number or "").strip()
        if not number or len(number) > 40:
            return {"ok": False, "reason": "invalid_number"}
        if not self.modem_detected():
            return {"ok": False, "reason": "no_modem"}
        if self.sim_state not in REG_OK:
            return {"ok": False, "reason": f"sim_{self.sim_state}"}
        if self.call_hook is None:
            return {"ok": False, "reason": "no_call_channel"}
        try:
            res = self.call_hook(number)
            if isinstance(res, dict):
                res.setdefault("ok", bool(res.get("reached")))
                return res
            return {"ok": bool(res)}
        except Exception as exc:  # noqa: BLE001 - structured failures only
            return {"ok": False,
                    "reason": f"{type(exc).__name__}: {exc}"}

    # ------------------------------------------------------------------
    # status + emergency path (Diagnostics / device check view)
    # ------------------------------------------------------------------
    def status(self) -> Dict[str, Any]:
        """Full status incl. preferred emergency path (cellular > wlan >
        local_card). This is the Diagnostics/device-check contract."""
        detected = self.modem_detected()
        signal = self.signal()
        sims = {
            SIM_NO_SIM: (False, "no"),
            SIM_PIN_REQUIRED: (False, "pin_required"),
            SIM_READY: (True, "inserted"),
            SIM_REGISTERED: (True, "registered"),
            SIM_ROAMING: (True, "registered"),
            SIM_DENIED: (False, "denied"),
        }[self.sim_state]
        sim_inserted, sim_label = sims
        registered = self.sim_state in REG_OK
        # preferred emergency path (mirrors EmergencyTrigger fallbacks)
        if detected and sim_inserted and registered and signal["bars"] > 0:
            path = PATH_CELLULAR
        elif self.wlan_probe is not None and self._wlan_ok():
            path = PATH_WLAN
        else:
            path = PATH_LOCAL_CARD
        return {
            "modem_detected": detected,
            "sim_state": self.sim_state,
            "sim_inserted": sim_inserted,
            "sim_label": sim_label,
            "registered": registered,
            "signal": signal,
            "emergency_path": path,
        }

    def _wlan_ok(self) -> bool:
        try:
            return bool(self.wlan_probe())
        except Exception:
            return False


__all__ = ["ModemManager", "rssm_to_bars", "SIM_STATES",
           "SIM_NO_SIM", "SIM_PIN_REQUIRED", "SIM_READY", "SIM_REGISTERED",
           "SIM_ROAMING", "SIM_DENIED", "PATH_CELLULAR", "PATH_WLAN",
           "PATH_LOCAL_CARD"]
