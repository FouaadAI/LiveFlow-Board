"""Pytest fixtures: src layout on sys.path + a live in-process daemon."""

from __future__ import annotations

import json
import sys
import threading
import urllib.request
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))

from liveflow_daemon.api.server import DaemonServer  # noqa: E402
from liveflow_daemon.main import create_server  # noqa: E402
from liveflow_daemon.runtime.config import DaemonConfig  # noqa: E402

TEST_TOKEN = "t" * 64  # shape of the app-generated token (64 hex chars in prod)


def http_request(port: int, method: str, path: str, token: str | None = None,
                 headers: dict | None = None) -> tuple[int, dict]:
    url = f"http://127.0.0.1:{port}{path}"
    req = urllib.request.Request(url, method=method)
    if token is not None:
        req.add_header("Authorization", f"Bearer {token}")
    for key, value in (headers or {}).items():
        req.add_header(key, value)
    try:
        with urllib.request.urlopen(req, timeout=5) as response:
            return response.status, json.loads(response.read().decode("utf-8"))
    except urllib.error.HTTPError as error:
        return error.code, json.loads(error.read().decode("utf-8"))


def http_post_json(port: int, path: str, body: dict | None,
                   token: str | None = None) -> tuple[int, dict]:
    url = f"http://127.0.0.1:{port}{path}"
    raw = json.dumps(body).encode("utf-8") if body is not None else b""
    req = urllib.request.Request(url, data=raw, method="POST")
    req.add_header("Content-Type", "application/json")
    if token is not None:
        req.add_header("Authorization", f"Bearer {token}")
    try:
        with urllib.request.urlopen(req, timeout=10) as response:
            return response.status, json.loads(response.read().decode("utf-8"))
    except urllib.error.HTTPError as error:
        return error.code, json.loads(error.read().decode("utf-8"))


@pytest.fixture()
def daemon(tmp_path: Path):
    """A real DaemonServer serving on an ephemeral loopback port."""
    config = DaemonConfig(token=TEST_TOKEN, runtime_dir=tmp_path)
    server = create_server(config)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield server
    finally:
        server.initiate_shutdown()
        server.server_close()
        thread.join(timeout=5)


def make_fake_manager(tmp_path: Path, *, ocr_delay: float = 0.0,
                      camera_fps: float = 120.0, lane_a_fps: float = 50.0,
                      history_enabled: bool = False,
                      guard_clock=None):
    """A LaneManager wired to the deterministic fake adapters.

    Phase 4: Lane C shares Lane B's fake screen + OCR (one screen),
    and the resource guard runs on a FakeSampler that tests set via
    `manager.guard`'s sampler - the guard thread is NOT started, so
    tests drive `guard.step()` themselves (with `guard_clock` as the
    fake monotonic clock when given).
    """
    from liveflow_daemon.lanes.lane_a_camera import LaneA
    from liveflow_daemon.lanes.lane_b_screen import LaneB
    from liveflow_daemon.lanes.lane_c_scanner import LaneC
    from liveflow_daemon.lanes.manager import LaneManager
    from liveflow_daemon.runtime.event_hub import EventHub
    from liveflow_daemon.runtime.resource_guard import FakeSampler, ResourceGuard
    from liveflow_daemon.vision.cache import ScreenResultCache
    from liveflow_daemon.vision.fakes import (
        FakeCameraSource,
        FakeDetector,
        FakeOcrEngine,
        FakeScreenCapture,
    )
    from liveflow_daemon.vision.scan_index import ScanIndex
    from liveflow_daemon.vision.vlm import DisabledVlm

    hub = EventHub()
    lane_a = LaneA(
        FakeCameraSource(fps=camera_fps), FakeDetector(), hub,
        fps_cap=lane_a_fps,
        metadata_history_dir=tmp_path,
        metadata_history_enabled=history_enabled,
    )
    screen = FakeScreenCapture()
    ocr = FakeOcrEngine(delay_s=ocr_delay)
    lane_b = LaneB(
        screen, ocr, DisabledVlm(),
        ScreenResultCache(tmp_path / "lane_b_cache.sqlite3"),
    )
    lane_c = LaneC(
        screen, ocr, hub,
        ScanIndex(tmp_path / "lane_c_index.sqlite3"),
        poll_interval_s=0.05, tile_pace_s=0.0,
        pause_check=lambda: lane_b.status_payload()["state"] == "busy",
    )
    guard_kwargs = {}
    if guard_clock is not None:
        guard_kwargs["clock"] = guard_clock
    guard = ResourceGuard(FakeSampler(cpu=10.0, ram=20.0), hub=hub,
                          interval_s=0.05, **guard_kwargs)
    return LaneManager(lane_a=lane_a, lane_b=lane_b, hub=hub,
                       lane_c=lane_c, guard=guard)


@pytest.fixture()
def fake_daemon(tmp_path: Path):
    """A DaemonServer whose lanes run on fake adapters (all available)."""
    config = DaemonConfig(token=TEST_TOKEN, runtime_dir=tmp_path)
    manager = make_fake_manager(tmp_path)
    server = create_server(config, lanes=manager)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield server, manager
    finally:
        server.initiate_shutdown()
        server.server_close()
        thread.join(timeout=5)
