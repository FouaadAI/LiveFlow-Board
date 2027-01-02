"""Schema contract tests: live responses + the event envelope must
validate against the canonical contracts in ../contracts/.

These schema files are the single source of truth for the wire format;
the Dart side tests against the same files (app/test/core/daemon/).
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

from _schemacheck import validate
from conftest import TEST_TOKEN, http_request
from liveflow_daemon.runtime.events import DOMAINS, make_event, validate_event

CONTRACTS = Path(__file__).resolve().parents[1] / "contracts"


def _schema(name: str) -> dict:
    return json.loads((CONTRACTS / name).read_text(encoding="utf-8"))


def test_health_response_matches_schema(daemon):
    status, body = http_request(daemon.port, "GET", "/v1/health", token=TEST_TOKEN)
    assert status == 200
    assert validate(body, _schema("health_response.schema.json")) == []


def test_status_response_matches_schema(daemon):
    status, body = http_request(daemon.port, "GET", "/v1/status", token=TEST_TOKEN)
    assert status == 200
    assert validate(body, _schema("status_response.schema.json")) == []


def test_error_response_matches_schema(daemon):
    status, body = http_request(daemon.port, "GET", "/v1/health")  # no token
    assert status == 401
    assert validate(body, _schema("error_response.schema.json")) == []


def test_status_reports_all_domains_and_consistent_capabilities(daemon):
    status, body = http_request(daemon.port, "GET", "/v1/status", token=TEST_TOKEN)
    assert status == 200
    assert body["domains"] == list(DOMAINS)
    # Phase 3: the registry advertises its tools. The window tools
    # are available only where the Win32 backend exists; the blocked
    # entries (shell_exec/code_exec) are always visible by design.
    expected_tools = {"system_info", "calculator", "dir_list",
                      "file_read", "shell_exec", "code_exec"}
    if sys.platform == "win32":
        expected_tools |= {"window_list", "window_focus"}
    assert set(body["capabilities"]["tools"]) == expected_tools
    assert body["degradation_level"] == 0
    # Phase 2: the per-lane detail block exists, and the capability
    # list names exactly the lanes that report themselves available
    # (which lanes those are depends on the machine's adapters).
    lanes = body["lanes"]
    assert set(lanes) == {"lane_a", "lane_b"}
    expected = [
        name for name in ("lane_a", "lane_b") if lanes[name]["available"]
    ]
    assert body["capabilities"]["lanes"] == expected
    assert lanes["lane_a"]["camera_on"] is False  # camera defaults OFF (D4)


def test_event_envelope_matches_schema():
    schema = _schema("event_envelope.schema.json")
    event = make_event("camera.detection", "vision", {"track_id": 1})
    assert validate(event, schema) == []
    assert validate_event(event) == []


def test_event_envelope_rejects_unknown_domain():
    schema = _schema("event_envelope.schema.json")
    bad = {"type": "camera.detection", "domain": "bogus", "ts": "2027-01-01T00:00:00+00:00", "payload": {}}
    assert validate(bad, schema) != []
    assert validate_event(bad) != []


def test_event_envelope_rejects_extra_fields():
    schema = _schema("event_envelope.schema.json")
    bad = make_event("daemon.status", "system", {})
    bad["surprise"] = True
    assert validate(bad, schema) != []


def test_registry_entry_schema_accepts_the_planned_window_focus_entry():
    """The Phase 3 start set must fit the SS7.4 schema from day one."""
    schema = _schema("tool_registry_entry.schema.json")
    entry = {
        "name": "window_focus",
        "version": 1,
        "description": "Focus an existing window by title",
        "input_schema": {"type": "object", "required": ["title"]},
        "risk_level": "side_effect_confirm",
        "dry_run_supported": False,
        "timeout_ms": 2000,
        "allowed_roots": [],
        "network": "none",
        "implementation": {"kind": "in_process", "entry": "liveflow_daemon.registry.tools.window_focus:focus"},
        "audit": True,
    }
    assert validate(entry, schema) == []


def test_registry_entry_schema_rejects_shell_friendly_entry():
    schema = _schema("tool_registry_entry.schema.json")
    entry = {
        "name": "Shell Exec",
        "version": 1,
        "description": "nope",
        "input_schema": {"type": "object"},
        "risk_level": "read_only",
        "dry_run_supported": True,
        "timeout_ms": 50,  # below the 100 ms floor
        "allowed_roots": [],
        "implementation": {"kind": "in_process", "entry": "x:y"},
    }
    assert validate(entry, schema) != []


# -- Phase 2 contracts -------------------------------------------------------


def test_camera_detection_payload_matches_schema():
    schema = _schema("camera_detection.schema.json")
    payload = {
        "track_id": 3,
        "label": "person",
        "direction": "center",
        "distance_band": "mid",
        "distance_m": None,
        "confidence": 0.87,
        "bbox_norm": [0.40, 0.30, 0.60, 0.80],
        "event_kind": "appeared",
    }
    assert validate(payload, schema) == []
    bad = dict(payload, direction="somewhere")
    assert validate(bad, schema) != []
    bad = dict(payload, distance_m="3 metres, trust me")
    assert validate(bad, schema) != []


def test_lane_state_schemas_accept_the_live_shapes(daemon):
    status, body = http_request(daemon.port, "GET", "/v1/status", token=TEST_TOKEN)
    assert status == 200
    assert validate(body["lanes"]["lane_a"], _schema("lane_a_state.schema.json")) == []
    assert validate(body["lanes"]["lane_b"], _schema("lane_b_state.schema.json")) == []


def test_screen_query_schemas():
    request_schema = _schema("screen_query_request.schema.json")
    request = {
        "type": "screen.query",
        "request_id": "11111111-1111-4111-8111-111111111111",
        "mode": "roi",
        "roi": {"x": 10, "y": 20, "width": 300, "height": 200},
        "question": None,
        "allow_vlm": True,
    }
    assert validate(request, request_schema) == []
    assert validate(dict(request, mode="everything"), request_schema) != []

    response_schema = _schema("screen_query_response.schema.json")
    response = {
        "request_id": "11111111-1111-4111-8111-111111111111",
        "status": "ok",
        "source": "ocr",
        "text": "Hello",
        "blocks": [
            {"text": "Hello", "bbox_norm": [0.0, 0.0, 0.5, 0.2], "confidence": 0.9}
        ],
        "description": None,
        "elapsed_ms": 42.5,
        "cache_hit": False,
        "engine": "rapidocr-onnx",
        "notes": [],
    }
    assert validate(response, response_schema) == []
    missing = dict(response)
    del missing["source"]
    assert validate(missing, response_schema) != []
    assert validate(dict(response, source="magic"), response_schema) != []
