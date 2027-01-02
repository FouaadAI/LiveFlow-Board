"""Lane C tests (Phase 4): diff gate, tile reuse, findings, index,
HTTP surface - all against the deterministic fake adapters.

The centrepiece is the Phase 4 DoD proof in miniature: a quiet screen
produces ZERO scans over many ticks, and an error scene is indexed
as an `error` finding and found again through the FTS5 search.
"""

from __future__ import annotations

import time
from pathlib import Path

import pytest
from conftest import TEST_TOKEN, http_post_json, http_request
from liveflow_daemon.lanes.lane_a_camera import LaneUnavailableError
from liveflow_daemon.lanes.lane_c_scanner import LaneC, classify_text
from liveflow_daemon.runtime.event_hub import EventHub
from liveflow_daemon.vision.capture import UnavailableScreenCapture
from liveflow_daemon.vision.fakes import FakeOcrEngine, FakeScreenCapture
from liveflow_daemon.vision.frames import Frame
from liveflow_daemon.vision.imaging import (
    crop_frame,
    dhash64,
    grayscale_thumbnail,
    hamming_distance,
    pixel_diff_ratio,
    tile_grid,
)
from liveflow_daemon.vision.scan_index import ScanIndex


def make_lane_c(tmp_path: Path, *, scene: str = "Hello LiveFlow",
                width: int = 320, height: int = 120, **kwargs):
    hub = EventHub()
    capture = FakeScreenCapture(scene_text=scene, width=width, height=height)
    ocr = FakeOcrEngine()
    index = ScanIndex(tmp_path / "lane_c_index.sqlite3")
    lane_c = LaneC(capture, ocr, hub, index, tile_pace_s=0.0, **kwargs)
    return lane_c, capture, ocr, index, hub


# -- imaging units -----------------------------------------------------------


def test_imaging_hash_and_diff_are_stable():
    frame = Frame(width=64, height=32,
                  pixels=bytes(range(256)) * 8, pixel_format="gray8")
    thumb_a = grayscale_thumbnail(frame)
    thumb_b = grayscale_thumbnail(frame)
    assert thumb_a.width == 64 and thumb_a.height == 32  # never upscaled
    assert dhash64(thumb_a) == dhash64(thumb_b)
    assert hamming_distance(dhash64(thumb_a), dhash64(thumb_b)) == 0
    assert pixel_diff_ratio(thumb_a, thumb_b) == 0.0
    other = Frame(width=64, height=32,
                  pixels=b"\xff" * (64 * 32), pixel_format="gray8")
    assert pixel_diff_ratio(thumb_a, grayscale_thumbnail(other)) > 0.5


def test_tile_grid_matches_plan_numbers():
    tiles = tile_grid(1920, 1080)
    assert len(tiles) == 12  # 4 cols x 3 rows at 512/32 (plan SS6.3)
    assert tiles[0].key == (0, 0)
    assert tiles[-1].key == (3, 2)
    assert tiles[-1].x + tiles[-1].width == 1920  # edge tiles clipped
    assert tiles[-1].y + tiles[-1].height == 1080
    small = tile_grid(320, 120)
    assert len(small) == 1 and small[0].width == 320 and small[0].height == 120


def test_crop_frame_keeps_format_and_pixels():
    pixels = bytes([10, 20, 30] * 16)  # 4x4 rgb24, uniform
    frame = Frame(width=4, height=4, pixels=pixels, pixel_format="rgb24")
    crop = crop_frame(frame, 1, 1, 2, 2)
    assert (crop.width, crop.height, crop.pixel_format) == (2, 2, "rgb24")
    assert crop.pixels == bytes([10, 20, 30] * 4)
    with pytest.raises(ValueError):
        crop_frame(frame, 3, 0, 2, 2)  # exceeds the frame


# -- classification heuristics -------------------------------------------------


@pytest.mark.parametrize("text,kind", [
    ("Error: disk full", "error"),
    ("Fehler beim Speichern", "error"),
    ("Warning: low battery", "error"),
    ("Save Cancel", "dialog"),
    ("Abbrechen OK", "dialog"),
    ("Enter your name", "input"),
    ("Bitte Passwort eingeben", "input"),
    ("Just a normal document line with several words in it", "text"),
])
def test_classify_text(text, kind):
    assert classify_text(text) == kind


# -- diff gate -------------------------------------------------------------------


def test_diff_gate_quiet_screen_produces_zero_scans(tmp_path):
    lane_c, _capture, _ocr, _index, _hub = make_lane_c(tmp_path)
    assert lane_c.tick() is True  # first tick establishes the baseline scan
    for _ in range(25):
        assert lane_c.tick() is False
    status = lane_c.status_payload()
    assert status["scans_completed"] == 1
    assert status["quiet_ticks"] == 25


def test_diff_gate_scene_change_triggers_exactly_one_scan(tmp_path):
    lane_c, capture, _ocr, _index, _hub = make_lane_c(tmp_path)
    assert lane_c.tick() is True
    capture.set_scene("A completely different screen with new text")
    assert lane_c.tick() is True
    assert lane_c.tick() is False
    assert lane_c.status_payload()["scans_completed"] == 2


# -- tile diff / reuse --------------------------------------------------------------


def test_unchanged_tiles_are_reused_without_ocr(tmp_path):
    lane_c, _capture, ocr, _index, _hub = make_lane_c(
        tmp_path, width=1024, height=600
    )
    first = lane_c.scan_now()
    assert first["tiles_total"] == 6
    assert first["tiles_changed"] == 6
    calls_after_first = ocr.calls
    second = lane_c.scan_now()
    assert second["tiles_changed"] == 0  # every tile reused
    assert ocr.calls == calls_after_first  # and OCR never ran again
    assert second["findings"] == first["findings"]


def test_changed_scene_reprocesses_tiles(tmp_path):
    lane_c, capture, _ocr, _index, _hub = make_lane_c(
        tmp_path, width=1024, height=600
    )
    lane_c.scan_now()
    capture.set_scene("Something else entirely on screen now")
    scan = lane_c.scan_now()
    assert scan["tiles_changed"] == 6


# -- findings + index (the DoD proof) -------------------------------------------------


def test_error_finding_is_indexed_and_searchable(tmp_path):
    lane_c, _capture, _ocr, index, _hub = make_lane_c(
        tmp_path, scene="Error: the update failed"
    )
    scan = lane_c.scan_now()
    assert scan["tiles_total"] == 1
    assert len(scan["findings"]) == 1
    finding = scan["findings"][0]
    assert finding["kind"] == "error"
    assert finding["text_excerpt"] == "Error: the update failed"
    assert finding["confidence"] == pytest.approx(0.99)
    results = index.search("error")
    assert len(results) == 1
    assert results[0]["scan_id"] == scan["scan_id"]
    assert results[0]["kind"] == "error"
    assert index.search("update") != []
    assert index.search("nonexistentword") == []
    assert index.search('"; DROP TABLE tiles; --') == []  # quoted, not injected


def test_scan_index_rotation_respects_cap(tmp_path):
    index = ScanIndex(tmp_path / "rot.sqlite3", cap_bytes=300_000)
    entry_text = "lorem ipsum dolor sit amet " * 60  # ~1.6 KB per tile row
    for i in range(300):
        index.add_scan(
            frame_hash=f"{i:016x}", tiles_total=1, tiles_changed=1,
            entries=[{"col": 0, "row": 0, "kind": "text",
                      "text": entry_text, "confidence": 0.9,
                      "tile_hash": f"{i:016x}"}],
        )
    assert index.size_bytes <= 300_000
    assert index.entries < 300  # oldest scans were rotated out
    assert index.search("lorem") != []  # newest content survives
    index.close()


# -- manual scan / loop / lifecycle -----------------------------------------------------


def test_manual_scan_without_loop_and_event(tmp_path):
    lane_c, _capture, _ocr, _index, hub = make_lane_c(tmp_path)
    subscription = hub.subscribe()
    try:
        scan = lane_c.scan_now()
        assert scan["scan_id"] >= 1
        assert scan["frame_hash"] == lane_c.status_payload()["last_frame_hash"]
        event = subscription.queue.get(timeout=5)
        assert event["type"] == "screen.scan"
        assert event["domain"] == "vision"
        assert event["payload"] == scan
        status = lane_c.status_payload()
        assert status["state"] == "off"  # a manual scan does not start the loop
        assert status["scans_completed"] == 1
        assert status["findings_total"] == 1
        assert status["index_entries"] == 1
        assert status["index_bytes"] > 0
    finally:
        subscription.close()


def test_background_loop_scans_on_change(tmp_path):
    lane_c, capture, _ocr, _index, _hub = make_lane_c(
        tmp_path, poll_interval_s=0.02
    )
    lane_c.start()
    try:
        deadline = time.monotonic() + 5
        while lane_c.status_payload()["scans_completed"] < 1:
            assert time.monotonic() < deadline
            time.sleep(0.02)
        capture.set_scene("Changed while the loop was running")
        deadline = time.monotonic() + 5
        while lane_c.status_payload()["scans_completed"] < 2:
            assert time.monotonic() < deadline
            time.sleep(0.02)
        assert lane_c.status_payload()["state"] == "scanning"
    finally:
        lane_c.stop()
    assert lane_c.status_payload()["state"] == "off"


def test_guard_pause_blocks_ticks_and_reports_paused(tmp_path):
    # Long poll interval: the loop thread ticks once at start and
    # then waits, so every tick below is this test's own.
    lane_c, capture, _ocr, _index, _hub = make_lane_c(
        tmp_path, poll_interval_s=60.0
    )
    lane_c.start()
    try:
        lane_c.set_guard_paused(True)
        status = lane_c.status_payload()
        assert status["state"] == "paused"
        assert status["paused_by_guard"] is True
        capture.set_scene("New scene behind the guard pause")
        assert lane_c.tick() is False  # paused ticks are not quiet ticks
        assert lane_c.status_payload()["quiet_ticks"] == 0
        lane_c.set_guard_paused(False)
        assert lane_c.tick() is True
    finally:
        lane_c.stop()


def test_panic_stop_and_shutdown(tmp_path):
    lane_c, _capture, _ocr, index, _hub = make_lane_c(tmp_path)
    status = lane_c.panic_stop()
    assert status["state"] == "off"
    lane_c.shutdown()
    with pytest.raises(LaneUnavailableError):
        lane_c.scan_now()
    assert index.entries == 0  # shutdown closed cleanly, nothing written


def test_unavailable_lane_is_honest(tmp_path):
    hub = EventHub()
    lane_c = LaneC(
        UnavailableScreenCapture("no screen in this test"),
        FakeOcrEngine(), hub,
        ScanIndex(tmp_path / "idx.sqlite3"), tile_pace_s=0.0,
    )
    status = lane_c.status_payload()
    assert status["available"] is False
    assert status["state"] == "unavailable"
    assert status["reason"] == "no screen in this test"
    assert status["capture_engine"] is None
    with pytest.raises(LaneUnavailableError):
        lane_c.start()
    with pytest.raises(LaneUnavailableError):
        lane_c.scan_now()


def test_pause_check_holds_scan_until_lane_b_is_free(tmp_path):
    gate = {"busy": True}
    lane_c, _capture, _ocr, _index, _hub = make_lane_c(
        tmp_path, pause_check=lambda: gate["busy"]
    )
    import threading

    result: dict = {}
    worker = threading.Thread(
        target=lambda: result.setdefault("scan", lane_c.scan_now())
    )
    worker.start()
    time.sleep(0.3)
    assert worker.is_alive()  # held between tiles by the pause check
    gate["busy"] = False
    worker.join(timeout=5)
    assert not worker.is_alive()
    assert result["scan"]["tiles_total"] == 1


# -- HTTP surface ---------------------------------------------------------------------


def test_http_lane_c_routes(fake_daemon):
    server, manager = fake_daemon
    status, body = http_post_json(server.port, "/v1/lanes/c/start", None,
                                  token=TEST_TOKEN)
    assert status == 200
    assert body["lane_c"]["state"] == "scanning"
    status, body = http_post_json(server.port, "/v1/lanes/c/stop", None,
                                  token=TEST_TOKEN)
    assert status == 200
    assert body["lane_c"]["state"] == "off"

    manager.lane_b._capture.set_scene("Error: printer on fire")
    status, body = http_post_json(server.port, "/v1/screen/scan", None,
                                  token=TEST_TOKEN)
    assert status == 200
    assert body["status"] == "ok"
    assert body["scan"]["findings"][0]["kind"] == "error"

    status, body = http_request(
        server.port, "GET", "/v1/screen/index/search?q=printer&limit=5",
        token=TEST_TOKEN)
    assert status == 200
    assert body["total"] == 1
    assert body["results"][0]["kind"] == "error"

    status, body = http_request(
        server.port, "GET", "/v1/screen/index/search?limit=5", token=TEST_TOKEN)
    assert status == 400  # q is required
    assert body["error"]["code"] == "bad_request"

    status, body = http_post_json(server.port, "/v1/screen/scan", None)
    assert status == 401  # no token, no scan


def test_http_lane_c_unavailable_is_503(daemon):
    # The plain `daemon` fixture runs on real adapters; this machine
    # has no screen capture/OCR, so Lane C must answer honestly.
    status, body = http_post_json(daemon.port, "/v1/lanes/c/start", None,
                                  token=TEST_TOKEN)
    assert status == 503
    assert body["error"]["code"] == "lane_unavailable"
    status, body = http_post_json(daemon.port, "/v1/screen/scan", None,
                                  token=TEST_TOKEN)
    assert status == 503
    assert body["error"]["code"] == "lane_unavailable"


def test_http_panic_includes_lane_c(fake_daemon):
    server, _manager = fake_daemon
    status, body = http_post_json(server.port, "/v1/panic", None, token=TEST_TOKEN)
    assert status == 200
    assert set(body["lanes"]) == {"lane_a", "lane_b", "lane_c"}
    assert body["lanes"]["lane_c"]["state"] == "off"
