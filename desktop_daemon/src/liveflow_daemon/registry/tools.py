"""The built-in tool set (plan SS7.4 start set, decision D3 scope).

Active in Phase 3:
- read_only: system_info, calculator, window_list, dir_list, file_read
- side_effect_confirm: window_focus - the ONLY confirm tool D3
  activates; app_launch / file_write / volume_set stay unregistered
  until the Phase-3 audit has been reviewed (plan SS8.3 D3).
- blocked: shell_exec, code_exec - registered without handlers so a
  request for them is rejected visibly and counted in the audit log
  instead of being silently impossible.

Everything is stdlib-only. File tools read their roots from the
service configuration (env LIVEFLOW_DAEMON_TOOL_ROOTS); with no
roots configured the policy gate denies every path (fail-closed).
"""

from __future__ import annotations

import ast
import os
import platform
import sys
from pathlib import Path

from .registry import (
    RISK_BLOCKED,
    RISK_CONFIRM,
    RISK_READ_ONLY,
    ToolContext,
    ToolEntry,
    ToolRegistry,
)
from .windows_backend import WindowBackend, WindowBackendUnavailable

MAX_FILE_READ_BYTES = 1_000_000
MAX_DIR_ENTRIES = 500
MAX_EXPRESSION_CHARS = 200


class ToolError(Exception):
    """A tool-level failure with a stable machine-readable code."""

    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code
        self.message = message


# -- system_info ------------------------------------------------------------


def _total_ram_bytes() -> int | None:
    try:
        if sys.platform == "win32":
            import ctypes

            class _MemoryStatus(ctypes.Structure):
                _fields_ = [
                    ("length", ctypes.c_ulong),
                    ("memory_load", ctypes.c_ulong),
                    ("total_phys", ctypes.c_ulonglong),
                    ("avail_phys", ctypes.c_ulonglong),
                    ("total_page_file", ctypes.c_ulonglong),
                    ("avail_page_file", ctypes.c_ulonglong),
                    ("total_virtual", ctypes.c_ulonglong),
                    ("avail_virtual", ctypes.c_ulonglong),
                    ("avail_extended_virtual", ctypes.c_ulonglong),
                ]

            status = _MemoryStatus()
            status.length = ctypes.sizeof(_MemoryStatus)
            if ctypes.windll.kernel32.GlobalMemoryStatusEx(  # type: ignore[attr-defined]
                    ctypes.byref(status)):
                return int(status.total_phys)
            return None
        return os.sysconf("SC_PAGE_SIZE") * os.sysconf("SC_PHYS_PAGES")
    except (ValueError, OSError, AttributeError):
        return None


def _system_info(params: dict, ctx: ToolContext) -> dict:
    return {
        "os": platform.system(),
        "os_release": platform.release(),
        "os_version": platform.version(),
        "architecture": platform.machine(),
        "hostname": platform.node(),
        "cpu_count": os.cpu_count(),
        "ram_bytes": _total_ram_bytes(),
        "python": platform.python_version(),
    }


# -- calculator (AST evaluator, OpenJarvis pattern) --------------------------


_BIN_OPS = {
    ast.Add: lambda a, b: a + b,
    ast.Sub: lambda a, b: a - b,
    ast.Mult: lambda a, b: a * b,
    ast.Div: lambda a, b: a / b,
    ast.FloorDiv: lambda a, b: a // b,
    ast.Mod: lambda a, b: a % b,
    ast.Pow: lambda a, b: a ** b,
}
_UNARY_OPS = {
    ast.UAdd: lambda a: +a,
    ast.USub: lambda a: -a,
}


def _eval_node(node: ast.AST) -> float:
    if isinstance(node, ast.Expression):
        return _eval_node(node.body)
    if isinstance(node, ast.Constant):
        if isinstance(node.value, bool) or \
                not isinstance(node.value, (int, float)):
            raise ToolError("bad_expression",
                            "only numeric constants are allowed")
        return node.value
    if isinstance(node, ast.BinOp) and type(node.op) in _BIN_OPS:
        left = _eval_node(node.left)
        right = _eval_node(node.right)
        if isinstance(node.op, ast.Pow) and abs(right) > 1000:
            raise ToolError("bad_expression",
                            "exponent magnitude is capped at 1000")
        try:
            return _BIN_OPS[type(node.op)](left, right)
        except ZeroDivisionError:
            raise ToolError("division_by_zero", "division by zero") from None
        except OverflowError:
            raise ToolError("bad_expression", "result overflows") from None
    if isinstance(node, ast.UnaryOp) and type(node.op) in _UNARY_OPS:
        return _UNARY_OPS[type(node.op)](_eval_node(node.operand))
    raise ToolError(
        "bad_expression",
        f"expression element not allowed: {type(node).__name__}",
    )


def _calculator(params: dict, ctx: ToolContext) -> dict:
    expression = params["expression"]
    try:
        tree = ast.parse(expression, mode="eval")
    except SyntaxError as error:
        raise ToolError("bad_expression",
                        f"cannot parse expression: {error.msg}") from None
    value = _eval_node(tree)
    return {"expression": expression, "value": value}


# -- window tools -------------------------------------------------------------


def _backend(ctx: ToolContext) -> WindowBackend:
    backend = ctx.window_backend
    if backend is None or not getattr(backend, "available", False):
        reason = getattr(backend, "unavailable_reason", None) or \
            "window backend unavailable"
        raise ToolError("tool_unavailable", reason)
    return backend  # type: ignore[return-value]


def _window_list(params: dict, ctx: ToolContext) -> dict:
    try:
        windows = _backend(ctx).list_windows()
    except WindowBackendUnavailable as error:
        raise ToolError("tool_unavailable", str(error)) from None
    return {"windows": windows, "count": len(windows)}


def _window_focus(params: dict, ctx: ToolContext) -> dict:
    backend = _backend(ctx)
    try:
        windows = backend.list_windows()
    except WindowBackendUnavailable as error:
        raise ToolError("tool_unavailable", str(error)) from None
    hwnd_param = params.get("hwnd")
    title_param = params.get("title")
    if (hwnd_param is None) == (title_param is None):
        raise ToolError(
            "bad_params",
            "pass exactly one of 'hwnd' or 'title'",
        )
    if hwnd_param is not None:
        matches = [w for w in windows if w["hwnd"] == hwnd_param]
    else:
        needle = str(title_param).casefold()
        matches = [w for w in windows
                   if needle in str(w["title"]).casefold()]
    if not matches:
        raise ToolError("window_not_found",
                        "no visible window matches the request")
    target = matches[0]
    try:
        focused = backend.focus_window(int(target["hwnd"]))
    except WindowBackendUnavailable as error:
        raise ToolError("tool_unavailable", str(error)) from None
    if not focused:
        raise ToolError(
            "focus_refused",
            "the operating system refused to foreground the window",
        )
    return {
        "focused": True,
        "hwnd": target["hwnd"],
        "title": target["title"],
        "matches": len(matches),
    }


# -- file tools ---------------------------------------------------------------


def _dir_list(params: dict, ctx: ToolContext) -> dict:
    path = ctx.paths["path"]
    if not path.exists():
        raise ToolError("path_not_found", f"no such path: {path}")
    if not path.is_dir():
        raise ToolError("not_a_directory", f"not a directory: {path}")
    entries = []
    for child in sorted(path.iterdir(), key=lambda p: p.name.casefold()):
        if len(entries) >= MAX_DIR_ENTRIES:
            break
        if child.is_dir():
            kind, size = "dir", None
        elif child.is_file():
            kind = "file"
            try:
                size = child.stat().st_size
            except OSError:
                size = None
        else:
            kind, size = "other", None
        entries.append({"name": child.name, "kind": kind, "size": size})
    total = sum(1 for _ in path.iterdir())
    return {
        "path": str(path),
        "entries": entries,
        "truncated": total > len(entries),
    }


def _file_read(params: dict, ctx: ToolContext) -> dict:
    path = ctx.paths["path"]
    if not path.exists():
        raise ToolError("path_not_found", f"no such path: {path}")
    if not path.is_file():
        raise ToolError("not_a_file", f"not a regular file: {path}")
    max_bytes = int(params.get("max_bytes", 65536))
    size = path.stat().st_size
    with path.open("rb") as handle:
        raw = handle.read(max_bytes + 1)
    truncated = len(raw) > max_bytes
    raw = raw[:max_bytes]
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        raise ToolError(
            "not_text",
            "file is not valid UTF-8 text; file_read only returns text",
        ) from None
    return {
        "path": str(path),
        "content": text,
        "size_bytes": size,
        "truncated": truncated or size > max_bytes,
    }


# -- registry assembly ----------------------------------------------------------

_NO_PARAMS_SCHEMA = {
    "type": "object",
    "properties": {},
    "additionalProperties": False,
}


def build_registry(allowed_roots: tuple[str, ...]) -> ToolRegistry:
    """The Phase-3 tool surface. `allowed_roots` is baked into the
    file tools' entries (the SS7.4 entry carries its own roots); an
    empty tuple leaves the entries registered but path-denied."""
    registry = ToolRegistry()
    roots = tuple(allowed_roots)

    registry.register(ToolEntry(
        name="system_info",
        version=1,
        description="Operating system, CPU count, RAM and Python "
                    "version of this machine.",
        input_schema=_NO_PARAMS_SCHEMA,
        risk_level=RISK_READ_ONLY,
        dry_run_supported=True,
        timeout_ms=2000,
        allowed_roots=(),
        implementation_entry="liveflow_daemon.registry.tools:_system_info",
        handler=_system_info,
    ))
    registry.register(ToolEntry(
        name="calculator",
        version=1,
        description="Evaluate an arithmetic expression (+ - * / // % **, "
                    "parentheses, unary minus) with an AST evaluator; "
                    "no names, calls or attributes are allowed.",
        input_schema={
            "type": "object",
            "properties": {
                "expression": {
                    "type": "string",
                    "minLength": 1,
                    "maxLength": MAX_EXPRESSION_CHARS,
                },
            },
            "required": ["expression"],
            "additionalProperties": False,
        },
        risk_level=RISK_READ_ONLY,
        dry_run_supported=True,
        timeout_ms=1000,
        allowed_roots=(),
        implementation_entry="liveflow_daemon.registry.tools:_calculator",
        handler=_calculator,
    ))
    registry.register(ToolEntry(
        name="window_list",
        version=1,
        description="List visible windows with their titles (Windows "
                    "only; reports unavailable elsewhere).",
        input_schema=_NO_PARAMS_SCHEMA,
        risk_level=RISK_READ_ONLY,
        dry_run_supported=True,
        timeout_ms=2000,
        allowed_roots=(),
        implementation_entry="liveflow_daemon.registry.tools:_window_list",
        handler=_window_list,
    ))
    registry.register(ToolEntry(
        name="dir_list",
        version=1,
        description="List one directory inside the configured "
                    "allowed roots (names, kinds, file sizes).",
        input_schema={
            "type": "object",
            "properties": {
                "path": {"type": "string", "format": "path"},
            },
            "required": ["path"],
            "additionalProperties": False,
        },
        risk_level=RISK_READ_ONLY,
        dry_run_supported=True,
        timeout_ms=5000,
        allowed_roots=roots,
        implementation_entry="liveflow_daemon.registry.tools:_dir_list",
        handler=_dir_list,
    ))
    registry.register(ToolEntry(
        name="file_read",
        version=1,
        description="Read a UTF-8 text file inside the configured "
                    "allowed roots (at most 1 MB per call).",
        input_schema={
            "type": "object",
            "properties": {
                "path": {"type": "string", "format": "path"},
                "max_bytes": {
                    "type": "integer",
                    "minimum": 1,
                    "maximum": MAX_FILE_READ_BYTES,
                },
            },
            "required": ["path"],
            "additionalProperties": False,
        },
        risk_level=RISK_READ_ONLY,
        dry_run_supported=True,
        timeout_ms=5000,
        allowed_roots=roots,
        implementation_entry="liveflow_daemon.registry.tools:_file_read",
        handler=_file_read,
    ))
    registry.register(ToolEntry(
        name="window_focus",
        version=1,
        description="Bring one visible window to the foreground, "
                    "selected by exact hwnd or by a title substring. "
                    "Side effect: runs only after app-side "
                    "confirmation (60 s, decision D3).",
        input_schema={
            "type": "object",
            "properties": {
                "hwnd": {"type": "integer", "minimum": 1},
                "title": {"type": "string", "minLength": 1,
                          "maxLength": 300},
            },
            "additionalProperties": False,
        },
        risk_level=RISK_CONFIRM,
        dry_run_supported=False,
        timeout_ms=2000,
        allowed_roots=(),
        implementation_entry="liveflow_daemon.registry.tools:_window_focus",
        handler=_window_focus,
    ))
    registry.register(ToolEntry(
        name="shell_exec",
        version=1,
        description="BLOCKED: arbitrary shell execution is registered "
                    "only so requests for it are rejected visibly and "
                    "audited; it never runs (plan SS7.4).",
        input_schema={
            "type": "object",
            "properties": {
                "command": {"type": "string"},
            },
            "additionalProperties": True,
        },
        risk_level=RISK_BLOCKED,
        dry_run_supported=False,
        timeout_ms=1000,
        allowed_roots=(),
        implementation_entry="blocked:shell_exec",
        handler=None,
    ))
    registry.register(ToolEntry(
        name="code_exec",
        version=1,
        description="BLOCKED: executing generated code is registered "
                    "only so requests for it are rejected visibly and "
                    "audited; it never runs (plan SS7.4).",
        input_schema={
            "type": "object",
            "properties": {
                "code": {"type": "string"},
            },
            "additionalProperties": True,
        },
        risk_level=RISK_BLOCKED,
        dry_run_supported=False,
        timeout_ms=1000,
        allowed_roots=(),
        implementation_entry="blocked:code_exec",
        handler=None,
    ))
    return registry
