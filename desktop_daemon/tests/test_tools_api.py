"""HTTP-level tests for the Phase-3 tool routes + their contracts.

Uses a ToolService with a fake window backend and a short
confirmation TTL so the full flow - list, invoke, confirm, expire,
panic, audit - runs over real HTTP against the real server.
"""

from __future__ import annotations

import json
import threading
from pathlib import Path

import pytest
from _schemacheck import validate
from conftest import TEST_TOKEN, http_post_json, http_request, make_fake_manager

from liveflow_daemon.api.server import DaemonServer
from liveflow_daemon.main import create_server
from liveflow_daemon.registry.audit import AuditLog
from liveflow_daemon.registry.confirmations import ConfirmationStore
from liveflow_daemon.registry.executor import ToolService
from liveflow_daemon.registry.tools import build_registry
from liveflow_daemon.runtime.config import DaemonConfig
from liveflow_daemon.runtime.event_hub import EventHub
from test_registry import FakeWindowBackend

CONTRACTS = Path(__file__).resolve().parents[1] / "contracts"


def _schema(name: str) -> dict:
    return json.loads((CONTRACTS / name).read_text(encoding="utf-8"))


@pytest.fixture()
def tool_daemon(tmp_path: Path):
    """A serving daemon whose ToolService has a fake window backend,
    one allowed root and a 0.4 s confirmation TTL."""
    root = tmp_path / "root"
    root.mkdir()
    (root / "note.txt").write_text("hello from the root",
                                   encoding="utf-8")
    manager = make_fake_manager(tmp_path)
    service = ToolService(
        registry=build_registry((str(root),)),
        audit=AuditLog(tmp_path / "tools_audit.jsonl"),
        confirmations=ConfirmationStore(ttl_s=0.4),
        window_backend=FakeWindowBackend(),
        hub=manager.hub,
    )
    config = DaemonConfig(token=TEST_TOKEN, runtime_dir=tmp_path)
    server = create_server(config, lanes=manager, tools=service)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield server, service, root
    finally:
        server.initiate_shutdown()
        server.server_close()
        thread.join(timeout=5)


def test_tools_list_matches_contracts(tool_daemon):
    server, _service, _root = tool_daemon
    status, body = http_request(server.port, "GET", "/v1/tools",
                                token=TEST_TOKEN)
    assert status == 200
    assert validate(body, _schema("tools_list_response.schema.json")) == []
    entry_schema = _schema("tool_registry_entry.schema.json")
    for item in body["tools"]:
        assert validate(item["entry"], entry_schema) == [], item
    by_name = {i["entry"]["name"]: i for i in body["tools"]}
    assert by_name["window_focus"]["available"] is True
    assert by_name["shell_exec"]["entry"]["risk_level"] == "blocked"


def test_tools_routes_require_auth(tool_daemon):
    server, _service, _root = tool_daemon
    status, _ = http_request(server.port, "GET", "/v1/tools")
    assert status == 401
    status, _ = http_post_json(server.port, "/v1/tools/calculator/invoke",
                               {"params": {"expression": "1+1"}})
    assert status == 401


def test_invoke_read_only_over_http(tool_daemon):
    server, _service, root = tool_daemon
    status, body = http_post_json(
        server.port, "/v1/tools/calculator/invoke",
        {"params": {"expression": "2 * 21"}}, token=TEST_TOKEN)
    assert status == 200
    assert validate(body, _schema("tool_result.schema.json")) == []
    assert body["result"]["value"] == 42

    status, body = http_post_json(
        server.port, "/v1/tools/file_read/invoke",
        {"params": {"path": str(root / "note.txt")}}, token=TEST_TOKEN)
    assert status == 200
    assert body["result"]["content"] == "hello from the root"


def test_invoke_rejects_bad_bodies(tool_daemon):
    server, _service, _root = tool_daemon
    status, body = http_post_json(
        server.port, "/v1/tools/calculator/invoke",
        {"wrong": {}}, token=TEST_TOKEN)
    assert status == 400
    status, body = http_post_json(
        server.port, "/v1/tools/calculator/invoke",
        {"params": {"expression": "1+1"}, "dry_run": "yes"},
        token=TEST_TOKEN)
    assert status == 400


def test_confirmation_flow_over_http(tool_daemon):
    server, service, _root = tool_daemon
    backend = service.window_backend
    status, body = http_post_json(
        server.port, "/v1/tools/window_focus/invoke",
        {"params": {"title": "browser"}}, token=TEST_TOKEN)
    assert status == 200
    assert body["status"] == "confirmation_required"
    assert validate(body, _schema("tool_result.schema.json")) == []
    confirmation = body["confirmation"]
    assert validate(confirmation, _schema("confirmation.schema.json")) == []
    assert backend.focused == []

    status, body = http_post_json(
        server.port, f"/v1/confirmations/{confirmation['id']}",
        {"decision": "approve"}, token=TEST_TOKEN)
    assert status == 200
    assert body["status"] == "ok"
    assert body["result"]["hwnd"] == 202
    assert backend.focused == [202]


def test_confirmation_deny_and_unknown_id(tool_daemon):
    server, _service, _root = tool_daemon
    status, body = http_post_json(
        server.port, "/v1/tools/window_focus/invoke",
        {"params": {"hwnd": 101}}, token=TEST_TOKEN)
    confirmation_id = body["confirmation"]["id"]
    status, body = http_post_json(
        server.port, f"/v1/confirmations/{confirmation_id}",
        {"decision": "deny"}, token=TEST_TOKEN)
    assert status == 200
    assert body["status"] == "denied"

    status, body = http_post_json(
        server.port, "/v1/confirmations/deadbeef",
        {"decision": "approve"}, token=TEST_TOKEN)
    assert status == 404
    assert body["error"]["code"] == "confirmation_not_found"


def test_confirmation_expiry_over_http(tool_daemon):
    import time

    server, service, _root = tool_daemon
    status, body = http_post_json(
        server.port, "/v1/tools/window_focus/invoke",
        {"params": {"hwnd": 101}}, token=TEST_TOKEN)
    confirmation_id = body["confirmation"]["id"]
    time.sleep(0.6)  # TTL is 0.4 s in this fixture
    status, body = http_post_json(
        server.port, f"/v1/confirmations/{confirmation_id}",
        {"decision": "approve"}, token=TEST_TOKEN)
    assert status == 410
    assert body["error"]["code"] == "confirmation_expired"
    assert service.window_backend.focused == []


def test_panic_cancels_pending_confirmation(tool_daemon):
    server, service, _root = tool_daemon
    status, body = http_post_json(
        server.port, "/v1/tools/window_focus/invoke",
        {"params": {"hwnd": 101}}, token=TEST_TOKEN)
    confirmation_id = body["confirmation"]["id"]
    status, body = http_post_json(server.port, "/v1/panic", {},
                                  token=TEST_TOKEN)
    assert status == 200
    assert body["tools"]["confirmations_cancelled"] == 1
    status, body = http_post_json(
        server.port, f"/v1/confirmations/{confirmation_id}",
        {"decision": "approve"}, token=TEST_TOKEN)
    assert body["error"]["code"] == "confirmation_already_decided"
    assert service.window_backend.focused == []


def test_audit_endpoint_lists_records(tool_daemon):
    server, _service, _root = tool_daemon
    http_post_json(server.port, "/v1/tools/calculator/invoke",
                   {"params": {"expression": "1+1"}}, token=TEST_TOKEN)
    http_post_json(server.port, "/v1/tools/shell_exec/invoke",
                   {"params": {"command": "echo hi"}}, token=TEST_TOKEN)
    status, body = http_request(server.port, "GET",
                                "/v1/tools/audit?limit=10",
                                token=TEST_TOKEN)
    assert status == 200
    entry_schema = _schema("audit_entry.schema.json")
    assert len(body["entries"]) >= 2
    for entry in body["entries"]:
        assert validate(entry, entry_schema) == [], entry
    outcomes = [e["outcome"] for e in body["entries"]]
    assert "ok" in outcomes and "blocked" in outcomes


def test_status_capabilities_include_tools(tool_daemon):
    server, _service, _root = tool_daemon
    status, body = http_request(server.port, "GET", "/v1/status",
                                token=TEST_TOKEN)
    assert status == 200
    tools = body["capabilities"]["tools"]
    assert "window_focus" in tools
    assert "calculator" in tools
    assert "shell_exec" in tools  # blocked entries stay visible


def test_slow_tool_times_out_without_blocking_api(tmp_path: Path):
    """DoD: a tool call never blocks the API thread; the entry's
    timeout_ms answers instead of the slow handler."""
    from liveflow_daemon.registry.registry import ToolEntry

    def slow(params, ctx):
        import time as _time
        _time.sleep(2.0)
        return {"done": True}

    manager = make_fake_manager(tmp_path)
    service = ToolService(
        registry=build_registry(()),
        audit=AuditLog(tmp_path / "tools_audit.jsonl"),
        confirmations=ConfirmationStore(),
        window_backend=FakeWindowBackend(),
        hub=manager.hub,
    )
    service.registry.register(ToolEntry(
        name="slow_tool", version=1, description="test double",
        input_schema={"type": "object", "properties": {},
                      "additionalProperties": False},
        risk_level="read_only", dry_run_supported=True, timeout_ms=100,
        allowed_roots=(), implementation_entry="test:slow",
        handler=slow,
    ))
    config = DaemonConfig(token=TEST_TOKEN, runtime_dir=tmp_path)
    server = create_server(config, lanes=manager, tools=service)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        status, body = http_post_json(
            server.port, "/v1/tools/slow_tool/invoke", {"params": {}},
            token=TEST_TOKEN)
        assert status == 200
        assert body["error"]["code"] == "tool_timeout"
        # The API is still responsive while the slow handler finishes
        # in the background.
        status, body = http_request(server.port, "GET", "/v1/health",
                                    token=TEST_TOKEN)
        assert status == 200
    finally:
        server.initiate_shutdown()
        server.server_close()
        thread.join(timeout=5)
