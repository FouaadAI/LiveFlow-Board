"""Resource guard: degradation levels 0-3 (plan SS6.5).

The guard samples CPU/RAM (and GPU where a platform can measure it)
every 2 s and classifies the last >= 10 s window into a degradation
level. A value a sampler cannot measure is reported as None and is
NEVER estimated - an unknown CPU load cannot escalate anything
(honesty rule of SS6.5: "wo ein Wert nicht messbar ist, wird er als
unbekannt gefuehrt, nicht geschaetzt").

Levels (thresholds from SS6.5, sustained over the whole window):
- L1: CPU > 75 % sustained OR RAM > 80 % sustained
- L2: CPU > 90 % sustained
- L3: RAM > 92 % sustained

Escalation happens as soon as a full window fulfils a higher level.
De-escalation is deliberately slower: one level per further full
window that no longer fulfils the current level, so the level cannot
flap around a threshold. Every level change is published as a
`daemon.status` event (domain "system") and passed to the optional
on_level callback the LaneManager uses for its effects (pause Lane C,
cap Lane A, stop Lane A at L3).

Samplers: POSIX reads /proc/stat + /proc/meminfo (works in this VM
and on Linux generally); Windows uses ctypes (GlobalMemoryStatusEx,
GetSystemTimes). GPU utilisation has no stdlib source on either
platform in v1, so gpu_percent is honestly None.
"""

from __future__ import annotations

import os
import sys
import threading
import time
from collections import deque
from dataclasses import dataclass
from typing import Callable, Protocol

from .event_hub import EventHub
from .events import utc_now_iso

DOMAIN = "system"
EVENT_STATUS = "daemon.status"

ENV_GUARD_INTERVAL = "LIVEFLOW_DAEMON_GUARD_INTERVAL_S"
DEFAULT_INTERVAL_S = 2.0
DEFAULT_WINDOW_S = 10.0

CPU_L1 = 75.0
RAM_L1 = 80.0
CPU_L2 = 90.0
RAM_L3 = 92.0

GUARD_FPS_OVERRIDE = 5.0


@dataclass(frozen=True)
class Sample:
    cpu_percent: float | None
    ram_percent: float | None
    gpu_percent: float | None


class Sampler(Protocol):
    name: str

    def sample(self) -> Sample: ...


class SystemSampler:
    """Platform sampler: /proc on POSIX, ctypes on Windows.

    The concrete backend is chosen once; `name` says which one is
    reporting ("proc" or "windows-ctypes") so the status never hides
    where its numbers come from.
    """

    def __init__(self):
        if sys.platform.startswith("win"):
            self.name = "windows-ctypes"
            self._backend: Sampler = _WindowsSampler()
        else:
            self.name = "proc"
            self._backend = _ProcSampler()

    def sample(self) -> Sample:
        return self._backend.sample()


class _ProcSampler:
    name = "proc"

    def __init__(self):
        self._prev_cpu: tuple[int, int] | None = None  # (idle, total)

    def sample(self) -> Sample:
        return Sample(
            cpu_percent=self._cpu_percent(),
            ram_percent=self._ram_percent(),
            gpu_percent=None,  # no stdlib GPU counter on POSIX (v1)
        )

    def _cpu_percent(self) -> float | None:
        try:
            with open("/proc/stat", encoding="ascii") as fh:
                parts = fh.readline().split()
        except OSError:
            return None
        if len(parts) < 5 or parts[0] != "cpu":
            return None
        try:
            values = [int(v) for v in parts[1:]]
        except ValueError:
            return None
        idle = values[3] + (values[4] if len(values) > 4 else 0)
        total = sum(values)
        previous = self._prev_cpu
        self._prev_cpu = (idle, total)
        if previous is None:
            return None  # first read only establishes the baseline
        d_total = total - previous[1]
        d_idle = idle - previous[0]
        if d_total <= 0:
            return None
        return round(100.0 * (1.0 - d_idle / d_total), 2)

    def _ram_percent(self) -> float | None:
        try:
            info: dict[str, int] = {}
            with open("/proc/meminfo", encoding="ascii") as fh:
                for line in fh:
                    key, _, rest = line.partition(":")
                    fields = rest.split()
                    if fields:
                        info[key.strip()] = int(fields[0])
        except (OSError, ValueError):
            return None
        total = info.get("MemTotal", 0)
        available = info.get("MemAvailable")
        if total <= 0 or available is None:
            return None
        return round(100.0 * (1.0 - available / total), 2)


class _WindowsSampler:  # pragma: no cover - Windows-only code path
    name = "windows-ctypes"

    def __init__(self):
        self._prev_times: tuple[int, int, int] | None = None

    def sample(self) -> Sample:
        return Sample(
            cpu_percent=self._cpu_percent(),
            ram_percent=self._ram_percent(),
            gpu_percent=None,  # no stdlib GPU counter on Windows (v1)
        )

    def _ram_percent(self) -> float | None:
        import ctypes
        from ctypes import wintypes

        class _MemoryStatusEx(ctypes.Structure):
            _fields_ = [
                ("dwLength", wintypes.DWORD),
                ("dwMemoryLoad", wintypes.DWORD),
                ("ullTotalPhys", ctypes.c_ulonglong),
                ("ullAvailPhys", ctypes.c_ulonglong),
                ("ullTotalPageFile", ctypes.c_ulonglong),
                ("ullAvailPageFile", ctypes.c_ulonglong),
                ("ullTotalVirtual", ctypes.c_ulonglong),
                ("ullAvailVirtual", ctypes.c_ulonglong),
                ("ullAvailExtendedVirtual", ctypes.c_ulonglong),
            ]

        status = _MemoryStatusEx()
        status.dwLength = ctypes.sizeof(_MemoryStatusEx)
        if not ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(status)):
            return None
        # dwMemoryLoad is the OS's own "percent of memory in use".
        return float(status.dwMemoryLoad)

    def _cpu_percent(self) -> float | None:
        import ctypes
        from ctypes import wintypes

        class _FileTime(ctypes.Structure):
            _fields_ = [("lo", wintypes.DWORD), ("hi", wintypes.DWORD)]

            def value(self) -> int:
                return (self.hi << 32) | self.lo

        idle, kernel, user = _FileTime(), _FileTime(), _FileTime()
        ok = ctypes.windll.kernel32.GetSystemTimes(
            ctypes.byref(idle), ctypes.byref(kernel), ctypes.byref(user)
        )
        if not ok:
            return None
        current = (idle.value(), kernel.value(), user.value())
        previous = self._prev_times
        self._prev_times = current
        if previous is None:
            return None  # first read only establishes the baseline
        d_idle = current[0] - previous[0]
        d_total = (current[1] - previous[1]) + (current[2] - previous[2])
        if d_total <= 0:
            return None
        return round(100.0 * (1.0 - d_idle / d_total), 2)


class FakeSampler:
    """Settable sampler for tests and the soak tool (name "fake")."""

    name = "fake"

    def __init__(self, cpu: float | None = None, ram: float | None = None,
                 gpu: float | None = None):
        self._sample = Sample(cpu, ram, gpu)
        self.calls = 0

    def set(self, cpu: float | None = None, ram: float | None = None,
            gpu: float | None = None) -> None:
        self._sample = Sample(cpu, ram, gpu)

    def sample(self) -> Sample:
        self.calls += 1
        return self._sample


def interval_from_env(env: dict[str, str] | None = None) -> float:
    """Guard interval: LIVEFLOW_DAEMON_GUARD_INTERVAL_S, default 2 s."""
    env = os.environ if env is None else env
    raw = env.get(ENV_GUARD_INTERVAL, "")
    try:
        value = float(raw) if raw else DEFAULT_INTERVAL_S
    except ValueError:
        return DEFAULT_INTERVAL_S
    return value if value > 0 else DEFAULT_INTERVAL_S


class ResourceGuard:
    """Windowed degradation classifier with an optional sampler thread.

    `step()` performs exactly one sample + evaluation; tests drive it
    directly with a fake sampler and a fake clock, production runs it
    from `start()`'s thread every `interval_s`.
    """

    def __init__(
        self,
        sampler: Sampler,
        hub: EventHub | None = None,
        *,
        interval_s: float = DEFAULT_INTERVAL_S,
        window_s: float = DEFAULT_WINDOW_S,
        clock: Callable[[], float] = time.monotonic,
        on_level: Callable[[int, int, Sample], None] | None = None,
    ):
        if interval_s <= 0 or window_s <= 0:
            raise ValueError("interval_s and window_s must be positive")
        self._sampler = sampler
        self._hub = hub
        self._interval_s = float(interval_s)
        self._window_s = float(window_s)
        self._clock = clock
        self.on_level = on_level
        self._lock = threading.Lock()
        self._samples: deque[tuple[float, Sample]] = deque()
        self._latest: Sample | None = None
        self._level = 0
        self._level_since: str | None = utc_now_iso()
        self._calm_since: float | None = None
        self._stop = threading.Event()
        self._thread: threading.Thread | None = None

    # -- sampling + classification -----------------------------------------

    def step(self) -> int:
        """Take one sample, evaluate the window, apply level changes."""
        try:
            sample = self._sampler.sample()
        except Exception:
            sample = Sample(None, None, None)  # a broken sampler reads as unknown
        now = self._clock()
        with self._lock:
            self._latest = sample
            self._samples.append((now, sample))
            # Retain one interval past the window: with real-time
            # jitter the retained span otherwise sits permanently a
            # fraction below the window and it would never read full.
            while self._samples and \
                    now - self._samples[0][0] > self._window_s + self._interval_s:
                self._samples.popleft()
            desired, reason = self._desired_level_locked(now)
            if desired > self._level:
                self._change_level_locked(desired, reason, sample)
                self._calm_since = None
            elif desired < self._level:
                # De-escalation: one level per further full window
                # that stays below the current level (no flapping).
                if self._calm_since is None:
                    self._calm_since = now
                elif now - self._calm_since >= self._window_s:
                    self._change_level_locked(
                        self._level - 1, "window_below_current_level", sample
                    )
                    self._calm_since = now
            else:
                self._calm_since = None
            return self._level

    def _window_locked(self, now: float) -> list[Sample]:
        """Samples forming a full window, or [] while it is filling.

        Full means the retained samples span at least the window
        minus one sample interval - the interval of tolerance absorbs
        scheduler jitter on the guard thread (a real clock never
        lands samples on exact multiples of the interval).
        """
        if not self._samples:
            return []
        span = self._samples[-1][0] - self._samples[0][0]
        if span < self._window_s - self._interval_s:
            return []
        return [sample for _, sample in self._samples]

    def _desired_level_locked(self, now: float) -> tuple[int, str]:
        window = self._window_locked(now)
        if not window:
            return self._level, "window_filling"

        def sustained(values: list[float | None], threshold: float) -> bool:
            # Sustained means: every sample in the window measured the
            # metric AND exceeded the threshold. A None anywhere makes
            # the claim unprovable, so it cannot escalate (SS6.5).
            return all(v is not None and v > threshold for v in values)

        cpu = [s.cpu_percent for s in window]
        ram = [s.ram_percent for s in window]
        if sustained(ram, RAM_L3):
            return 3, f"ram_sustained_above_{RAM_L3:g}"
        if sustained(cpu, CPU_L2):
            return 2, f"cpu_sustained_above_{CPU_L2:g}"
        if sustained(cpu, CPU_L1):
            return 1, f"cpu_sustained_above_{CPU_L1:g}"
        if sustained(ram, RAM_L1):
            return 1, f"ram_sustained_above_{RAM_L1:g}"
        return 0, "window_within_limits"

    def _change_level_locked(self, level: int, reason: str, sample: Sample) -> None:
        previous = self._level
        self._level = level
        self._level_since = utc_now_iso()
        if self.on_level is not None:
            self.on_level(level, previous, sample)
        if self._hub is not None:
            self._hub.publish(EVENT_STATUS, DOMAIN, {
                "level": level,
                "previous_level": previous,
                "reason": reason,
                "cpu_percent": sample.cpu_percent,
                "ram_percent": sample.ram_percent,
            })

    # -- status ---------------------------------------------------------------

    @property
    def level(self) -> int:
        with self._lock:
            return self._level

    @property
    def sampler_name(self) -> str:
        return self._sampler.name

    def status_payload(self) -> dict:
        """The `resources` object of the status contract (SS6.5)."""
        with self._lock:
            latest = self._latest
            return {
                "cpu_percent": latest.cpu_percent if latest else None,
                "ram_percent": latest.ram_percent if latest else None,
                "gpu_percent": latest.gpu_percent if latest else None,
                "level": self._level,
                "level_since": self._level_since,
                "sampler": self._sampler.name,
            }

    # -- thread lifecycle -------------------------------------------------------

    def start(self) -> None:
        with self._lock:
            if self._thread is not None and self._thread.is_alive():
                return
            self._stop.clear()
            self._thread = threading.Thread(
                target=self._run_loop, name="resource-guard", daemon=True
            )
            self._thread.start()

    def _run_loop(self) -> None:
        while not self._stop.is_set():
            self.step()
            self._stop.wait(self._interval_s)

    def stop(self) -> None:
        self._stop.set()
        thread = self._thread
        if thread is not None and thread.is_alive() and \
                thread is not threading.current_thread():
            thread.join(timeout=2.0)
        self._thread = None
