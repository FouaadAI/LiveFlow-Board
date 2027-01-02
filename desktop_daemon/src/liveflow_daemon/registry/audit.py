"""Audit log for tool activity (plan SS8.1: audit from day one).

Append-only JSONL in the daemon runtime directory. Every invocation
- executed, denied, blocked, timed out or left unconfirmed - leaves
exactly one record per state transition, so the policy gate is
checkable instead of merely claimed. Records carry the tool name,
the action, the outcome and a SHA-256 hash of the canonical
parameters - never the parameter values themselves, so file
contents or window titles from a call can never leak into the log.
"""

from __future__ import annotations

import hashlib
import json
import threading
from pathlib import Path

from ..runtime.events import utc_now_iso

AUDIT_FILE_NAME = "tools_audit.jsonl"


def params_hash(params: dict) -> str:
    canonical = json.dumps(params, sort_keys=True, ensure_ascii=False,
                           separators=(",", ":"))
    return hashlib.sha256(canonical.encode("utf-8")).hexdigest()


class AuditLog:
    def __init__(self, path: Path):
        self._path = path
        self._lock = threading.Lock()

    @property
    def path(self) -> Path:
        return self._path

    def record(self, *, tool: str, action: str, outcome: str,
               params: dict | None = None,
               confirmation_id: str | None = None,
               duration_ms: float | None = None) -> dict:
        entry = {
            "ts": utc_now_iso(),
            "tool": tool,
            "action": action,
            "outcome": outcome,
            "params_sha256": params_hash(params or {}),
        }
        if confirmation_id is not None:
            entry["confirmation_id"] = confirmation_id
        if duration_ms is not None:
            entry["duration_ms"] = round(duration_ms, 3)
        line = json.dumps(entry, ensure_ascii=False)
        with self._lock:
            self._path.parent.mkdir(parents=True, exist_ok=True)
            with self._path.open("a", encoding="utf-8") as handle:
                handle.write(line + "\n")
        return entry

    def recent(self, limit: int = 50) -> list[dict]:
        """The newest `limit` records, oldest first."""
        limit = max(1, min(limit, 500))
        with self._lock:
            if not self._path.exists():
                return []
            lines = self._path.read_text(encoding="utf-8").splitlines()
        records: list[dict] = []
        for line in lines[-limit:]:
            try:
                decoded = json.loads(line)
            except ValueError:
                continue  # a torn final line must not break the view
            if isinstance(decoded, dict):
                records.append(decoded)
        return records
