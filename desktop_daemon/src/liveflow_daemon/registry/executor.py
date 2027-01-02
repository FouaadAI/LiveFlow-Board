"""Tool executor + policy gate: the single path every tool call takes.

Flow (plan SS7.4 / SS9 Phase 3, OpenJarvis ToolExecutor pattern
re-implemented):

  invoke -> registry lookup -> blocked? -> param schema check ->
  path policy -> dry-run support check -> risk branch:
    read_only           -> run on the bounded worker pool with the
                           entry's timeout_ms
    side_effect_confirm -> create a pending confirmation (60 s),
                           publish confirmation.requested to the app
                           and return WITHOUT running anything; the
                           tool runs only when decide(approve)
                           arrives in time
    blocked             -> reject visibly, audit, never run

Nothing runs on the caller's (HTTP) thread: execution happens on a
bounded ThreadPoolExecutor (4 workers, at most 16 waiting); a full
queue answers `queue_full` instead of piling up. A timeout answers
`tool_timeout` - the worker thread itself cannot be killed in
Python, so a timed-out handler may finish in the background, but
its result is discarded and the timeout is what the audit shows.

PanicStop cancels every pending confirmation and drains the queue;
already-running handlers finish (threads cannot be killed), which
the panic result reports honestly as `running_at_panic`.
"""

from __future__ import annotations

import os
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from concurrent.futures import TimeoutError as FuturesTimeoutError
from pathlib import Path

from ..runtime.event_hub import EventHub
from .audit import AuditLog, AUDIT_FILE_NAME
from .confirmations import (
    STATUS_APPROVED,
    STATUS_CANCELLED,
    STATUS_DENIED,
    STATUS_EXECUTED,
    STATUS_EXPIRED,
    ConfirmationStore,
)
from .policy import PolicyDenied, check_params, check_paths
from .registry import (
    RISK_BLOCKED,
    RISK_CONFIRM,
    RISK_READ_ONLY,
    ToolContext,
    ToolEntry,
    ToolRegistry,
)
from .tools import ToolError, build_registry
from .windows_backend import WindowBackend, create_window_backend

ENV_TOOL_ROOTS = "LIVEFLOW_DAEMON_TOOL_ROOTS"

MAX_WORKERS = 4
MAX_PENDING = 16


def _error_result(tool: str, code: str, message: str,
                  dry_run: bool = False,
                  elapsed_ms: float = 0.0) -> dict:
    return {
        "tool": tool,
        "status": "error",
        "dry_run": dry_run,
        "result": None,
        "error": {"code": code, "message": message},
        "elapsed_ms": round(elapsed_ms, 3),
        "confirmation": None,
    }


class ToolService:
    def __init__(self, registry: ToolRegistry, audit: AuditLog,
                 confirmations: ConfirmationStore,
                 window_backend: WindowBackend,
                 hub: EventHub | None = None):
        self.registry = registry
        self.audit = audit
        self.confirmations = confirmations
        self.window_backend = window_backend
        self.hub = hub
        self._executor = ThreadPoolExecutor(
            max_workers=MAX_WORKERS, thread_name_prefix="tool-worker")
        self._inflight = 0
        self._inflight_lock = threading.Lock()

    # -- construction ---------------------------------------------------------

    @classmethod
    def from_env(cls, runtime_dir: Path, hub: EventHub | None = None,
                 env: dict[str, str] | None = None,
                 window_backend: WindowBackend | None = None
                 ) -> "ToolService":
        env = os.environ if env is None else env
        raw_roots = env.get(ENV_TOOL_ROOTS, "")
        roots = tuple(
            part for part in
            (piece.strip() for piece in raw_roots.split(os.pathsep))
            if part
        )
        return cls(
            registry=build_registry(roots),
            audit=AuditLog(runtime_dir / AUDIT_FILE_NAME),
            confirmations=ConfirmationStore(),
            window_backend=window_backend or create_window_backend(),
            hub=hub,
        )

    # -- views ------------------------------------------------------------------

    def list_tools(self) -> list[dict]:
        items = []
        for entry in self.registry.entries():
            available, reason = self._availability(entry)
            items.append({
                "entry": entry.to_wire(),
                "available": available,
                "unavailable_reason": reason,
            })
        return items

    def capability_names(self) -> list[str]:
        """Tools /v1/status may advertise: available read/confirm
        tools plus the blocked entries (they exist precisely so the
        model can see them and be refused)."""
        names = []
        for entry in self.registry.entries():
            available, _ = self._availability(entry)
            if available or entry.risk_level == RISK_BLOCKED:
                names.append(entry.name)
        return sorted(names)

    def _availability(self, entry: ToolEntry) -> tuple[bool, str | None]:
        if entry.name in ("window_list", "window_focus"):
            if not self.window_backend.available:
                return False, self.window_backend.unavailable_reason
        return True, None

    # -- invoke -------------------------------------------------------------------

    def invoke(self, name: str, params: object, *,
               dry_run: bool = False) -> dict:
        started = time.monotonic()
        entry = self.registry.get(name)
        if entry is None:
            self.audit.record(tool=name, action="invoke",
                              outcome="unknown_tool",
                              params=params if isinstance(params, dict)
                              else {})
            return _error_result(name, "unknown_tool",
                                 f"no tool registered under {name!r}",
                                 dry_run=dry_run,
                                 elapsed_ms=_elapsed(started))
        if entry.risk_level == RISK_BLOCKED:
            self.audit.record(tool=name, action="invoke",
                              outcome="blocked",
                              params=params if isinstance(params, dict)
                              else {})
            return _error_result(
                name, "tool_blocked",
                f"tool {name!r} is registered as blocked and never runs",
                dry_run=dry_run, elapsed_ms=_elapsed(started))
        try:
            checked = check_params(entry, params)
            paths = check_paths(entry, checked)
        except PolicyDenied as error:
            self.audit.record(tool=name, action="invoke",
                              outcome="policy_denied",
                              params=params if isinstance(params, dict)
                              else {})
            return _error_result(name, "policy_denied", str(error),
                                 dry_run=dry_run,
                                 elapsed_ms=_elapsed(started))
        if dry_run and not entry.dry_run_supported:
            self.audit.record(tool=name, action="invoke",
                              outcome="dry_run_unsupported", params=checked)
            return _error_result(
                name, "dry_run_unsupported",
                f"tool {name!r} does not support dry_run",
                dry_run=True, elapsed_ms=_elapsed(started))
        available, reason = self._availability(entry)
        if not available:
            self.audit.record(tool=name, action="invoke",
                              outcome="tool_unavailable", params=checked)
            return _error_result(name, "tool_unavailable", reason or
                                 "tool unavailable", dry_run=dry_run,
                                 elapsed_ms=_elapsed(started))

        if entry.risk_level == RISK_CONFIRM and not dry_run:
            confirmation = self.confirmations.create(
                tool=name, risk_level=entry.risk_level, params=checked)
            self.audit.record(tool=name, action="confirmation_requested",
                              outcome="pending", params=checked,
                              confirmation_id=confirmation.id)
            if self.hub is not None:
                self.hub.publish("confirmation.requested", "tools",
                                 confirmation.view())
            return {
                "tool": name,
                "status": "confirmation_required",
                "dry_run": False,
                "result": None,
                "error": None,
                "elapsed_ms": _elapsed(started),
                "confirmation": confirmation.view(),
            }
        return self._run(entry, checked, paths, dry_run=dry_run,
                         started=started, action="invoke")

    # -- confirmation decision ------------------------------------------------------

    def decide(self, confirmation_id: str, approve: bool) -> dict | None:
        """Apply the app's decision. Returns None for an unknown id.

        Approve runs the tool (once, on the pool, with its timeout);
        deny and expiry never run anything. The decision is
        single-use: deciding an already-decided confirmation reports
        its stored state without re-running."""
        confirmation = self.confirmations.get(confirmation_id)
        if confirmation is None:
            return None
        entry = self.registry.get(confirmation.tool)
        if entry is None:  # registry changed under us; cannot happen in v1
            return _error_result(confirmation.tool, "unknown_tool",
                                 "tool no longer registered")
        if confirmation.status == STATUS_EXPIRED:
            self.audit.record(tool=entry.name, action="confirmation_decision",
                              outcome="expired", params=confirmation.params,
                              confirmation_id=confirmation.id)
            result = _error_result(
                entry.name, "confirmation_expired",
                "the 60-second confirmation window has expired; "
                "nothing was executed")
            result["confirmation"] = confirmation.view()
            return result
        if confirmation.status in (STATUS_DENIED, STATUS_CANCELLED,
                                   STATUS_EXECUTED, STATUS_APPROVED):
            result = _error_result(
                entry.name, "confirmation_already_decided",
                f"confirmation already {confirmation.status}; "
                "decisions are single-use")
            result["confirmation"] = confirmation.view()
            return result
        decided = self.confirmations.decide(confirmation_id, approve)
        assert decided is not None  # get() above proved the id exists
        if decided.status == STATUS_EXPIRED:
            # Expired between the check above and the decision.
            self.audit.record(tool=entry.name, action="confirmation_decision",
                              outcome="expired", params=confirmation.params,
                              confirmation_id=confirmation.id)
            result = _error_result(
                entry.name, "confirmation_expired",
                "the 60-second confirmation window has expired; "
                "nothing was executed")
            result["confirmation"] = decided.view()
            return result
        if not approve:
            self.audit.record(tool=entry.name, action="confirmation_decision",
                              outcome="denied", params=confirmation.params,
                              confirmation_id=confirmation.id)
            if self.hub is not None:
                self.hub.publish("confirmation.resolved", "tools",
                                 decided.view())
            return {
                "tool": entry.name,
                "status": "denied",
                "dry_run": False,
                "result": None,
                "error": None,
                "elapsed_ms": 0.0,
                "confirmation": decided.view(),
            }
        try:
            paths = check_paths(entry, confirmation.params)
        except PolicyDenied as error:
            self.audit.record(tool=entry.name, action="confirmation_decision",
                              outcome="policy_denied",
                              params=confirmation.params,
                              confirmation_id=confirmation.id)
            result = _error_result(entry.name, "policy_denied", str(error))
            result["confirmation"] = decided.view()
            return result
        result = self._run(entry, confirmation.params, paths,
                           dry_run=False, started=time.monotonic(),
                           action="confirmation_execute",
                           confirmation_id=confirmation.id)
        self.confirmations.mark_executed(confirmation.id)
        final = self.confirmations.get(confirmation.id)
        result["confirmation"] = final.view() if final else decided.view()
        if self.hub is not None:
            self.hub.publish("confirmation.resolved", "tools",
                             result["confirmation"])
        return result

    # -- execution --------------------------------------------------------------------

    def _run(self, entry: ToolEntry, params: dict, paths: dict, *,
             dry_run: bool, started: float, action: str,
             confirmation_id: str | None = None) -> dict:
        with self._inflight_lock:
            if self._inflight >= MAX_WORKERS + MAX_PENDING:
                self.audit.record(tool=entry.name, action=action,
                                  outcome="queue_full", params=params,
                                  confirmation_id=confirmation_id)
                return _error_result(
                    entry.name, "queue_full",
                    "too many tool calls in flight; try again shortly",
                    dry_run=dry_run, elapsed_ms=_elapsed(started))
            self._inflight += 1
        context = ToolContext(
            dry_run=dry_run,
            allowed_roots=tuple(Path(r) for r in entry.allowed_roots),
            paths=paths,
            window_backend=self.window_backend,
        )
        try:
            future = self._executor.submit(entry.handler, params, context)
        except RuntimeError:  # pool shut down mid-call (daemon stopping)
            with self._inflight_lock:
                self._inflight -= 1
            return _error_result(entry.name, "executor_stopped",
                                 "the tool executor is stopped",
                                 dry_run=dry_run,
                                 elapsed_ms=_elapsed(started))
        try:
            result = future.result(timeout=entry.timeout_ms / 1000.0)
        except FuturesTimeoutError:
            self.audit.record(tool=entry.name, action=action,
                              outcome="timeout", params=params,
                              confirmation_id=confirmation_id,
                              duration_ms=_elapsed(started))
            return _error_result(
                entry.name, "tool_timeout",
                f"tool {entry.name!r} did not finish within "
                f"{entry.timeout_ms} ms; its result was discarded",
                dry_run=dry_run, elapsed_ms=_elapsed(started))
        except ToolError as error:
            self.audit.record(tool=entry.name, action=action,
                              outcome=f"error:{error.code}", params=params,
                              confirmation_id=confirmation_id,
                              duration_ms=_elapsed(started))
            return _error_result(entry.name, error.code, error.message,
                                 dry_run=dry_run,
                                 elapsed_ms=_elapsed(started))
        except Exception as error:  # a handler bug must stay structured
            self.audit.record(tool=entry.name, action=action,
                              outcome="error:tool_failed", params=params,
                              confirmation_id=confirmation_id,
                              duration_ms=_elapsed(started))
            return _error_result(entry.name, "tool_failed",
                                 f"tool {entry.name!r} failed: {error}",
                                 dry_run=dry_run,
                                 elapsed_ms=_elapsed(started))
        finally:
            with self._inflight_lock:
                self._inflight -= 1
        self.audit.record(tool=entry.name, action=action, outcome="ok",
                          params=params, confirmation_id=confirmation_id,
                          duration_ms=_elapsed(started))
        return {
            "tool": entry.name,
            "status": "ok",
            "dry_run": dry_run,
            "result": result,
            "error": None,
            "elapsed_ms": _elapsed(started),
            "confirmation": None,
        }

    # -- panic / shutdown -------------------------------------------------------------

    def panic_stop(self) -> dict:
        """PanicStop for tools: pending confirmations die at once and
        queued work is dropped. Running handlers cannot be killed
        (Python threads); the count is reported honestly."""
        cancelled = self.confirmations.cancel_all()
        for confirmation in cancelled:
            self.audit.record(tool=confirmation.tool, action="panic",
                              outcome="confirmation_cancelled",
                              params=confirmation.params,
                              confirmation_id=confirmation.id)
            if self.hub is not None:
                self.hub.publish("confirmation.resolved", "tools",
                                 confirmation.view())
        with self._inflight_lock:
            inflight = self._inflight
        old = self._executor
        self._executor = ThreadPoolExecutor(
            max_workers=MAX_WORKERS, thread_name_prefix="tool-worker")
        old.shutdown(wait=False, cancel_futures=True)
        return {
            "confirmations_cancelled": len(cancelled),
            "running_at_panic": inflight,
        }

    def shutdown(self) -> None:
        self._executor.shutdown(wait=False, cancel_futures=True)


def _elapsed(started: float) -> float:
    return round((time.monotonic() - started) * 1000.0, 3)
