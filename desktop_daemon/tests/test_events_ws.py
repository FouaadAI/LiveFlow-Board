"""WebSocket event stream tests: auth before upgrade, envelope
events on the wire, camera.detection payloads against the contract.
Uses a raw socket client (the daemon is stdlib-only; so are its
tests - no websocket library anywhere).
"""

from __future__ import annotations

import base64
import json
import os
import socket
import struct
import time
from pathlib import Path

from _schemacheck import validate
from conftest import TEST_TOKEN, http_post_json

CONTRACTS = Path(__file__).resolve().parents[1] / "contracts"


def _schema(name: str) -> dict:
    return json.loads((CONTRACTS / name).read_text(encoding="utf-8"))


class WsClient:
    def __init__(self, port: int, token: str | None):
        self.sock = socket.create_connection(("127.0.0.1", port), timeout=5.0)
        key = base64.b64encode(os.urandom(16)).decode("ascii")
        headers = [
            "GET /v1/events HTTP/1.1",
            f"Host: 127.0.0.1:{port}",
            "Upgrade: websocket",
            "Connection: Upgrade",
            f"Sec-WebSocket-Key: {key}",
            "Sec-WebSocket-Version: 13",
        ]
        if token is not None:
            headers.append(f"Authorization: Bearer {token}")
        self.sock.sendall(("\r\n".join(headers) + "\r\n\r\n").encode("ascii"))
        self._buffer = bytearray()
        self.status_line = self._read_line()
        # Consume the remaining response headers.
        while True:
            line = self._read_line()
            if line in ("\r\n", ""):
                break

    def _read_line(self) -> str:
        while b"\r\n" not in self._buffer:
            chunk = self.sock.recv(4096)
            if not chunk:
                return ""
            self._buffer += chunk
        line, _, rest = bytes(self._buffer).partition(b"\r\n")
        self._buffer = bytearray(rest)
        return line.decode("latin-1") + "\r\n"

    def _read_exact(self, count: int) -> bytes:
        while len(self._buffer) < count:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise ConnectionError("socket closed")
            self._buffer += chunk
        out = bytes(self._buffer[:count])
        del self._buffer[:count]
        return out

    def read_event(self, timeout: float = 5.0) -> dict:
        self.sock.settimeout(timeout)
        header = self._read_exact(2)
        opcode = header[0] & 0x0F
        length = header[1] & 0x7F
        if length == 126:
            length = struct.unpack(">H", self._read_exact(2))[0]
        elif length == 127:
            length = struct.unpack(">Q", self._read_exact(8))[0]
        payload = self._read_exact(length) if length else b""
        assert opcode == 0x1, f"expected a text frame, got opcode {opcode}"
        return json.loads(payload.decode("utf-8"))

    def close(self) -> None:
        try:
            self.sock.close()
        except OSError:
            pass


def test_events_require_auth(fake_daemon):
    server, _manager = fake_daemon
    client = WsClient(server.port, token=None)
    try:
        assert "401" in client.status_line
    finally:
        client.close()


def test_events_stream_camera_status_and_detections(fake_daemon):
    server, _manager = fake_daemon
    client = WsClient(server.port, token=TEST_TOKEN)
    try:
        assert "101" in client.status_line
        http_post_json(server.port, "/v1/lanes/a/start", None, token=TEST_TOKEN)
        envelope_schema = _schema("event_envelope.schema.json")
        detection_schema = _schema("camera_detection.schema.json")
        status_schema = _schema("lane_a_state.schema.json")
        saw_status = False
        saw_detection = False
        deadline = time.monotonic() + 8.0
        while time.monotonic() < deadline and not (saw_status and saw_detection):
            event = client.read_event(timeout=8.0)
            assert validate(event, envelope_schema) == []
            assert event["domain"] == "vision"
            if event["type"] == "camera.status":
                assert validate(event["payload"], status_schema) == []
                if event["payload"]["camera_on"]:
                    saw_status = True
            elif event["type"] == "camera.detection":
                assert validate(event["payload"], detection_schema) == []
                assert event["payload"]["label"] in {"person", "chair"}
                saw_detection = True
        assert saw_status, "no camera.status event with camera_on=true"
        assert saw_detection, "no camera.detection event received"
        http_post_json(server.port, "/v1/lanes/a/stop", None, token=TEST_TOKEN)
    finally:
        client.close()


def test_events_route_without_upgrade_is_a_structured_400(fake_daemon):
    server, _manager = fake_daemon
    import urllib.request
    import urllib.error

    req = urllib.request.Request(
        f"http://127.0.0.1:{server.port}/v1/events", method="GET"
    )
    req.add_header("Authorization", f"Bearer {TEST_TOKEN}")
    try:
        with urllib.request.urlopen(req, timeout=5) as response:
            raise AssertionError(f"expected 400, got {response.status}")
    except urllib.error.HTTPError as error:
        assert error.code == 400
        body = json.loads(error.read().decode("utf-8"))
        assert body["error"]["code"] == "bad_request"
