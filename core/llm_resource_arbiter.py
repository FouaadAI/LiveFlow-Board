"""LiveFlow OS - core/llm_resource_arbiter.py

LLM-exclusive resource priority (§3e): while the local llama.cpp inference
is active, non-critical background work is paused (SIGSTOP / handle-pause)
and released after completion + cooldown (SIGCONT).

Invariants:
  - PROTECTED never paused: media_player/soft_limiter/TTS/STT workers,
    AccessibilityVoiceEngine, PanicStop registry, SystemGuard.
  - CRITICAL keep running: alarms/adhan/timer schedulers.
  - Keeps PanicStop intact: arbiter itself is a registered panic component.
  - Injection-first: process pausing goes through `pause_fn`/`resume_fn` so
    tests never need a POSIX process.
"""

from __future__ import annotations

import os
import signal
import threading
import time
from dataclasses import dataclass, field
from typing import Any, Callable, Dict, List, Optional

COOLDOWN_S = 10.0
MAX_PAUSE_SETS = 8          # arbiter safety bound


PROTECTED_NAMES = frozenset({
    "media_player", "soft_limiter", "tts_piper", "stt_whisper",
    "accessibility_voice_engine", "panic_stop", "system_guard",
    "app_lifecycle_manager",
})
CRITICAL_NAMES = frozenset({"alarm_scheduler", "adhan_scheduler", "timer_dispatcher"})


@dataclass
class ManagedProcess:
    name: str
    pid: Optional[int]
    kind: str = "background"         # background | protected | critical
    paused: bool = False
    pause_count: int = 0

    def as_dict(self) -> Dict[str, Any]:
        return {"name": self.name, "pid": self.pid, "kind": self.kind,
                "paused": self.paused, "pause_count": self.pause_count}


class LLMResourceArbiter:
    def __init__(self,
                 pause_fn: Optional[Callable[[ManagedProcess], bool]] = None,
                 resume_fn: Optional[Callable[[ManagedProcess], bool]] = None,
                 panic: Any = None,
                 voice: Any = None,
                 cooldown_s: float = COOLDOWN_S) -> None:
        self.pause_fn = pause_fn or self._posix_pause
        self.resume_fn = resume_fn or self._posix_resume
        self.panic = panic
        self.voice = voice
        self.cooldown_s = cooldown_s
        self.processes: Dict[str, ManagedProcess] = {}
        self.inference_active = False
        self._last_release_at: float = 0.0
        self._lock = threading.Lock()
        if panic is not None:
            try:
                panic.register("llm_arbiter", self.release_now)
            except Exception:
                pass

    # ------------------------------------------------------------------
    def register(self, name: str, pid: Optional[int], kind: str = "background") -> Dict[str, Any]:
        if kind not in ("background", "protected", "critical"):
            raise ValueError("kind must be background|protected|critical")
        if name in PROTECTED_NAMES:
            kind = "protected"          # invariant enforced
        if name in CRITICAL_NAMES:
            kind = "critical"
        with self._lock:
            self.processes[name] = ManagedProcess(name=name, pid=pid, kind=kind)
        return {"ok": True, "name": name, "kind": kind}

    def unregister(self, name: str) -> None:
        with self._lock:
            self.processes.pop(name, None)

    # ------------------------------------------------------------------
    # POSIX default hooks (device); injections used in tests/dev
    # ------------------------------------------------------------------
    @staticmethod
    def _posix_pause(proc: ManagedProcess) -> bool:
        if proc.pid is None:
            return False
        try:
            os.kill(proc.pid, signal.SIGSTOP)
            return True
        except (OSError, ProcessLookupError):
            return False

    @staticmethod
    def _posix_resume(proc: ManagedProcess) -> bool:
        if proc.pid is None:
            return False
        try:
            os.kill(proc.pid, signal.SIGCONT)
            return True
        except (OSError, ProcessLookupError):
            return False

    # ------------------------------------------------------------------
    def inference_begin(self) -> Dict[str, Any]:
        """Called by llm_worker when llama.cpp starts generating."""
        with self._lock:
            if self.inference_active:
                return {"ok": True, "already": True}
            if len(self.processes) > MAX_PAUSE_SETS * 4:
                return {"ok": False, "reason": "too_many_registered"}
            self.inference_active = True
            paused: List[str] = []
            for name, proc in self.processes.items():
                if proc.kind == "background":
                    if self.pause_fn(proc):
                        proc.paused = True
                        proc.pause_count += 1
                        paused.append(name)
            self._paused = list(paused)
        return {"ok": True, "paused": paused}

    def inference_end(self) -> Dict[str, Any]:
        """Release paused work after cooldown; returns ETA dict."""
        started = time.monotonic()
        with self._lock:
            if not self.inference_active:
                return {"ok": True, "already": True}
            self.inference_active = False
        # cooldown applies AFTER the lock, monotonic
        self._last_release_at = started + self.cooldown_s

        def release() -> Dict[str, Any]:
            released: List[str] = []
            with self._lock:
                for name in self._paused:
                    p = self.processes.get(name)
                    if p is None or not p.paused:
                        continue
                    if self.resume_fn(p):
                        p.paused = False
                        released.append(name)
                self._paused = []
            return {"ok": True, "released": released}

        self._pending_release = release
        return {"ok": True, "cooldown_s": self.cooldown_s,
                "release_at": self._last_release_at}

    # poll/notify from the event loop
    def tick(self, now: Optional[float] = None) -> Dict[str, Any]:
        """Fire pending release when cooldown has elapsed."""
        pending = getattr(self, "_pending_release", None)
        if pending is None:
            return {"ok": True, "released": []}
        if now is None:
            now = time.monotonic()
        if now >= getattr(self, "_last_release_at", 0):
            self._pending_release = None
            return pending()
        return {"ok": True, "released": [], "cooldown_remaining_s":
                round(self._last_release_at - now, 2)}

    def release_now(self) -> Dict[str, Any]:
        """PanicStop hook: release everything immediately (no cooldown)."""
        pending = getattr(self, "_pending_release", None)
        self._pending_release = None
        if pending is not None:
            return pending()
        with self._lock:
            for name, proc in self.processes.items():
                if proc.paused and proc.kind == "background":
                    if self.resume_fn(proc):
                        proc.paused = False
        self.inference_active = False
        return {"ok": True, "released_now": True}

    # ------------------------------------------------------------------
    def snapshot(self) -> Dict[str, Any]:
        with self._lock:
            return {"inference_active": self.inference_active,
                    "protected": sorted(n for n, p in self.processes.items()
                                        if p.kind == "protected"),
                    "critical": sorted(n for n, p in self.processes.items()
                                       if p.kind == "critical"),
                    "backgrounds": [p.as_dict() for p in self.processes.values()
                                    if p.kind == "background"],
                    "cooldown_s": self.cooldown_s}
