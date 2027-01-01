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
        server.shutdown()
        server.server_close()
        thread.join(timeout=5)
