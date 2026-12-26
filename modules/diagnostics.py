"""LiveFlow OS - modules/diagnostics.py

Diagnostics view contract (Phase 2b, item 9).

System > "About & Diagnostics" data provider: the Phase-4 UI renders rows
from as_view(); this module only COLLECTS data, it owns no UI.

Reuses brain.agent_self_monitor where importable (psutil-backed RAM,
/sys-backed CPU temperature) with pure fallbacks on dev hosts. All
readings are best-effort and never raise.

Includes an in-memory ring-buffer log (push_log) and a selftest() that
reports per-check ok/simulated flags (mic/speaker/touch/wifi) - simulated
on dev hosts where the hardware probe is unavailable.
"""

from __future__ import annotations
import platform
import time
from collections import deque
from typing import Any, Callable, Dict, List, Optional

APP_VERSION = "0.3.0-phase2b"
MODEL = "LiveFlow-v6"
LOG_TAIL_DEFAULT = 30

SELFTEST_CHECKS = ("mic", "speaker", "touch", "wifi")


def _host_model_fallback() -> str:
    """LiveFlow-v6 on the device; descriptive fallback on dev hosts."""
    if platform.system() == "Linux":
        return MODEL
    return f"{MODEL} (host: {platform.system()} {platform.release()})"


def _battery_label(battery: Dict[str, Any]) -> str:
    if not battery.get("available"):
        return "not available"
    pct = battery.get("pct")
    if battery.get("charging"):
        return f"charging{f' ({pct}%)' if pct is not None else ''}"
    return f"{pct}%" if pct is not None else "unknown"


class DiagnosticsSnapshot:
    """Collects system facts + last log lines into a UI-renderable view."""

    def __init__(self,
                 model: Optional[str] = None,
                 last_update_status: Optional[str] = None,
                 battery_hook: Optional[Callable[[], Dict[str, Any]]] = None,
                 now_fn: Optional[Callable[[], float]] = None,
                 log_tail_size: int = LOG_TAIL_DEFAULT) -> None:
        self.app_version = APP_VERSION
        self.model = model or _host_model_fallback()
        self.last_update_status = last_update_status
        self.battery_hook = battery_hook  # callable() -> {"pct", "charging"}
        self._now_fn = now_fn or time.time
        self._log: deque = deque(maxlen=max(1, int(log_tail_size)))
        self._uptime_origin = self._now_fn()

    # ------------------------------------------------------------------
    # log ring buffer
    # ------------------------------------------------------------------
    def push_log(self, line: str) -> None:
        if not isinstance(line, str):
            raise ValueError("log line must be a string")
        self._log.append(line.rstrip("\n"))

    def log_tail(self, n: Optional[int] = None) -> List[str]:
        """Last n (default: buffer size) log lines, oldest first."""
        size = len(self._log) if n is None else max(0, min(n, len(self._log)))
        if not size:
            return []
        return list(self._log)[len(self._log) - size:]

    # ------------------------------------------------------------------
    # sensors (reuse agent_self_monitor when importable)
    # ------------------------------------------------------------------
    def _monitor(self):
        try:
            from core.agent_self_monitor import AgentSelfMonitor
            return AgentSelfMonitor()
        except Exception:
            return None

    def read_ram_mb(self) -> Dict[str, int]:
        """(used, free) via agent_self_monitor.read_ram (psutil / /proc fallback)."""
        mon = self._monitor()
        if mon is not None:
            try:
                used, free = mon.read_ram()
                return {"used": int(used), "free": int(free)}
            except Exception:
                pass
        return {"used": 0, "free": 0}

    def read_cpu_temp_c(self) -> float:
        """CPU temperature via agent_self_monitor (dev-host fallback: 0.0)."""
        mon = self._monitor()
        if mon is not None:
            try:
                return float(mon.read_cpu_temp())
            except Exception:
                pass
        return 0.0

    def read_disk_free_mb(self) -> int:
        mon = self._monitor()
        if mon is not None:
            try:
                return int(mon.read_disk_free())
            except Exception:
                pass
        return 0

    def read_kernel(self) -> str:
        return platform.release() or "unknown"

    def read_uptime_s(self) -> int:
        """Best-effort uptime of the diagnostics provider in seconds."""
        return int(max(0, self._now_fn() - self._uptime_origin))

    def read_battery(self) -> Dict[str, Any]:
        if self.battery_hook is not None:
            try:
                data = self.battery_hook() or {}
                return {"pct": data.get("pct"), "charging": data.get("charging"),
                        "available": True}
            except Exception:
                pass
        return {"pct": None, "charging": None, "available": False}

    # ------------------------------------------------------------------
    # selftest
    # ------------------------------------------------------------------
    def selftest(self,
                 probes: Optional[Dict[str, Callable[[], bool]]] = None) -> Dict[str, Dict[str, Any]]:
        """Per-check ok/simulated report for mic/speaker/touch/wifi.

        probes: optional injection map check -> callable() -> bool (tests).
        Without probes no hardware is touched: results are simulated=True
        (dev-host behavior).
        """
        probes = probes or {}
        results: Dict[str, Dict[str, Any]] = {}
        for check in SELFTEST_CHECKS:
            probe = probes.get(check)
            if probe is None:
                results[check] = {"ok": True, "simulated": True}
            else:
                try:
                    results[check] = {"ok": bool(probe()), "simulated": False}
                except Exception as exc:
                    results[check] = {"ok": False, "simulated": False,
                                      "error": f"{type(exc).__name__}: {exc}"}
        return results

    # ------------------------------------------------------------------
    # view
    # ------------------------------------------------------------------
    def as_view(self) -> Dict[str, Any]:
        """UI-renderable dict: 'rows' for the list view, 'meta' for sparklines."""
        ram = self.read_ram_mb()
        temp = self.read_cpu_temp_c()
        battery = self.read_battery()
        tail = self.log_tail()
        return {
            "rows": [
                {"label": "Version", "value": self.app_version},
                {"label": "Model", "value": self.model},
                {"label": "Kernel", "value": self.read_kernel()},
                {"label": "Uptime (s)", "value": self.read_uptime_s()},
                {"label": "RAM used/free (MB)", "value": f"{ram['used']} / {ram['free']}"},
                {"label": "Disk free (MB)", "value": self.read_disk_free_mb()},
                {"label": "CPU temp (C)", "value": temp},
                {"label": "Battery", "value": _battery_label(battery)},
                {"label": "Last update", "value": self.last_update_status or "unknown"},
                {"label": "Log tail", "value": tail},
            ],
            "meta": {"app_version": self.app_version, "model": self.model,
                     "cpu_temp_c": temp, "ram_mb": ram,
                     "disk_free_mb": self.read_disk_free_mb(),
                     "battery": battery,
                     "last_update_status": self.last_update_status,
                     "log_tail": tail},
        }

    # ------------------------------------------------------------------
    # Phase 9: modem / emergency status (device check contract)
    # ------------------------------------------------------------------
    def modem_view(self, modem_manager: Any = None,
                   t: Any = None) -> Dict[str, Any]:
        """Full modem/emergency status block for 'About & Diagnostics' +
        the device check. Rows follow the Diagnostics row contract; the
        status payload of ModemManager.status() is included verbatim so
        the UI can render bars/badges. modem_manager may be None (graceful
        degrade: 'no modem detected' - offline normal state)."""
        if modem_manager is None:
            return {"rows": [
                {"label": "Modem", "value": "not detected"},
                {"label": "Emergency path", "value": "local_card"},
            ], "status": {"modem_detected": False,
                          "emergency_path": "local_card"}}
        try:
            status = modem_manager.status()
        except Exception as exc:  # noqa: BLE001 - diagnostics never raises
            return {"rows": [{"label": "Modem", "value": f"error: {exc}"}],
                    "status": {"modem_detected": False}}
        signal = status.get("signal") or {}
        rows = [
            {"label": "Modem",
             "value": "detected" if status.get("modem_detected")
                      else "not detected"},
            {"label": "SIM",
             "value": f"{status.get('sim_label', 'no')} "
                      f"({status.get('sim_state', 'no_sim')})"},
            {"label": "Registered", "value": "yes" if status.get("registered")
             else "no"},
            {"label": "Signal", "value": f"{signal.get('bars', 0)}/5 bars"},
            {"label": "Emergency path", "value":
                status.get("emergency_path", "local_card")},
        ]
        return {"rows": rows, "status": status}
