"""LiveFlow OS - modules/panic_stop.py

Global kill-switch ("Alles stoppen", Phase 2b item 2).

One central PanicStop instance owns every stoppable runtime component
(media player, TTS engine, timers, ...). Pressing the UI kill-switch runs
stop_all(): every registered stop callable is invoked once, failures are
collected per component and never abort the sweep.

Idempotency contract: a component is stopped at most once per stop-cycle.
A second stop_all() with no fresh registrations performs no calls and
returns an empty report. reset/clear re-arm the cycle for tests.
"""

from __future__ import annotations
import threading
from typing import Any, Callable, Dict, List, Optional

# Canonical component names used by the convenience wrappers
MEDIA_PLAYER = "media_player"
TTS = "tts"
TIMERS = "timers"


class PanicStop:
    """Registry + runner for named stoppable components (thread-safe)."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        # name -> {"fn": callable, "pending": bool}
        self._components: Dict[str, Dict[str, Any]] = {}
        self._last_report: Optional[Dict[str, Any]] = None

    # ------------------------------------------------------------------
    # registration
    # ------------------------------------------------------------------
    def register(self, name: str, stop_callable: Callable[[], Any]) -> None:
        """Register a stop callable under `name`.

        Re-registering an existing name replaces its callable. The new
        callable is again pending (a later stop_all() will invoke it).
        """
        if not isinstance(name, str) or not name.strip():
            raise ValueError("component name must be a non-empty string")
        if not callable(stop_callable):
            raise TypeError(f"component '{name}' must register a callable, "
                            f"got {type(stop_callable).__name__}")
        with self._lock:
            self._components[name] = {"fn": stop_callable, "pending": True}

    def register_media_player(self, stop_callable: Callable[[], Any]) -> None:
        self.register(MEDIA_PLAYER, stop_callable)

    def register_tts(self, stop_callable: Callable[[], Any]) -> None:
        self.register(TTS, stop_callable)

    def register_timers(self, stop_callable: Callable[[], Any]) -> None:
        self.register(TIMERS, stop_callable)

    def unregister(self, name: str) -> bool:
        with self._lock:
            return self._components.pop(name, None) is not None

    def clear(self) -> None:
        """Forget all components and the last report (re-arms everything)."""
        with self._lock:
            self._components.clear()
            self._last_report = None

    def reset_cycle(self) -> None:
        """Mark every registered component pending again (test helper)."""
        with self._lock:
            for comp in self._components.values():
                comp["pending"] = True

    def is_registered(self, name: str) -> bool:
        with self._lock:
            return name in self._components

    @property
    def names(self) -> List[str]:
        with self._lock:
            return sorted(self._components)

    # ------------------------------------------------------------------
    # kill-switch
    # ------------------------------------------------------------------
    def stop_all(self) -> Dict[str, Any]:
        """Run every pending stop callable and return a report dict.

        Report: {'stopped': [names ok], 'failed': [names errored],
                 'errors': {name: message}}
        Idempotent: components stopped in an earlier call are not invoked
        again; a second call with nothing new registered returns empty lists.
        """
        stopped: List[str] = []
        failed: List[str] = []
        errors: Dict[str, str] = {}

        with self._lock:
            pending = {n: c for n, c in self._components.items() if c["pending"]}
            if not pending:
                report = {"stopped": stopped, "failed": failed, "errors": errors}
                self._last_report = report
                return report

        for name, comp in pending.items():
            fn = comp["fn"]
            try:
                fn()
            except Exception as exc:  # noqa: BLE001 - kill-switch must survive any failure
                failed.append(name)
                errors[name] = f"{type(exc).__name__}: {exc}"
            else:
                stopped.append(name)

        with self._lock:
            for name, comp in pending.items():
                if name not in failed:
                    self._components[name]["pending"] = False
                else:
                    # failed component stays pending: next stop_all() retries it
                    self._components[name]["pending"] = True
            report = {
                "stopped": sorted(stopped),
                "failed": sorted(failed),
                "errors": errors,
            }
            self._last_report = report
        return report

    @property
    def last_report(self) -> Optional[Dict[str, Any]]:
        with self._lock:
            return dict(self._last_report) if self._last_report else None
