"""Pending confirmations for side_effect_confirm tools (plan SS5.3 /
SS8.1: Mark-XXXIX's 60-second pending-manager pattern, re-written).

A confirmation is asynchronous state, never a blocked worker: the
executor creates one, the app shows its card, and the decision comes
back over REST. Expiry is the default decision - a confirmation that
is not explicitly approved within CONFIRMATION_TTL_S seconds can
never execute anything, whether it is decided late, decided twice or
simply forgotten. Decisions are single-use.
"""

from __future__ import annotations

import threading
import time
import uuid
from dataclasses import dataclass, field

from ..runtime.events import utc_now_iso

#: Fouaad's D3: the confirmation flow runs on a 60-second clock;
#: running out of time IS a denial.
CONFIRMATION_TTL_S = 60.0

STATUS_PENDING = "pending"
STATUS_APPROVED = "approved"
STATUS_DENIED = "denied"
STATUS_EXPIRED = "expired"
STATUS_CANCELLED = "cancelled"
STATUS_EXECUTED = "executed"


@dataclass
class Confirmation:
    id: str
    tool: str
    risk_level: str
    params: dict
    created_at: str
    created_monotonic: float
    expires_at: str
    expires_monotonic: float
    status: str = STATUS_PENDING
    decided_at: str | None = None

    def view(self) -> dict:
        return {
            "id": self.id,
            "tool": self.tool,
            "risk_level": self.risk_level,
            "params": self.params,
            "created_at": self.created_at,
            "expires_at": self.expires_at,
            "status": self.status,
        }

    def seconds_remaining(self, now: float | None = None) -> float:
        now = time.monotonic() if now is None else now
        return max(0.0, self.expires_monotonic - now)


@dataclass
class ConfirmationStore:
    ttl_s: float = CONFIRMATION_TTL_S
    _items: dict[str, Confirmation] = field(default_factory=dict)
    _lock: threading.Lock = field(default_factory=threading.Lock)

    def create(self, *, tool: str, risk_level: str, params: dict) -> Confirmation:
        now = time.monotonic()
        from datetime import datetime, timedelta, timezone
        created = datetime.now(timezone.utc)
        confirmation = Confirmation(
            id=uuid.uuid4().hex,
            tool=tool,
            risk_level=risk_level,
            params=params,
            created_at=utc_now_iso(),
            created_monotonic=now,
            expires_at=(created + timedelta(seconds=self.ttl_s))
            .isoformat(timespec="milliseconds"),
            expires_monotonic=now + self.ttl_s,
        )
        with self._lock:
            self._items[confirmation.id] = confirmation
        return confirmation

    def _expire_if_needed(self, confirmation: Confirmation) -> None:
        if confirmation.status == STATUS_PENDING and \
                confirmation.seconds_remaining() <= 0.0:
            confirmation.status = STATUS_EXPIRED
            confirmation.decided_at = utc_now_iso()

    def get(self, confirmation_id: str) -> Confirmation | None:
        with self._lock:
            confirmation = self._items.get(confirmation_id)
            if confirmation is not None:
                self._expire_if_needed(confirmation)
            return confirmation

    def decide(self, confirmation_id: str, approve: bool) -> Confirmation | None:
        """Record the single decision; None = unknown id. A decision
        on an already-decided or expired confirmation changes nothing
        and simply returns the stored state."""
        with self._lock:
            confirmation = self._items.get(confirmation_id)
            if confirmation is None:
                return None
            self._expire_if_needed(confirmation)
            if confirmation.status == STATUS_PENDING:
                confirmation.status = (
                    STATUS_APPROVED if approve else STATUS_DENIED
                )
                confirmation.decided_at = utc_now_iso()
            return confirmation

    def mark_executed(self, confirmation_id: str) -> None:
        with self._lock:
            confirmation = self._items.get(confirmation_id)
            if confirmation is not None and \
                    confirmation.status == STATUS_APPROVED:
                confirmation.status = STATUS_EXECUTED

    def pending(self) -> list[Confirmation]:
        with self._lock:
            for confirmation in self._items.values():
                self._expire_if_needed(confirmation)
            return [c for c in self._items.values()
                    if c.status == STATUS_PENDING]

    def cancel_all(self) -> list[Confirmation]:
        """PanicStop: every pending confirmation dies immediately."""
        with self._lock:
            cancelled = []
            for confirmation in self._items.values():
                self._expire_if_needed(confirmation)
                if confirmation.status == STATUS_PENDING:
                    confirmation.status = STATUS_CANCELLED
                    confirmation.decided_at = utc_now_iso()
                    cancelled.append(confirmation)
            return cancelled
