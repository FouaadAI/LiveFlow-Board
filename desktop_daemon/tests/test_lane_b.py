"""Lane B tests: OCR-first pipeline, hash cache, busy/latest-wins
semantics, the disabled-VLM honesty path and request validation.
"""

from __future__ import annotations

import time

from _schemacheck import validate
from conftest import TEST_TOKEN, http_post_json, http_request
import json
from pathlib import Path

CONTRACTS = Path(__file__).resolve().parents[1] / "contracts"


def _schema(name: str) -> dict:
    return json.loads((CONTRACTS / name).read_text(encoding="utf-8"))


def _query(port: int, body: dict):
    return http_post_json(port, "/v1/screen/query", body, token=TEST_TOKEN)


def test_screen_query_ocr_then_cache_hit(fake_daemon):
    server, _manager = fake_daemon
    request = {
        "type": "screen.query",
        "request_id": "11111111-1111-4111-8111-111111111111",
        "mode": "fullscreen",
    }
    status, body = _query(server.port, request)
    assert status == 200
    assert validate(body, _schema("screen_query_response.schema.json")) == []
    assert body["status"] == "ok"
    assert body["source"] == "ocr"
    assert body["cache_hit"] is False
    assert body["text"] == "Hello LiveFlow"
    assert body["engine"] == "fake-ocr"
    assert body["blocks"][0]["text"] == "Hello LiveFlow"

    # Pixel-identical second query: the hash cache answers.
    status, body = _query(server.port, request)
    assert status == 200
    assert body["source"] == "cache"
    assert body["cache_hit"] is True

    _s, status_body = http_request(server.port, "GET", "/v1/status", token=TEST_TOKEN)
    lane_b = status_body["lanes"]["lane_b"]
    assert lane_b["cache_hits"] == 1
    assert lane_b["cache_misses"] == 1
    assert lane_b["queries"] == 2


def test_screen_query_roi_mode(fake_daemon):
    server, _manager = fake_daemon
    status, body = _query(server.port, {
        "type": "screen.query",
        "request_id": "22222222-2222-4222-8222-222222222222",
        "mode": "roi",
        "roi": {"x": 0, "y": 0, "width": 100, "height": 50},
    })
    assert status == 200
    assert body["status"] == "ok"


def test_screen_query_validation_errors(fake_daemon):
    server, _manager = fake_daemon
    # roi mode without the roi object
    status, body = _query(server.port, {
        "type": "screen.query", "request_id": "x", "mode": "roi",
    })
    assert status == 400
    assert body["error"]["code"] == "bad_request"
    # unknown mode
    status, body = _query(server.port, {
        "type": "screen.query", "request_id": "x", "mode": "everything",
    })
    assert status == 400
    # wrong type tag
    status, body = _query(server.port, {
        "type": "screen.scan", "request_id": "x", "mode": "fullscreen",
    })
    assert status == 400


def test_screen_query_unavailable_daemon(daemon):
    status, body = _query(daemon.port, {
        "type": "screen.query", "request_id": "x", "mode": "fullscreen",
    })
    assert status == 503
    assert body["error"]["code"] == "lane_unavailable"


def test_vlm_honesty_when_ocr_finds_nothing(fake_daemon):
    server, manager = fake_daemon
    manager.lane_b._capture.set_scene("")  # empty screen text
    status, body = _query(server.port, {
        "type": "screen.query",
        "request_id": "33333333-3333-4333-8333-333333333333",
        "mode": "fullscreen",
        "question": "What is on the screen?",
        "allow_vlm": True,
    })
    assert status == 200
    assert body["status"] == "ok"
    assert body["source"] == "ocr"  # OCR answered; no VLM was invented
    assert body["description"] is None
    assert "vlm_disabled" in body["notes"]


def test_allow_vlm_false_never_mentions_vlm(fake_daemon):
    server, manager = fake_daemon
    manager.lane_b._capture.set_scene("")
    status, body = _query(server.port, {
        "type": "screen.query",
        "request_id": "44444444-4444-4444-8444-444444444444",
        "mode": "fullscreen",
        "question": "Describe it",
        "allow_vlm": False,
    })
    assert status == 200
    assert body["notes"] == []


def test_lane_b_latest_wins_supersedes_the_waiting_query(tmp_path):
    """One running + one waiting + one newer: the waiting one is
    discarded with a busy/superseded answer (plan SS5.4)."""
    from conftest import make_fake_manager

    manager = make_fake_manager(tmp_path, ocr_delay=0.4)
    lane_b = manager.lane_b
    ocr = lane_b._ocr
    try:
        first = lane_b.submit({"request_id": "a", "mode": "fullscreen"})
        deadline = time.monotonic() + 5.0
        while ocr.calls < 1 and time.monotonic() < deadline:
            time.sleep(0.01)
        assert ocr.calls >= 1  # first query is executing now
        second = lane_b.submit({"request_id": "b", "mode": "fullscreen"})
        third = lane_b.submit({"request_id": "c", "mode": "fullscreen"})

        second_result = second.result(timeout=5.0)
        assert second_result["status"] == "busy"
        assert second_result["source"] == "none"
        assert "superseded_by_newer_request" in second_result["notes"]

        assert first.result(timeout=5.0)["status"] == "ok"
        assert third.result(timeout=5.0)["status"] == "ok"
    finally:
        manager.shutdown()


def test_lane_b_panic_drops_the_waiting_query(tmp_path):
    from conftest import make_fake_manager

    manager = make_fake_manager(tmp_path, ocr_delay=0.4)
    lane_b = manager.lane_b
    ocr = lane_b._ocr
    try:
        running = lane_b.submit({"request_id": "a", "mode": "fullscreen"})
        deadline = time.monotonic() + 5.0
        while ocr.calls < 1 and time.monotonic() < deadline:
            time.sleep(0.01)
        waiting = lane_b.submit({"request_id": "b", "mode": "fullscreen"})
        manager.panic_stop()
        dropped = waiting.result(timeout=5.0)
        assert dropped["status"] == "error"
        assert "panic_stop" in dropped["notes"]
        assert running.result(timeout=5.0)["status"] == "ok"
    finally:
        manager.shutdown()
