#!/usr/bin/env python3
"""Lane A / Lane B benchmark harness for the LiveFlow desktop daemon.

Run this ON THE TARGET MACHINE (Fouaad's EliteBook) after installing
the daemon's optional 'vision' extra and pointing
LIVEFLOW_DAEMON_YOLO_MODEL at a downloaded YOLO n/s ONNX model:

    python tools/bench_lanes.py --seconds 30

It measures, with the REAL adapters:
- Lane A: capture FPS, inference FPS at the configured input size
  (default 640), frames dropped, approximate process RAM;
- Lane B: first (cold/OCR) query latency, second identical query
  (cache hit) latency, cache state.

With --fake it runs the identical measurement pipeline against the
deterministic fake adapters, which proves the harness itself on any
machine (CI, this VM) without claiming hardware numbers.

Honesty rules: a lane whose adapters are unavailable is reported as
"pending" with the adapter's reason - never with invented numbers.
The JSON report (bench_results.json in the working directory) marks
every section as "measured" or "pending" accordingly.
"""

from __future__ import annotations

import argparse
import json
import os
import platform
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))

from liveflow_daemon.runtime.event_hub import EventHub  # noqa: E402
from liveflow_daemon.vision.cache import ScreenResultCache  # noqa: E402


def process_ram_mb() -> float | None:
    """Approximate resident memory of this process, or None.

    Windows: GetProcessMemoryInfo via ctypes. POSIX: /proc/self/statm
    or resource.ru_maxrss. Anything else: honestly unknown.
    """
    try:
        if sys.platform.startswith("win"):
            import ctypes
            from ctypes import wintypes

            class _PMC(ctypes.Structure):
                _fields_ = [
                    ("cb", wintypes.DWORD),
                    ("PageFaultCount", wintypes.DWORD),
                    ("PeakWorkingSetSize", ctypes.c_size_t),
                    ("WorkingSetSize", ctypes.c_size_t),
                    ("QuotaPeakPagedPoolUsage", ctypes.c_size_t),
                    ("QuotaPagedPoolUsage", ctypes.c_size_t),
                    ("QuotaPeakNonPagedPoolUsage", ctypes.c_size_t),
                    ("QuotaNonPagedPoolUsage", ctypes.c_size_t),
                    ("PagefileUsage", ctypes.c_size_t),
                    ("PeakPagefileUsage", ctypes.c_size_t),
                ]

            counters = _PMC()
            counters.cb = ctypes.sizeof(_PMC)
            handle = ctypes.windll.kernel32.GetCurrentProcess()
            ok = ctypes.windll.psapi.GetProcessMemoryInfo(
                handle, ctypes.byref(counters), counters.cb
            )
            if ok:
                return counters.WorkingSetSize / (1024 * 1024)
            return None
        statm = Path("/proc/self/statm")
        if statm.exists():
            pages = int(statm.read_text().split()[1])
            return pages * os.sysconf("SC_PAGE_SIZE") / (1024 * 1024)
    except Exception:
        return None
    return None


def bench_lane_a(lane_a, seconds: float) -> dict:
    if not lane_a.available:
        return {
            "status": "pending",
            "reason": lane_a.unavailable_reason,
            "note": "requires camera + vision extra + YOLO model on the target machine",
        }
    lane_a.start()
    try:
        time.sleep(seconds)
        status = lane_a.status_payload()
    finally:
        lane_a.stop()
    elapsed = max(seconds, 0.001)
    return {
        "status": "measured",
        "engine": status["engine"],
        "capture_engine": status["capture_engine"],
        "input_size": int(os.environ.get("LIVEFLOW_DAEMON_YOLO_SIZE", "640")),
        "fps_cap": status["fps_cap"],
        "capture_fps": round(status["frames_captured"] / elapsed, 2),
        "inference_fps": round(status["inference_count"] / elapsed, 2),
        "frames_captured": status["frames_captured"],
        "frames_dropped": status["frames_dropped"],
        "events_emitted": status["events_emitted"],
    }


def bench_lane_b(lane_b) -> dict:
    if not lane_b.available:
        return {
            "status": "pending",
            "reason": lane_b.unavailable_reason,
            "note": "requires screen capture + OCR engine on the target machine",
        }
    request = {
        "type": "screen.query",
        "request_id": "bench-1",
        "mode": "fullscreen",
        "question": None,
        "allow_vlm": False,
    }
    cold = lane_b.query(dict(request), timeout_s=60.0)
    warm = lane_b.query(dict(request), timeout_s=60.0)
    return {
        "status": "measured",
        "engine": cold.get("engine"),
        "cold_query_ms": cold.get("elapsed_ms"),
        "cold_source": cold.get("source"),
        "cache_hit_query_ms": warm.get("elapsed_ms"),
        "cache_hit": warm.get("cache_hit"),
        "cache": {
            "entries": lane_b.status_payload()["cache_entries"],
            "hits": lane_b.status_payload()["cache_hits"],
            "misses": lane_b.status_payload()["cache_misses"],
        },
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seconds", type=float, default=30.0,
                        help="Lane A measurement window (default 30)")
    parser.add_argument("--fake", action="store_true",
                        help="measure against deterministic fake adapters "
                             "(harness self-test; NOT hardware numbers)")
    parser.add_argument("--out", default="bench_results.json")
    args = parser.parse_args(argv)

    with tempfile.TemporaryDirectory() as tmp:
        runtime_dir = Path(tmp)
        if args.fake:
            from liveflow_daemon.lanes.lane_a_camera import LaneA
            from liveflow_daemon.lanes.lane_b_screen import LaneB
            from liveflow_daemon.vision.fakes import (
                FakeCameraSource,
                FakeDetector,
                FakeOcrEngine,
                FakeScreenCapture,
            )
            from liveflow_daemon.vision.vlm import DisabledVlm

            hub = EventHub()
            lane_a = LaneA(FakeCameraSource(fps=60.0), FakeDetector(), hub,
                           fps_cap=10.0)
            lane_b = LaneB(
                FakeScreenCapture(), FakeOcrEngine(), DisabledVlm(),
                ScreenResultCache(runtime_dir / "bench_cache.sqlite3"),
            )
        else:
            from liveflow_daemon.lanes.manager import LaneManager

            manager = LaneManager.from_env(runtime_dir)
            lane_a, lane_b = manager.lane_a, manager.lane_b

        report = {
            "tool": "bench_lanes",
            "mode": "fake" if args.fake else "real",
            "machine": {
                "platform": platform.platform(),
                "machine": platform.machine(),
                "python": platform.python_version(),
                "cpu_count": os.cpu_count(),
            },
            "lane_a": bench_lane_a(lane_a, min(args.seconds, 5.0) if args.fake else args.seconds),
            "lane_b": bench_lane_b(lane_b),
            "process_ram_mb": (
                None if process_ram_mb() is None
                else round(process_ram_mb(), 1)
            ),
        }
        lane_b.shutdown()

    out_path = Path(args.out)
    out_path.write_text(json.dumps(report, indent=2), encoding="utf-8")
    print(json.dumps(report, indent=2))
    print(f"\nreport written to {out_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
