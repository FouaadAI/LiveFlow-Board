"""The benchmark harness must work end-to-end in --fake mode on any
machine (it proves the measurement pipeline, not hardware numbers).
"""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

DAEMON_ROOT = Path(__file__).resolve().parents[1]


def test_bench_lanes_fake_mode(tmp_path: Path):
    out = tmp_path / "bench_results.json"
    proc = subprocess.run(
        [
            sys.executable,
            str(DAEMON_ROOT / "tools" / "bench_lanes.py"),
            "--fake",
            "--seconds", "1",
            "--out", str(out),
        ],
        capture_output=True, text=True, timeout=60,
        cwd=str(DAEMON_ROOT),
    )
    assert proc.returncode == 0, proc.stderr
    report = json.loads(out.read_text(encoding="utf-8"))
    assert report["mode"] == "fake"
    assert report["lane_a"]["status"] == "measured"
    assert report["lane_a"]["inference_fps"] > 0
    assert report["lane_a"]["frames_captured"] > 0
    assert report["lane_b"]["status"] == "measured"
    assert report["lane_b"]["cache_hit"] is True
    assert report["lane_b"]["cold_source"] == "ocr"
