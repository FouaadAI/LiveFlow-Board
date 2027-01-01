"""Lifecycle contract, end-to-end against a real daemon subprocess.

Proves the Phase-1 DoD items that are checkable off-Windows:
- the daemon writes daemon.json (pid + ephemeral port, NO token),
- /v1/shutdown ends the process (no orphan left behind),
- the runtime file is removed on clean shutdown,
- starting without a token fails loudly (exit code 2).
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import time
from pathlib import Path

from conftest import TEST_TOKEN, http_request

DAEMON_ROOT = Path(__file__).resolve().parents[1]
SRC = DAEMON_ROOT / "src"


def _daemon_env(runtime_dir: Path, token: str | None = TEST_TOKEN) -> dict:
    env = dict(os.environ)
    env["PYTHONPATH"] = str(SRC)
    env["LIVEFLOW_DAEMON_RUNTIME_DIR"] = str(runtime_dir)
    if token is None:
        env.pop("LIVEFLOW_DAEMON_TOKEN", None)
    else:
        env["LIVEFLOW_DAEMON_TOKEN"] = token
    env.pop("LIVEFLOW_DAEMON_HOST", None)
    return env


def _wait_for_runtime_file(runtime_dir: Path, timeout_s: float = 10.0) -> dict:
    deadline = time.time() + timeout_s
    target = runtime_dir / "daemon.json"
    while time.time() < deadline:
        if target.exists():
            try:
                return json.loads(target.read_text(encoding="utf-8"))
            except (json.JSONDecodeError, OSError):
                pass
        time.sleep(0.05)
    raise AssertionError("daemon.json did not appear within timeout")


def test_clean_shutdown_leaves_no_orphan_and_removes_runtime_file(tmp_path):
    proc = subprocess.Popen(
        [sys.executable, "-m", "liveflow_daemon"],
        env=_daemon_env(tmp_path),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    try:
        info = _wait_for_runtime_file(tmp_path)
        assert info["pid"] == proc.pid
        assert info["port"] > 0
        assert info["protocol"] == 1
        # The discovery file must never carry the session token.
        assert TEST_TOKEN not in (tmp_path / "daemon.json").read_text(encoding="utf-8")

        status, body = http_request(info["port"], "GET", "/v1/health", token=TEST_TOKEN)
        assert status == 200 and body["status"] == "ok"

        status, body = http_request(info["port"], "POST", "/v1/shutdown", token=TEST_TOKEN)
        assert status == 200 and body["status"] == "shutting_down"

        returncode = proc.wait(timeout=10)
        assert returncode == 0
        assert proc.poll() is not None, "daemon process still running after shutdown"
        assert not (tmp_path / "daemon.json").exists(), "runtime file not removed"
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait(timeout=5)


def test_start_without_token_fails_loudly(tmp_path):
    result = subprocess.run(
        [sys.executable, "-m", "liveflow_daemon"],
        env=_daemon_env(tmp_path, token=None),
        capture_output=True,
        text=True,
        timeout=15,
    )
    assert result.returncode == 2
    assert "LIVEFLOW_DAEMON_TOKEN" in result.stderr


def test_runtime_file_shape(tmp_path):
    from liveflow_daemon.runtime.lifecycle import DaemonState, write_runtime_file

    state = DaemonState(port=43210)
    target = write_runtime_file(tmp_path, state)
    payload = json.loads(target.read_text(encoding="utf-8"))
    assert payload["pid"] == state.pid
    assert payload["port"] == 43210
    assert payload["protocol"] == 1
    assert "started_at" in payload and "started_epoch" in payload
