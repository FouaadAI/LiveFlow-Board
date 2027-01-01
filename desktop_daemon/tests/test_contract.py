"""Schema contract tests: live responses + the event envelope must
validate against the canonical contracts in ../contracts/.

These schema files are the single source of truth for the wire format;
the Dart side tests against the same files (app/test/core/daemon/).
"""

from __future__ import annotations

import json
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


def test_status_reports_all_domains_and_no_capabilities_yet(daemon):
    status, body = http_request(daemon.port, "GET", "/v1/status", token=TEST_TOKEN)
    assert status == 200
    assert body["domains"] == list(DOMAINS)
    assert body["capabilities"] == {"lanes": [], "tools": []}
    assert body["degradation_level"] == 0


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
