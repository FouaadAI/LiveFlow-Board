"""Policy gate for tool parameters (plan SS7.4, fail-closed).

Two independent checks run before any tool handler executes:

1. Shape: the parameters must validate against the tool's declared
   input schema (jsonschema_lite).
2. Paths: every parameter the schema marks as "format": "path" must
   resolve inside one of the tool's `allowed_roots`. An empty root
   list denies every path (fail-closed, deliberately stricter than
   the OpenJarvis pattern where unset roots meant "anywhere").
   Sensitive locations (credential stores, key material, secret
   files) are denied even inside an allowed root - a root grant is
   for user content, never for secrets.
"""

from __future__ import annotations

from pathlib import Path

from .jsonschema_lite import validate
from .registry import ToolEntry

#: Path components that are never tool-accessible, root grant or not.
SENSITIVE_COMPONENTS = frozenset({
    ".ssh", ".aws", ".gnupg", ".azure", ".config",
})
SENSITIVE_NAMES = frozenset({
    ".env", "credentials", "credentials.json", "id_rsa", "id_ed25519",
    "id_ecdsa", "id_dsa", ".netrc", "secrets.json", "secrets",
})
SENSITIVE_SUFFIXES = (".pem", ".key", ".p12", ".pfx", ".kdbx")


class PolicyDenied(Exception):
    """Raised when the policy gate rejects an invocation."""


def check_params(entry: ToolEntry, params: object) -> dict:
    """Validate the parameter shape; returns the params dict."""
    if not isinstance(params, dict):
        raise PolicyDenied("tool params must be a JSON object")
    problems = validate(params, entry.input_schema)
    if problems:
        raise PolicyDenied("invalid params: " + "; ".join(problems))
    return params


def _is_sensitive(path: Path) -> bool:
    for part in path.parts:
        lowered = part.lower()
        if lowered in SENSITIVE_COMPONENTS or lowered in SENSITIVE_NAMES:
            return True
        if lowered.endswith(SENSITIVE_SUFFIXES):
            return True
        if lowered.startswith(".env."):
            return True
    return False


def check_paths(entry: ToolEntry, params: dict) -> dict[str, Path]:
    """Resolve and authorise every path parameter of an invocation.

    Returns {param_name: resolved_path} for the handler. Raises
    PolicyDenied on the first violation; handlers therefore never
    see an unauthorised path.
    """
    resolved: dict[str, Path] = {}
    roots = [Path(root).resolve() for root in entry.allowed_roots]
    for name in entry.path_param_names():
        if name not in params:
            continue
        raw = params[name]
        if not isinstance(raw, str) or not raw.strip():
            raise PolicyDenied(f"param {name!r} must be a non-empty path")
        candidate = Path(raw).expanduser().resolve()
        if _is_sensitive(candidate):
            raise PolicyDenied(
                f"path for {name!r} is a sensitive location and is "
                "never accessible to tools"
            )
        if not roots:
            raise PolicyDenied(
                f"tool {entry.name!r} has no allowed_roots configured; "
                "file access is denied (fail-closed)"
            )
        if not any(candidate == root or root in candidate.parents
                   for root in roots):
            raise PolicyDenied(
                f"path for {name!r} is outside the tool's allowed_roots"
            )
        resolved[name] = candidate
    return resolved
