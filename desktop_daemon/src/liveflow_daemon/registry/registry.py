"""Tool registry (plan SS7.4): the catalogue of everything the daemon
may do on the user's machine, each entry classified and validated
against contracts/tool_registry_entry.schema.json.

Design rules (plan SS7.4 + SS8.1, OpenJarvis registry/policy pattern
re-implemented cleanly, Mark-XXXIX patterns only):

- Every entry carries a risk classification: `read_only` tools run
  directly, `side_effect_confirm` tools run only after an app-side
  confirmation (executor + confirmations.py), `blocked` tools are
  registered WITHOUT a handler so a request for them is visible and
  auditable instead of hallucinated away - they can never execute.
- File access is fail-closed: a tool whose input schema marks a
  parameter with "format": "path" may only touch paths inside its
  entry's `allowed_roots`; an empty root list denies every path.
- An entry is validated against the canonical entry schema at
  registration time; a malformed entry raises and never lands in
  the registry.
"""

from __future__ import annotations

import json
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable

from .jsonschema_lite import validate

CONTRACTS_DIR = Path(__file__).resolve().parents[3] / "contracts"
ENTRY_SCHEMA_PATH = CONTRACTS_DIR / "tool_registry_entry.schema.json"

RISK_READ_ONLY = "read_only"
RISK_CONFIRM = "side_effect_confirm"
RISK_BLOCKED = "blocked"
RISK_LEVELS = (RISK_READ_ONLY, RISK_CONFIRM, RISK_BLOCKED)

#: Handler signature: (params, context) -> JSON-serialisable result.
#: The context carries the dry-run flag and the resolved allowed roots.
ToolHandler = Callable[[dict, "ToolContext"], dict]


@dataclass(frozen=True)
class ToolContext:
    dry_run: bool
    allowed_roots: tuple[Path, ...]
    #: Policy-resolved absolute paths for the entry's path params;
    #: handlers use these instead of re-resolving raw params.
    paths: dict[str, Path]
    #: Window backend for the window tools (None for other tools).
    window_backend: object | None = None


@dataclass(frozen=True)
class ToolEntry:
    name: str
    version: int
    description: str
    input_schema: dict
    risk_level: str
    dry_run_supported: bool
    timeout_ms: int
    allowed_roots: tuple[str, ...]
    implementation_entry: str
    handler: ToolHandler | None = field(default=None, repr=False)
    network: str = "none"
    audit: bool = True

    def __post_init__(self) -> None:
        problems = validate(self.to_wire(), _entry_schema())
        if problems:
            raise ValueError(
                f"invalid tool registry entry {self.name!r}: "
                + "; ".join(problems)
            )
        if self.risk_level == RISK_BLOCKED and self.handler is not None:
            raise ValueError(
                f"blocked tool {self.name!r} must not carry a handler"
            )
        if self.risk_level != RISK_BLOCKED and self.handler is None:
            raise ValueError(
                f"tool {self.name!r} ({self.risk_level}) needs a handler"
            )

    def to_wire(self) -> dict:
        """The entry exactly as contracts/tool_registry_entry.schema.json
        describes it (this is what GET /v1/tools returns per tool)."""
        return {
            "name": self.name,
            "version": self.version,
            "description": self.description,
            "input_schema": self.input_schema,
            "risk_level": self.risk_level,
            "dry_run_supported": self.dry_run_supported,
            "timeout_ms": self.timeout_ms,
            "allowed_roots": list(self.allowed_roots),
            "network": self.network,
            "implementation": {
                "kind": "in_process",
                "entry": self.implementation_entry,
            },
            "audit": self.audit,
        }

    def path_param_names(self) -> list[str]:
        """Input properties declared as filesystem paths.

        Path parameters are marked with "format": "path" in the
        input schema; the policy gate (policy.py) enforces
        allowed_roots + the sensitive-path block on exactly these.
        """
        properties = self.input_schema.get("properties", {})
        return [
            name for name, spec in properties.items()
            if isinstance(spec, dict) and spec.get("format") == "path"
        ]


_ENTRY_SCHEMA_CACHE: dict | None = None


def _entry_schema() -> dict:
    global _ENTRY_SCHEMA_CACHE
    if _ENTRY_SCHEMA_CACHE is None:
        _ENTRY_SCHEMA_CACHE = json.loads(
            ENTRY_SCHEMA_PATH.read_text(encoding="utf-8")
        )
    return _ENTRY_SCHEMA_CACHE


class ToolRegistry:
    """Name -> entry catalogue. Registration is explicit (no import
    side effects), so the daemon's tool surface is exactly what
    main.py wires up - nothing registers itself behind its back."""

    def __init__(self) -> None:
        self._entries: dict[str, ToolEntry] = {}

    def register(self, entry: ToolEntry) -> ToolEntry:
        if entry.name in self._entries:
            raise ValueError(f"duplicate tool registration: {entry.name}")
        self._entries[entry.name] = entry
        return entry

    def get(self, name: str) -> ToolEntry | None:
        return self._entries.get(name)

    def names(self) -> list[str]:
        return sorted(self._entries)

    def entries(self) -> list[ToolEntry]:
        return [self._entries[name] for name in self.names()]

    def __len__(self) -> int:
        return len(self._entries)
