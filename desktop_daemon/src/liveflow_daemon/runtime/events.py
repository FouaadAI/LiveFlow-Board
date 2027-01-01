"""The domain-tagged event envelope shared by daemon and app.

Every event the daemon emits (WebSocket streams from Phase 2 on, and
the supervisor's own lifecycle events on the app side) uses this
envelope: {type, domain, ts, payload}. The canonical contract is
contracts/event_envelope.schema.json; this module is the daemon-side
constructor/validator and must stay in lock-step with it (the contract
tests check both directions).
"""

from __future__ import annotations

import re
from datetime import datetime, timezone

#: One tag per LiveFlow domain (Fouaad's GO, 2027-01-01): every domain
#: has its own boundaries/queues and carries its tag in events.
#: "system" is the daemon/supervisor lifecycle domain itself.
DOMAINS: tuple[str, ...] = (
    "quran",
    "health",
    "kids",
    "notes",
    "calendar",
    "live_show",
    "vision",
    "tools",
    "system",
)

_TYPE_RE = re.compile(r"^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+$")


def utc_now_iso() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")


def make_event(event_type: str, domain: str, payload: dict | None = None) -> dict:
    """Build a validated envelope; raises ValueError on contract breaks."""
    errors = validate_event_parts(event_type, domain, payload or {})
    if errors:
        raise ValueError("; ".join(errors))
    return {
        "type": event_type,
        "domain": domain,
        "ts": utc_now_iso(),
        "payload": payload or {},
    }


def validate_event_parts(event_type: object, domain: object, payload: object) -> list[str]:
    errors: list[str] = []
    if not isinstance(event_type, str) or not _TYPE_RE.match(event_type):
        errors.append(f"type must be a dotted lowercase identifier, got {event_type!r}")
    if domain not in DOMAINS:
        errors.append(f"domain must be one of {DOMAINS}, got {domain!r}")
    if not isinstance(payload, dict):
        errors.append(f"payload must be an object, got {type(payload).__name__}")
    return errors


def validate_event(event: object) -> list[str]:
    """Validate a full envelope dict; returns a list of problems ([] = ok)."""
    if not isinstance(event, dict):
        return [f"event must be an object, got {type(event).__name__}"]
    errors: list[str] = []
    for key in ("type", "domain", "ts", "payload"):
        if key not in event:
            errors.append(f"missing required field: {key}")
    extra = set(event) - {"type", "domain", "ts", "payload"}
    if extra:
        errors.append(f"unexpected fields: {sorted(extra)}")
    if not errors or "type" in event:
        errors += validate_event_parts(
            event.get("type"), event.get("domain"), event.get("payload", {})
        )
    ts = event.get("ts")
    if not isinstance(ts, str) or not ts:
        errors.append(f"ts must be an ISO-8601 string, got {ts!r}")
    return errors
