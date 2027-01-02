"""Lane A integration tests against a live daemon with fake adapters.

Covers the Phase-2 DoD items that are provable without hardware:
default OFF, explicit start/stop, the camera indicator in status,
PanicStop cutting the stream, the no-frame-files invariant and the
opt-in metadata history.
"""

from __future__ import annotations

import json
import time
from pathlib import Path

from conftest import TEST_TOKEN, http_post_json, http_request, make_fake_manager
from liveflow_daemon.lanes.lane_a_camera import HISTORY_FILE_NAME
from liveflow_daemon.main import create_server
from liveflow_daemon.runtime.config import DaemonConfig
import threading


def _files_under(root: Path) -> set[str]:
    return {str(p.relative_to(root)) for p in root.rglob("*") if p.is_file()}


def _wait_for(predicate, timeout: float = 5.0) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if predicate():
            return True
        time.sleep(0.02)
    return predicate()


def test_lane_a_default_off_and_indicator(fake_daemon):
    server, _manager = fake_daemon
    status, body = http_request(server.port, "GET", "/v1/status", token=TEST_TOKEN)
    assert status == 200
    lane_a = body["lanes"]["lane_a"]
    assert lane_a["available"] is True
    assert lane_a["state"] == "off"
    assert lane_a["camera_on"] is False  # D4: default OFF
    # Phase 4: Lane C joins the available lanes on the fake adapters.
    assert body["capabilities"]["lanes"] == ["lane_a", "lane_b", "lane_c"]


def test_lane_a_start_stop_cycle(fake_daemon):
    server, _manager = fake_daemon
    status, body = http_post_json(server.port, "/v1/lanes/a/start", None, token=TEST_TOKEN)
    assert status == 200
    assert body["lane_a"]["state"] == "running"
    assert body["lane_a"]["camera_on"] is True

    def has_frames():
        _s, b = http_request(server.port, "GET", "/v1/status", token=TEST_TOKEN)
        return b["lanes"]["lane_a"]["frames_captured"] > 0

    assert _wait_for(has_frames)
    status, body = http_post_json(server.port, "/v1/lanes/a/stop", None, token=TEST_TOKEN)
    assert status == 200
    assert body["lane_a"]["camera_on"] is False
    assert body["lane_a"]["state"] == "off"


def test_lane_a_start_is_idempotent(fake_daemon):
    server, _manager = fake_daemon
    http_post_json(server.port, "/v1/lanes/a/start", None, token=TEST_TOKEN)
    status, body = http_post_json(server.port, "/v1/lanes/a/start", None, token=TEST_TOKEN)
    assert status == 200
    assert body["lane_a"]["state"] == "running"
    http_post_json(server.port, "/v1/lanes/a/stop", None, token=TEST_TOKEN)


def test_panic_stops_the_camera_immediately(fake_daemon):
    server, _manager = fake_daemon
    http_post_json(server.port, "/v1/lanes/a/start", None, token=TEST_TOKEN)
    status, body = http_post_json(server.port, "/v1/panic", None, token=TEST_TOKEN)
    assert status == 200
    assert body["lanes"]["lane_a"]["camera_on"] is False
    _s, after = http_request(server.port, "GET", "/v1/status", token=TEST_TOKEN)
    assert after["lanes"]["lane_a"]["camera_on"] is False
    assert after["lanes"]["lane_a"]["state"] == "off"


def test_lane_a_writes_no_frame_files(fake_daemon, tmp_path: Path):
    server, _manager = fake_daemon
    before = _files_under(tmp_path)
    http_post_json(server.port, "/v1/lanes/a/start", None, token=TEST_TOKEN)
    assert _wait_for(lambda: _manager.lane_a.status_payload()["inference_count"] > 2)
    http_post_json(server.port, "/v1/lanes/a/stop", None, token=TEST_TOKEN)
    after = _files_under(tmp_path)
    # No new files at all: frames exist only in the RAM ring buffer,
    # and the metadata history is opt-in (off here).
    assert after == before
    assert not (tmp_path / HISTORY_FILE_NAME).exists()


def test_metadata_history_is_opt_in(tmp_path: Path):
    config = DaemonConfig(token=TEST_TOKEN, runtime_dir=tmp_path)
    manager = make_fake_manager(tmp_path, history_enabled=True)
    server = create_server(config, lanes=manager)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        http_post_json(server.port, "/v1/lanes/a/start", None, token=TEST_TOKEN)
        history = tmp_path / HISTORY_FILE_NAME
        assert _wait_for(lambda: history.exists() and history.stat().st_size > 0)
        http_post_json(server.port, "/v1/lanes/a/stop", None, token=TEST_TOKEN)
        lines = history.read_text(encoding="utf-8").strip().splitlines()
        assert lines
        for line in lines:
            record = json.loads(line)
            # Metadata only: labels/bands/ids - never pixel payloads.
            assert "pixels" not in record
            assert record["label"] in {"person", "chair"}
            assert record["direction"] in {"left", "center", "right"}
    finally:
        server.initiate_shutdown()
        server.server_close()
        thread.join(timeout=5)


def test_lane_a_unavailable_daemon_reports_honestly(daemon):
    """The plain fixture builds real adapters; this machine has no
    camera stack, so Lane A must say unavailable - and refuse start."""
    status, body = http_request(daemon.port, "GET", "/v1/status", token=TEST_TOKEN)
    assert status == 200
    lane_a = body["lanes"]["lane_a"]
    assert lane_a["available"] is False
    assert lane_a["state"] == "unavailable"
    assert lane_a["camera_on"] is False
    assert lane_a["reason"]  # a concrete reason, not silence
    assert "lane_a" not in body["capabilities"]["lanes"]

    status, body = http_post_json(daemon.port, "/v1/lanes/a/start", None, token=TEST_TOKEN)
    assert status == 503
    assert body["error"]["code"] == "lane_unavailable"


def test_lane_a_routes_require_auth(fake_daemon):
    server, _manager = fake_daemon
    status, _body = http_post_json(server.port, "/v1/lanes/a/start", None, token=None)
    assert status == 401
    status, _body = http_post_json(server.port, "/v1/panic", None, token=None)
    assert status == 401
