"""LiveFlow OS - audio/speech_status.py

Mic/speech state machine (Phase 2b, item 4).

States: IDLE -> LISTENING -> PROCESSING -> SPEAKING -> IDLE
Cancellations: LISTENING/PROCESSING/SPEAKING -> CANCELLED (bail-out).
Additional legal edges per spec: IDLE -> LISTENING, SPEAKING -> IDLE,
CANCELLED -> LISTENING (re-arm the mic after a cancelled attempt).

The UI requirement is a status redraw within <= 100 ms of a state change.
Enforcement: transitions are purely in-memory; transition() returns
immediately (no I/O, no sleeps) so the caller can repaint in the same
tick. The transition record keeps a monotonic timestamp so a UI can verify
it painted within budget.

Invalid transitions raise ValueError including the current state.
Thread-safe via a plain lock.
"""

from __future__ import annotations
import inspect
import threading
import time
from typing import Dict, List, Optional, Tuple

IDLE = "idle"
LISTENING = "listening"
PROCESSING = "processing"
SPEAKING = "speaking"
CANCELLED = "cancelled"

STATES = (IDLE, LISTENING, PROCESSING, SPEAKING, CANCELLED)

# Legal directed edges of the state graph
TRANSITIONS: Dict[str, Tuple[str, ...]] = {
    IDLE: (LISTENING,),
    LISTENING: (PROCESSING, CANCELLED, IDLE),
    PROCESSING: (SPEAKING, CANCELLED, LISTENING),
    SPEAKING: (IDLE, CANCELLED),
    CANCELLED: (IDLE, LISTENING),
}

# UI repaint budget per ptompt.md §2b ("Sichtwechsel <= 100 ms")
TRANSITION_BUDGET_MS = 100


class SpeechStatusMachine:
    """Thread-safe speech-pipeline state machine with event log."""

    def __init__(self, initial_state: str = IDLE) -> None:
        if initial_state not in STATES:
            raise ValueError(f"unknown state '{initial_state}', expected one of {STATES}")
        self._lock = threading.Lock()
        self._state = initial_state
        self._events: List[Dict[str, object]] = []
        self._last_transition_ms: Optional[float] = None

    # ------------------------------------------------------------------
    def transition(self, new_state: str,
                   reason: Optional[str] = None) -> Dict[str, object]:
        """Validate and apply one transition; returns the event record.

        Raises ValueError (with current state info) on unknown states or
        illegal edges. Returns immediately - the caller paints the UI in
        the same tick; the 100 ms budget is documented, not slept on.
        """
        if new_state not in STATES:
            raise ValueError(f"unknown state '{new_state}', expected one of {STATES}")
        with self._lock:
            current = self._state
            if new_state not in TRANSITIONS[current]:
                raise ValueError(
                    f"illegal transition {current} -> {new_state}; "
                    f"allowed from '{current}': {TRANSITIONS[current]}")
            # monotonic clock: immune to wall-clock jumps; no I/O here
            stamp = time.monotonic_ns() / 1e6
            if self._last_transition_ms is not None:
                delta_ms = stamp - self._last_transition_ms
                if delta_ms < 0:
                    # defensive: monotonic clock must never go backwards
                    raise RuntimeError("monotonic clock regression detected")
            else:
                delta_ms = None
            self._last_transition_ms = stamp
            self._state = new_state
            event = {
                "from": current,
                "to": new_state,
                "stamp_ms": stamp,
                "delta_ms": delta_ms,
                "reason": reason,
            }
            self._events.append(event)
            return event

    # Convenience: does this edge exist WITHOUT applying it?
    def can_transition(self, new_state: str) -> bool:
        with self._lock:
            return new_state in TRANSITIONS[self._state]

    def is_active(self) -> bool:
        """True while speech pipeline owns the mic/speaker (not idle/cancelled)."""
        with self._lock:
            return self._state in (LISTENING, PROCESSING, SPEAKING)

    @property
    def state(self) -> str:
        with self._lock:
            return self._state

    @property
    def events(self) -> List[Dict[str, object]]:
        with self._lock:
            return list(self._events)

    def clear_events(self) -> None:
        with self._lock:
            self._events.clear()

    # Diagnostics for the Phase-2b diagnostics view
    def as_row(self) -> Dict[str, object]:
        with self._lock:
            return {"speech_state": self._state,
                    "transitions": len(self._events),
                    "repaint_budget_ms": TRANSITION_BUDGET_MS}
