"""Registry / policy / executor unit tests (Phase 3, plan SS7.4).

The policy proofs the plan's Phase-3 DoD asks for live here and in
test_tools_api.py: paths outside allowed_roots are denied, a
side_effect_confirm tool never runs without a confirmation, an
expired confirmation is powerless, blocked tools never execute.
"""

from __future__ import annotations

import time
from pathlib import Path

import pytest

from liveflow_daemon.registry.audit import AuditLog
from liveflow_daemon.registry.confirmations import ConfirmationStore
from liveflow_daemon.registry.executor import ToolService
from liveflow_daemon.registry.policy import PolicyDenied, check_paths
from liveflow_daemon.registry.registry import ToolEntry
from liveflow_daemon.registry.tools import build_registry
from liveflow_daemon.runtime.event_hub import EventHub
from liveflow_daemon.registry.windows_backend import UnavailableWindowBackend


class FakeWindowBackend:
    available = True
    unavailable_reason = None

    def __init__(self, windows=None):
        self.windows = windows if windows is not None else [
            {"hwnd": 101, "title": "Editor - notes.txt"},
            {"hwnd": 202, "title": "Browser"},
        ]
        self.focused: list[int] = []

    def list_windows(self):
        return list(self.windows)

    def focus_window(self, hwnd: int) -> bool:
        self.focused.append(hwnd)
        return True


def make_service(tmp_path: Path, *, roots: tuple[str, ...] = (),
                 backend=None, ttl_s: float = 60.0) -> ToolService:
    return ToolService(
        registry=build_registry(roots),
        audit=AuditLog(tmp_path / "tools_audit.jsonl"),
        confirmations=ConfirmationStore(ttl_s=ttl_s),
        window_backend=backend if backend is not None
        else FakeWindowBackend(),
        hub=EventHub(),
    )


# -- registry shape -----------------------------------------------------------


def test_registry_start_set_and_classification(tmp_path):
    service = make_service(tmp_path)
    by_name = {e.name: e for e in service.registry.entries()}
    assert by_name["window_focus"].risk_level == "side_effect_confirm"
    for name in ("system_info", "calculator", "window_list",
                 "dir_list", "file_read"):
        assert by_name[name].risk_level == "read_only", name
    for name in ("shell_exec", "code_exec"):
        assert by_name[name].risk_level == "blocked", name
        assert by_name[name].handler is None
    # D3 scope: window_focus is the ONLY active confirm tool.
    confirm = [e.name for e in service.registry.entries()
               if e.risk_level == "side_effect_confirm"]
    assert confirm == ["window_focus"]


def test_entry_validation_rejects_bad_entries(tmp_path):
    with pytest.raises(ValueError):
        ToolEntry(
            name="Bad Name", version=1, description="x",
            input_schema={"type": "object"}, risk_level="read_only",
            dry_run_supported=True, timeout_ms=1000, allowed_roots=(),
            implementation_entry="m:f", handler=lambda p, c: {},
        )
    with pytest.raises(ValueError):
        ToolEntry(
            name="ok_name", version=1, description="x",
            input_schema={"type": "object"}, risk_level="blocked",
            dry_run_supported=False, timeout_ms=1000, allowed_roots=(),
            implementation_entry="m:f", handler=lambda p, c: {},
        )


def test_capability_names_reflect_backend_availability(tmp_path):
    service = make_service(tmp_path)
    assert "window_focus" in service.capability_names()
    assert "shell_exec" in service.capability_names()  # blocked = visible
    unavailable = make_service(
        tmp_path, backend=UnavailableWindowBackend("no win32"))
    assert "window_focus" not in unavailable.capability_names()
    assert "window_list" not in unavailable.capability_names()
    assert "calculator" in unavailable.capability_names()


# -- read_only tools ------------------------------------------------------------


def test_calculator_evaluates_and_rejects_code(tmp_path):
    service = make_service(tmp_path)
    result = service.invoke("calculator", {"expression": "2 + 3 * 4"})
    assert result["status"] == "ok"
    assert result["result"]["value"] == 14
    result = service.invoke("calculator", {"expression": "(1 + 2) ** 3 / 4"})
    assert result["result"]["value"] == 6.75
    for bad in ("__import__('os')", "open('x')", "x + 1", "1 / 0"):
        result = service.invoke("calculator", {"expression": bad})
        assert result["status"] == "error", bad
    result = service.invoke("calculator", {"expression": "1 / 0"})
    assert result["error"]["code"] == "division_by_zero"


def test_system_info_shape(tmp_path):
    service = make_service(tmp_path)
    result = service.invoke("system_info", {})
    assert result["status"] == "ok"
    info = result["result"]
    assert info["cpu_count"] >= 1
    assert info["os"]
    assert "ram_bytes" in info


def test_window_list_with_fake_backend(tmp_path):
    service = make_service(tmp_path)
    result = service.invoke("window_list", {})
    assert result["status"] == "ok"
    assert result["result"]["count"] == 2


def test_window_tools_unavailable_without_backend(tmp_path):
    service = make_service(
        tmp_path, backend=UnavailableWindowBackend("not windows"))
    result = service.invoke("window_list", {})
    assert result["status"] == "error"
    assert result["error"]["code"] == "tool_unavailable"


# -- policy gate ------------------------------------------------------------------


def test_file_tools_fail_closed_without_roots(tmp_path):
    service = make_service(tmp_path, roots=())
    target = tmp_path / "note.txt"
    target.write_text("hello", encoding="utf-8")
    result = service.invoke("file_read", {"path": str(target)})
    assert result["status"] == "error"
    assert result["error"]["code"] == "policy_denied"


def test_file_read_inside_roots_and_dir_list(tmp_path):
    root = tmp_path / "root"
    root.mkdir()
    (root / "note.txt").write_text("hello world", encoding="utf-8")
    service = make_service(tmp_path, roots=(str(root),))
    result = service.invoke("file_read", {"path": str(root / "note.txt")})
    assert result["status"] == "ok"
    assert result["result"]["content"] == "hello world"
    assert result["result"]["truncated"] is False
    result = service.invoke("dir_list", {"path": str(root)})
    assert result["status"] == "ok"
    assert [e["name"] for e in result["result"]["entries"]] == ["note.txt"]


def test_path_outside_roots_denied(tmp_path):
    root = tmp_path / "root"
    root.mkdir()
    outside = tmp_path / "outside.txt"
    outside.write_text("secret-ish", encoding="utf-8")
    service = make_service(tmp_path, roots=(str(root),))
    result = service.invoke("file_read", {"path": str(outside)})
    assert result["error"]["code"] == "policy_denied"
    # Traversal that resolves outside the root is denied too.
    result = service.invoke(
        "file_read", {"path": str(root / ".." / "outside.txt")})
    assert result["error"]["code"] == "policy_denied"


def test_sensitive_path_denied_even_inside_roots(tmp_path):
    root = tmp_path / "root"
    root.mkdir()
    key = root / "id_rsa"
    key.write_text("not a real key", encoding="utf-8")
    service = make_service(tmp_path, roots=(str(root),))
    result = service.invoke("file_read", {"path": str(key)})
    assert result["error"]["code"] == "policy_denied"
    entry = service.registry.get("file_read")
    with pytest.raises(PolicyDenied):
        check_paths(entry, {"path": str(root / ".env")})


def test_param_schema_violations_denied(tmp_path):
    service = make_service(tmp_path)
    result = service.invoke("calculator", {"expression": 42})
    assert result["error"]["code"] == "policy_denied"
    result = service.invoke("calculator", {"nope": "x"})
    assert result["error"]["code"] == "policy_denied"
    result = service.invoke("calculator", "not-a-dict")
    assert result["error"]["code"] == "policy_denied"


def test_blocked_and_unknown_tools_never_run(tmp_path):
    service = make_service(tmp_path)
    for name in ("shell_exec", "code_exec"):
        result = service.invoke(name, {"command": "echo hi", "code": "1"})
        assert result["status"] == "error"
        assert result["error"]["code"] == "tool_blocked"
    result = service.invoke("does_not_exist", {})
    assert result["error"]["code"] == "unknown_tool"
    outcomes = [r["outcome"] for r in service.audit.recent(10)]
    assert outcomes.count("blocked") == 2
    assert "unknown_tool" in outcomes


def test_dry_run_rules(tmp_path):
    service = make_service(tmp_path)
    result = service.invoke("calculator", {"expression": "1+1"},
                            dry_run=True)
    assert result["status"] == "ok" and result["dry_run"] is True
    result = service.invoke("window_focus", {"hwnd": 101}, dry_run=True)
    assert result["error"]["code"] == "dry_run_unsupported"


# -- confirmation flow --------------------------------------------------------------


def test_confirm_tool_runs_only_after_approve(tmp_path):
    backend = FakeWindowBackend()
    service = make_service(tmp_path, backend=backend)
    result = service.invoke("window_focus", {"title": "editor"})
    assert result["status"] == "confirmation_required"
    assert backend.focused == []  # nothing ran yet
    confirmation = result["confirmation"]
    assert confirmation["status"] == "pending"

    decided = service.decide(confirmation["id"], approve=True)
    assert decided["status"] == "ok"
    assert decided["result"]["hwnd"] == 101
    assert backend.focused == [101]
    assert decided["confirmation"]["status"] == "executed"

    # Single-use: a second decision never re-runs the tool.
    again = service.decide(confirmation["id"], approve=True)
    assert again["error"]["code"] == "confirmation_already_decided"
    assert backend.focused == [101]


def test_confirm_tool_deny_runs_nothing(tmp_path):
    backend = FakeWindowBackend()
    service = make_service(tmp_path, backend=backend)
    result = service.invoke("window_focus", {"hwnd": 202})
    decided = service.decide(result["confirmation"]["id"], approve=False)
    assert decided["status"] == "denied"
    assert backend.focused == []


def test_expired_confirmation_is_powerless(tmp_path):
    backend = FakeWindowBackend()
    service = make_service(tmp_path, backend=backend, ttl_s=0.15)
    result = service.invoke("window_focus", {"hwnd": 101})
    confirmation_id = result["confirmation"]["id"]
    time.sleep(0.25)
    decided = service.decide(confirmation_id, approve=True)
    assert decided["error"]["code"] == "confirmation_expired"
    assert backend.focused == []


def test_confirmation_requested_event_is_published(tmp_path):
    service = make_service(tmp_path)
    subscription = service.hub.subscribe()
    service.invoke("window_focus", {"hwnd": 101})
    event = subscription.queue.get(timeout=2)
    assert event["type"] == "confirmation.requested"
    assert event["domain"] == "tools"
    assert event["payload"]["tool"] == "window_focus"


def test_window_focus_not_found_after_approve(tmp_path):
    backend = FakeWindowBackend()
    service = make_service(tmp_path, backend=backend)
    result = service.invoke("window_focus", {"title": "missing window"})
    decided = service.decide(result["confirmation"]["id"], approve=True)
    assert decided["status"] == "error"
    assert decided["error"]["code"] == "window_not_found"


def test_panic_cancels_pending_confirmations(tmp_path):
    backend = FakeWindowBackend()
    service = make_service(tmp_path, backend=backend)
    result = service.invoke("window_focus", {"hwnd": 101})
    confirmation_id = result["confirmation"]["id"]
    report = service.panic_stop()
    assert report["confirmations_cancelled"] == 1
    decided = service.decide(confirmation_id, approve=True)
    assert decided["error"]["code"] == "confirmation_already_decided"
    assert backend.focused == []
    # The service keeps working after a panic (fresh pool).
    assert service.invoke("calculator", {"expression": "6*7"})["status"] \
        == "ok"


def test_audit_records_every_transition_without_values(tmp_path):
    service = make_service(tmp_path)
    service.invoke("window_focus", {"title": "Editor - notes.txt"})
    records = service.audit.recent(10)
    assert [r["action"] for r in records] == ["confirmation_requested"]
    record = records[0]
    assert len(record["params_sha256"]) == 64
    raw = (tmp_path / "tools_audit.jsonl").read_text(encoding="utf-8")
    assert "notes.txt" not in raw  # parameter VALUES are never logged
