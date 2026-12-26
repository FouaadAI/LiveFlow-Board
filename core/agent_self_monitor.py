"""LiveFlow OS - core/agent_self_monitor.py

Live SoC monitoring & LLM throttling for LiveFlow-v6 (CM5 8GB, passive cooling).

Behavior (per workflow.md Phase 2 / liveflow_os_reference.md §4):
  - reads CPU temperature from /sys/class/thermal/thermal_zone0/temp
    (Windows dev hosts: falls back to the configured test source / simulated mode)
  - NORMAL  (< 65 °C):  max_tokens=350, threads=3
  - THROTTLE(65-74 °C): max_tokens=160, threads=2
  - PAUSE    (>= 75 °C): local LLM paused -> 0ms Fast-Router fallback
    until temperature drops below resume threshold (62 °C, hysteresis).
Additionally samples RAM free/used, disk free, and (on the device) battery.

The monitor never blocks: every read is best-effort with a default fallback.
"""

from __future__ import annotations

import os
import shutil
import time
from dataclasses import dataclass
from typing import Any, Dict, Optional

THERMAL_ZONE = "/sys/class/thermal/thermal_zone0/temp"

# thresholds (°C) — LiveFlow-v6 passive-cooling design
TEMP_NORMAL_MAX = 65.0
TEMP_THROTTLE_MAX = 75.0
TEMP_RESUME = 62.0

# LLM budgets per state (masterprompt §2)
LLM_PROFILE_NORMAL = {"max_tokens": 350, "threads": 3}
LLM_PROFILE_THROTTLE = {"max_tokens": 160, "threads": 2}
LLM_PROFILE_PAUSE = {"max_tokens": 0, "threads": 0}

STATE_NORMAL = "normal"
STATE_THROTTLE = "throttle"
STATE_PAUSE = "pause"

RAM_TOTAL_MB = 8192          # CM5108000 = 8 GB
LLM_RAM_BUDGET_MB = 2500     # llama.cpp Q4_K_M ceiling (workflow Phase 0)


@dataclass
class SystemRead:
    cpu_temp_c: float
    ram_used_mb: int
    ram_free_mb: int
    disk_free_mb: int
    battery_pct: Optional[int] = None
    is_charging: Optional[bool] = None

    def as_dict(self) -> Dict[str, Any]:
        return {"cpu_temp_c": self.cpu_temp_c, "ram_used_mb": self.ram_used_mb,
                "ram_free_mb": self.ram_free_mb, "disk_free_mb": self.disk_free_mb,
                "battery_pct": self.battery_pct, "is_charging": self.is_charging}


class AgentSelfMonitor:
    def __init__(self,
                 llm_pause_hook: Optional[Any] = None,
                 llm_resume_hook: Optional[Any] = None,
                 battery_hook: Optional[Any] = None,
                 thermal_reader: Optional[Any] = None) -> None:
        self.state = STATE_NORMAL
        self.llm_pause_hook = llm_pause_hook      # callable() -> pause llama.cpp server
        self.llm_resume_hook = llm_resume_hook    # callable() -> resume llama.cpp server
        self.battery_hook = battery_hook          # callable() -> {"pct": int|None, "charging": bool|None}
        self.thermal_reader = thermal_reader      # callable() -> float °C (injection for tests)
        self.last_read: Optional[SystemRead] = None
        self._llm_was_paused = False

    # ------------------------------------------------------------------
    # readings
    # ------------------------------------------------------------------
    def read_cpu_temp(self) -> float:
        if self.thermal_reader is not None:
            try:
                return float(self.thermal_reader())
            except (TypeError, ValueError):
                pass
        try:
            with open(THERMAL_ZONE, "r") as f:
                return int(f.read().strip()) / 1000.0
        except (OSError, ValueError):
            return 0.0  # dev-host fallback (e.g. Windows): treat as cold

    def read_ram(self) -> tuple[int, int]:
        try:
            import psutil  # optional on device
            vm = psutil.virtual_memory()
            return int(vm.used / (1024 * 1024)), int(vm.available / (1024 * 1024))
        except ImportError:
            try:
                with open("/proc/meminfo") as f:
                    lines = f.readlines()
                vals = {}
                for ln in lines:
                    k, v = ln.split(":", 1)
                    vals[k] = int(v.strip().split()[0]) // 1024
                return RAM_TOTAL_MB - vals.get("MemAvailable", 0), vals.get("MemAvailable", 0)
            except OSError:
                used = 1200  # conservative dev-host estimate
                return used, RAM_TOTAL_MB - used

    def read_disk_free(self) -> int:
        try:
            usage = shutil.disk_usage(os.sep)
            return int(usage.free / (1024 * 1024))
        except OSError:
            return 0

    def read_system(self) -> SystemRead:
        temp = self.read_cpu_temp()
        used, free = self.read_ram()
        bat = {"pct": None, "charging": None}
        if self.battery_hook is not None:
            bat = self.battery_hook() or bat
        self.last_read = SystemRead(
            cpu_temp_c=round(temp, 1), ram_used_mb=used, ram_free_mb=free,
            disk_free_mb=self.read_disk_free(),
            battery_pct=bat.get("pct"), is_charging=bat.get("charging"))
        return self.last_read

    # ------------------------------------------------------------------
    # state machine + throttling decisions
    # ------------------------------------------------------------------
    def evaluate(self) -> Dict[str, Any]:
        """Sample one reading and update the throttle state machine.
        Returns the effective LLM profile to apply."""
        read = self.read_system()
        t = read.cpu_temp_c
        prev = self.state
        if t >= TEMP_THROTTLE_MAX:
            self.state = STATE_PAUSE
        elif t >= TEMP_NORMAL_MAX:
            self.state = STATE_THROTTLE if prev != STATE_PAUSE else STATE_PAUSE  # hysteresis hold
        elif t < TEMP_RESUME:
            self.state = STATE_NORMAL
        # 65 <= t < 62 after pause: stay paused until < 62 (handled above)

        if self.state == STATE_PAUSE and not self._llm_was_paused:
            self._llm_was_paused = True
            if self.llm_pause_hook:
                try:
                    self.llm_pause_hook()
                except Exception:
                    pass
        elif self.state == STATE_NORMAL and self._llm_was_paused:
            self._llm_was_paused = False
            if self.llm_resume_hook:
                try:
                    self.llm_resume_hook()
                except Exception:
                    pass

        profile = (LLM_PROFILE_PAUSE if self.state == STATE_PAUSE else
                   LLM_PROFILE_THROTTLE if self.state == STATE_THROTTLE else
                   LLM_PROFILE_NORMAL)
        # RAM guard: if LLM budget cannot fit in free RAM, force pause
        ram_ok = read.ram_free_mb > LLM_RAM_BUDGET_MB + 500
        if not ram_ok and self.state == STATE_NORMAL:
            profile = dict(LLM_PROFILE_PAUSE)
        return {"state": self.state, "llm_profile": profile,
                "llm_paused": profile["max_tokens"] == 0,
                "temp_c": read.cpu_temp_c, "ram_free_mb": read.ram_free_mb,
                "fast_router_fallback": profile["max_tokens"] == 0}

    def guard_llm_turn(self, requested_max_tokens: int) -> int:
        """Apply before each LLM inference; returns effective max_tokens (0 = deny turn)."""
        eff = self.evaluate()
        if eff["llm_paused"]:
            return 0
        return min(requested_max_tokens, eff["llm_profile"]["max_tokens"])
