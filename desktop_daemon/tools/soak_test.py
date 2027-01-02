#!/usr/bin/env python3
"""Automated soak test for the LiveFlow desktop daemon (Phase 4).

Builds the REAL DaemonServer on the deterministic fake adapters
(the same doubles the pytest suite uses): Lane A running, Lane C
running, the resource guard on a scripted sampler with an artificial
high-load phase that must push it to degradation level 1. A client
thread polls /v1/health and /v1/status for the whole run while the
fake screen scene changes periodically.

Measured and reported (JSON via --report):
- RSS at start/end plus a series over the run (current resident set
  from /proc/self/statm on POSIX; ru_maxrss fallback elsewhere),
- thread count at start/end and any daemon threads left after the
  API shutdown,
- counters: Lane C scans, Lane A detections (events emitted),
  status/health polls, errors, guard levels reached.

Exit code is 0 only when RSS growth stays below 5 %, no poll/scan
error occurred and no daemon thread survives the shutdown. A short
verification run is `--duration-s 120`; the Phase 4 DoD long run is
the default 600 s (the plan's 8 h soak runs this same tool with
--duration-s 28800 on the target machine).

    python tools/soak_test.py --duration-s 120 --report soak.json
"""

from __future__ import annotations

import argparse
import json
import os
import resource
import secrets
import sys
import tempfile
import threading
import time
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))

from liveflow_daemon.api.server import DaemonServer  # noqa: E402
from liveflow_daemon.lanes.lane_a_camera import LaneA  # noqa: E402
from liveflow_daemon.lanes.lane_b_screen import LaneB  # noqa: E402
from liveflow_daemon.lanes.lane_c_scanner import LaneC  # noqa: E402
from liveflow_daemon.lanes.manager import LaneManager  # noqa: E402
from liveflow_daemon.main import create_server  # noqa: E402
from liveflow_daemon.runtime.config import DaemonConfig  # noqa: E402
from liveflow_daemon.runtime.event_hub import EventHub  # noqa: E402
from liveflow_daemon.runtime.resource_guard import FakeSampler, ResourceGuard  # noqa: E402
from liveflow_daemon.vision.cache import ScreenResultCache  # noqa: E402
from liveflow_daemon.vision.fakes import (  # noqa: E402
    FakeCameraSource,
    FakeDetector,
    FakeOcrEngine,
    FakeScreenCapture,
)
from liveflow_daemon.vision.scan_index import ScanIndex  # noqa: E402
from liveflow_daemon.vision.vlm import DisabledVlm  # noqa: E402

SCENES = (
    "Hello LiveFlow - a quiet desktop",
    "Error: the update failed while saving",
    "Documents - chapter three draft text",
    "Save Cancel - unsaved changes dialog",
    "Enter your name to continue",
)


def rss_bytes() -> int:
    """Current resident set size (Linux /proc; ru_maxrss fallback)."""
    try:
        with open("/proc/self/statm", encoding="ascii") as fh:
            resident_pages = int(fh.read().split()[1])
        return resident_pages * os.sysconf("SC_PAGE_SIZE")
    except (OSError, ValueError, IndexError):
        return int(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss) * 1024


def build_fake_manager(runtime_dir: Path, sampler: FakeSampler) -> LaneManager:
    """The conftest fake wiring, rebuilt for the standalone tool."""
    hub = EventHub()
    screen = FakeScreenCapture(width=1024, height=600)
    ocr = FakeOcrEngine()
    lane_a = LaneA(
        FakeCameraSource(fps=120.0), FakeDetector(), hub, fps_cap=50.0,
        metadata_history_dir=runtime_dir, metadata_history_enabled=False,
    )
    lane_b = LaneB(
        screen, ocr, DisabledVlm(),
        ScreenResultCache(runtime_dir / "lane_b_cache.sqlite3"),
    )
    lane_c = LaneC(
        screen, ocr, hub, ScanIndex(runtime_dir / "lane_c_index.sqlite3"),
        poll_interval_s=0.5, tile_pace_s=0.0,
        pause_check=lambda: lane_b.status_payload()["state"] == "busy",
    )
    guard = ResourceGuard(sampler, hub=hub, interval_s=0.5, window_s=10.0)
    manager = LaneManager(lane_a=lane_a, lane_b=lane_b, hub=hub,
                          lane_c=lane_c, guard=guard)
    manager.fake_screen = screen  # soak driver handle (test doubles only)
    return manager


class Client:
    def __init__(self, port: int, token: str):
        self._base = f"http://127.0.0.1:{port}"
        self._token = token
        self.health_polls = 0
        self.status_polls = 0
        self.errors = 0
        self.max_guard_level = 0
        self.last_status: dict = {}

    def request(self, method: str, path: str) -> dict:
        req = urllib.request.Request(self._base + path, method=method)
        req.add_header("Authorization", f"Bearer {self._token}")
        with urllib.request.urlopen(req, timeout=10) as response:
            return json.loads(response.read().decode("utf-8"))

    def poll_once(self) -> None:
        try:
            self.request("GET", "/v1/health")
            self.health_polls += 1
            body = self.request("GET", "/v1/status")
            self.status_polls += 1
            self.last_status = body
            self.max_guard_level = max(
                self.max_guard_level, int(body.get("degradation_level", 0))
            )
        except Exception:
            self.errors += 1


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--duration-s", type=float, default=600.0)
    parser.add_argument("--scene-change-every-s", type=float, default=10.0)
    parser.add_argument("--report", default="soak_report.json")
    args = parser.parse_args(argv)
    if args.duration_s < 10:
        parser.error("--duration-s must be at least 10")

    runtime_dir = Path(tempfile.mkdtemp(prefix="liveflow-soak-"))
    token = secrets.token_hex(32)
    sampler = FakeSampler(cpu=15.0, ram=30.0)
    manager = build_fake_manager(runtime_dir, sampler)
    config = DaemonConfig(token=token, runtime_dir=runtime_dir)
    server: DaemonServer = create_server(config, lanes=manager)
    serve_thread = threading.Thread(
        target=server.serve_forever, name="soak-http-server", daemon=True
    )
    serve_thread.start()
    manager.guard.start()
    client = Client(server.port, token)

    counters = {"errors": 0}
    stop = threading.Event()

    def _poll_loop() -> None:
        while not stop.is_set():
            client.poll_once()
            stop.wait(1.0)

    def _scene_loop() -> None:
        index = 0
        while not stop.wait(args.scene_change_every_s):
            index += 1
            manager.fake_screen.set_scene(SCENES[index % len(SCENES)])

    def _load_loop() -> None:
        # Artificial high-load phase (40 %..70 % of the run): CPU at
        # 85 % sustained must lift the guard to level 1 (Lane C pause)
        # without reaching level 2 (< 90 %).
        if stop.wait(args.duration_s * 0.4):
            return
        sampler.set(cpu=85.0, ram=30.0)
        if stop.wait(args.duration_s * 0.3):
            return
        sampler.set(cpu=15.0, ram=30.0)

    started = time.monotonic()
    try:
        for method, path in (("POST", "/v1/lanes/a/start"),
                             ("POST", "/v1/lanes/c/start")):
            client.request(method, path)
        poll_thread = threading.Thread(target=_poll_loop, name="soak-poller",
                                       daemon=True)
        scene_thread = threading.Thread(target=_scene_loop, name="soak-scenes",
                                        daemon=True)
        load_thread = threading.Thread(target=_load_loop, name="soak-load",
                                       daemon=True)
        poll_thread.start()
        scene_thread.start()
        load_thread.start()

        # Warm-up with the FULL machinery running (polls, scene
        # changes, scans): one-time allocations (HTTP threads, SQLite
        # pages, first scans) belong to the warm-up, not to the
        # measured growth - the series of the first soak run showed
        # exactly that step inside 5 s and a flat line afterwards.
        warmup_deadline = started + min(15.0, args.duration_s * 0.2)
        while time.monotonic() < warmup_deadline:
            if manager.lane_c.status_payload()["scans_completed"] >= 2:
                break
            time.sleep(0.25)
        time.sleep(2.0)  # settle: let warm-up allocations finish

        rss_start = rss_bytes()
        threads_start = threading.active_count()
        rss_series = [{"t_s": round(time.monotonic() - started, 1),
                       "rss_bytes": rss_start}]

        deadline = started + args.duration_s
        next_sample = started + 5.0
        while time.monotonic() < deadline:
            time.sleep(0.25)
            if time.monotonic() >= next_sample:
                rss_series.append({
                    "t_s": round(time.monotonic() - started, 1),
                    "rss_bytes": rss_bytes(),
                })
                next_sample += 5.0
        rss_end = rss_bytes()
    finally:
        stop.set()
        try:
            client.request("POST", "/v1/shutdown")
        except Exception:
            counters["errors"] += 1
        serve_thread.join(timeout=10)
        server.server_close()

    # After the API shutdown every daemon thread must be gone; give
    # stragglers a short grace period, then count what is left.
    grace_deadline = time.monotonic() + 5.0
    leftover: list[str] = []
    while time.monotonic() < grace_deadline:
        leftover = [
            t.name for t in threading.enumerate()
            if t is not threading.main_thread() and t.is_alive()
        ]
        if not leftover:
            break
        time.sleep(0.1)

    status = client.last_status
    lanes = status.get("lanes", {}) if status else {}
    growth_percent = (
        (rss_end - rss_start) / rss_start * 100.0 if rss_start else 0.0
    )
    errors = client.errors + counters["errors"]
    passed = growth_percent < 5.0 and errors == 0 and not leftover
    report = {
        "duration_s": args.duration_s,
        "scene_change_every_s": args.scene_change_every_s,
        "rss_start_bytes": rss_start,
        "rss_end_bytes": rss_end,
        "rss_growth_percent": round(growth_percent, 3),
        "rss_series": rss_series,
        "threads_start": threads_start,
        "threads_leftover_after_shutdown": leftover,
        "counters": {
            "scans_completed": lanes.get("lane_c", {}).get("scans_completed", 0),
            "detections_emitted": lanes.get("lane_a", {}).get("events_emitted", 0),
            "health_polls": client.health_polls,
            "status_polls": client.status_polls,
            "errors": errors,
        },
        "guard": {
            "max_level": client.max_guard_level,
            "level_1_reached": client.max_guard_level >= 1,
            "sampler": "fake (scripted high-load phase)",
        },
        "passed": passed,
    }
    Path(args.report).write_text(json.dumps(report, indent=2), encoding="utf-8")
    print(json.dumps(report, indent=2))
    return 0 if passed else 1


if __name__ == "__main__":
    raise SystemExit(main())
