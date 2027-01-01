"""Loopback HTTP API for the LiveFlow desktop daemon.

Routes (all under /v1, all require `Authorization: Bearer <token>`):
  GET  /v1/health          liveness + protocol/version/uptime
  GET  /v1/status          daemon state, degradation, domains,
                           capabilities and per-lane state (Phase 2)
  POST /v1/shutdown        clean self-shutdown (stops lanes first)
  POST /v1/panic           PanicStop: stop both lanes immediately
  POST /v1/lanes/a/start   start Lane A (camera; default is OFF, D4)
  POST /v1/lanes/a/stop    stop Lane A (idempotent)
  POST /v1/screen/query    Lane B screen/ROI analysis (JSON body)
  GET  /v1/events          WebSocket event stream (envelope events,
                           domain-tagged; token in the header, never
                           in the URL)

Contract rules (docs/liveflow_desktop_daemon.md):
- Without a valid token there is no response other than 401 - also
  for the WebSocket upgrade. Unknown routes answer a structured 404.
- Every REST response is JSON and carries a top-level `request_id`
  (echoed from the X-Request-Id header when the client sends one).
- Errors are structured: {"error": {"code": ..., "message": ...}}.
- The token is never logged; request logging is limited to method,
  path and status code.
"""

from __future__ import annotations

import hmac
import json
import queue
import sys
import threading
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from .. import PROTOCOL_VERSION, __version__
from ..lanes.lane_a_camera import LaneUnavailableError
from ..lanes.manager import LaneManager
from ..runtime.config import DaemonConfig
from ..runtime.events import DOMAINS
from ..runtime.lifecycle import DaemonState, remove_runtime_file
from . import websocket as ws

API_PREFIX = "/v1"

SCREEN_QUERY_TIMEOUT_S = 30.0


class DaemonServer(ThreadingHTTPServer):
    """Threading HTTP server bound to the loopback address only."""

    daemon_threads = True
    allow_reuse_address = False

    def __init__(self, config: DaemonConfig, state: DaemonState,
                 lanes: LaneManager | None = None):
        self.config = config
        self.state = state
        self.lanes = lanes
        super().__init__((config.host, 0), _Handler)

    @property
    def port(self) -> int:
        return int(self.server_address[1])

    def initiate_shutdown(self) -> None:
        """Begin a clean shutdown from a worker thread.

        BaseHTTPRequestHandler runs in its own thread; shutdown() must
        be called from a different thread than serve_forever().
        """
        if self.state.shutting_down:
            return
        self.state.shutting_down = True
        if self.lanes is not None:
            self.lanes.shutdown()
        remove_runtime_file(self.config.runtime_dir)
        threading.Thread(target=self.shutdown, name="daemon-shutdown", daemon=True).start()


def _error(code: str, message: str) -> dict:
    return {"error": {"code": code, "message": message}}


class _Handler(BaseHTTPRequestHandler):
    server: DaemonServer
    protocol_version = "HTTP/1.1"

    # -- plumbing ---------------------------------------------------------

    def log_message(self, format: str, *args) -> None:  # noqa: A002 - stdlib name
        # Deliberately minimal: method/path/status only, never headers
        # (the Authorization header carries the session token).
        sys.stderr.write("daemon: %s\n" % (format % args))

    def _request_id(self) -> str:
        incoming = self.headers.get("X-Request-Id")
        return incoming if incoming else uuid.uuid4().hex

    def _send_json(self, status: int, body: dict, request_id: str) -> None:
        payload = dict(body)
        payload.setdefault("request_id", request_id)
        raw = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(raw)

    def _authorized(self) -> bool:
        header = self.headers.get("Authorization") or ""
        prefix = "Bearer "
        if not header.startswith(prefix):
            return False
        presented = header[len(prefix):].strip()
        return hmac.compare_digest(presented, self.server.config.token)

    def _read_json_body(self) -> dict | None:
        """Parse the request body as a JSON object; None = not an object."""
        raw_length = self.headers.get("Content-Length")
        if raw_length is None:
            return {}
        try:
            length = int(raw_length)
        except ValueError:
            return None
        raw = self.rfile.read(length) if length > 0 else b""
        if not raw:
            return {}
        try:
            decoded = json.loads(raw.decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            return None
        return decoded if isinstance(decoded, dict) else None

    # -- routing ----------------------------------------------------------

    def _dispatch(self) -> None:
        request_id = self._request_id()
        path = self.path.split("?", 1)[0]
        if not self._authorized():
            self._send_json(401, _error("unauthorized", "missing or invalid session token"), request_id)
            return
        route = (self.command, path)
        if route == ("GET", f"{API_PREFIX}/health"):
            self._handle_health(request_id)
        elif route == ("GET", f"{API_PREFIX}/status"):
            self._handle_status(request_id)
        elif route == ("POST", f"{API_PREFIX}/shutdown"):
            self._handle_shutdown(request_id)
        elif route == ("POST", f"{API_PREFIX}/panic"):
            self._handle_panic(request_id)
        elif route == ("POST", f"{API_PREFIX}/lanes/a/start"):
            self._handle_lane_a_start(request_id)
        elif route == ("POST", f"{API_PREFIX}/lanes/a/stop"):
            self._handle_lane_a_stop(request_id)
        elif route == ("POST", f"{API_PREFIX}/screen/query"):
            self._handle_screen_query(request_id)
        elif route == ("GET", f"{API_PREFIX}/events"):
            self._handle_events(request_id)
        else:
            self._send_json(404, _error("not_found", f"no such route: {self.command} {path}"), request_id)

    do_GET = _dispatch
    do_POST = _dispatch
    do_PUT = _dispatch
    do_DELETE = _dispatch
    do_PATCH = _dispatch
    do_HEAD = _dispatch

    # -- handlers ---------------------------------------------------------

    def _handle_health(self, request_id: str) -> None:
        state = self.server.state
        self._send_json(
            200,
            {
                "status": "ok",
                "protocol": PROTOCOL_VERSION,
                "version": __version__,
                "uptime_s": round(state.uptime_s, 3),
            },
            request_id,
        )

    def _handle_status(self, request_id: str) -> None:
        state = self.server.state
        lanes = self.server.lanes
        body = {
            "status": "ok",
            "daemon": {
                "version": __version__,
                "pid": state.pid,
                "started_at": state.started_at,
                "uptime_s": round(state.uptime_s, 3),
            },
            # Resource-guard degradation levels 0-3 arrive with the
            # guard in Phase 4; the lanes report their own state below.
            "degradation_level": 0,
            "domains": list(DOMAINS),
            # Honest capability surface: a lane is listed only when
            # its adapters are actually available on this machine.
            "capabilities": lanes.capabilities() if lanes is not None
                            else {"lanes": [], "tools": []},
            "lanes": lanes.lanes_status() if lanes is not None else {},
        }
        self._send_json(200, body, request_id)

    def _handle_shutdown(self, request_id: str) -> None:
        self._send_json(200, {"status": "shutting_down"}, request_id)
        self.server.initiate_shutdown()

    def _handle_panic(self, request_id: str) -> None:
        lanes = self.server.lanes
        if lanes is None:
            self._send_json(200, {"status": "ok", "lanes": {}}, request_id)
            return
        result = lanes.panic_stop()
        self._send_json(200, {"status": "ok", "lanes": result}, request_id)

    def _handle_lane_a_start(self, request_id: str) -> None:
        lanes = self.server.lanes
        if lanes is None:
            self._send_json(503, _error("lane_unavailable", "no lanes configured"), request_id)
            return
        try:
            status = lanes.lane_a.start()
        except LaneUnavailableError as error:
            self._send_json(503, _error("lane_unavailable", str(error)), request_id)
            return
        self._send_json(200, {"status": "ok", "lane_a": status}, request_id)

    def _handle_lane_a_stop(self, request_id: str) -> None:
        lanes = self.server.lanes
        if lanes is None:
            self._send_json(503, _error("lane_unavailable", "no lanes configured"), request_id)
            return
        status = lanes.lane_a.stop()
        self._send_json(200, {"status": "ok", "lane_a": status}, request_id)

    def _handle_screen_query(self, request_id: str) -> None:
        lanes = self.server.lanes
        if lanes is None or not lanes.lane_b.available:
            reason = lanes.lane_b.unavailable_reason if lanes is not None else "no lanes configured"
            self._send_json(503, _error("lane_unavailable", reason or "lane B unavailable"), request_id)
            return
        body = self._read_json_body()
        if body is None:
            self._send_json(400, _error("bad_request", "request body must be a JSON object"), request_id)
            return
        problem = _validate_screen_query(body)
        if problem is not None:
            self._send_json(400, _error("bad_request", problem), request_id)
            return
        body.setdefault("request_id", request_id)
        result = lanes.lane_b.query(body, timeout_s=SCREEN_QUERY_TIMEOUT_S)
        self._send_json(200, result, request_id)

    # -- WebSocket event stream -------------------------------------------

    def _handle_events(self, request_id: str) -> None:
        lanes = self.server.lanes
        upgrade = (self.headers.get("Upgrade") or "").lower()
        key = self.headers.get("Sec-WebSocket-Key")
        if upgrade != "websocket" or not key or lanes is None:
            self._send_json(
                400,
                _error("bad_request", "this route is a WebSocket event stream; "
                                       "send an Upgrade: websocket request"),
                request_id,
            )
            return
        accept = ws.accept_key(key)
        self.close_connection = True
        raw = (
            "HTTP/1.1 101 Switching Protocols\r\n"
            "Upgrade: websocket\r\n"
            "Connection: Upgrade\r\n"
            f"Sec-WebSocket-Accept: {accept}\r\n\r\n"
        ).encode("ascii")
        self.connection.sendall(raw)

        subscription = lanes.hub.subscribe()
        stop = threading.Event()
        write_lock = threading.Lock()

        def _send(payload: bytes, opcode: int = ws.OP_TEXT) -> bool:
            try:
                with write_lock:
                    self.connection.sendall(ws.encode_frame(payload, opcode))
                return True
            except OSError:
                stop.set()
                return False

        def _sender() -> None:
            while not stop.is_set() and not self.server.state.shutting_down:
                try:
                    event = subscription.queue.get(timeout=0.25)
                except queue.Empty:
                    continue
                if not _send(json.dumps(event).encode("utf-8")):
                    return

        sender = threading.Thread(target=_sender, name="ws-events-send", daemon=True)
        sender.start()
        try:
            self.connection.settimeout(0.5)
            read = self.rfile.read
            while not stop.is_set() and not self.server.state.shutting_down:
                try:
                    frame = ws.read_client_frame(read)
                except (TimeoutError, OSError):
                    continue  # idle tick: re-check shutdown conditions
                if frame is None:
                    break  # peer went away
                if frame.opcode == ws.OP_PING:
                    if not _send(frame.payload, ws.OP_PONG):
                        break
                elif frame.opcode == ws.OP_CLOSE:
                    _send(b"", ws.OP_CLOSE)
                    break
                # Text/binary from the client carries no commands in
                # this protocol and is ignored by design.
        finally:
            stop.set()
            subscription.close()
            sender.join(timeout=2.0)
            try:
                self.connection.close()
            except OSError:
                pass


def _validate_screen_query(body: dict) -> str | None:
    """Light server-side validation; the canonical shape is
    contracts/screen_query_request.schema.json."""
    if body.get("type", "screen.query") != "screen.query":
        return "type must be 'screen.query'"
    mode = body.get("mode")
    if mode not in ("roi", "window", "fullscreen"):
        return "mode must be one of roi|window|fullscreen"
    if mode == "roi":
        roi = body.get("roi")
        if not isinstance(roi, dict):
            return "mode=roi requires an roi object"
        for field_name in ("x", "y", "width", "height"):
            if not isinstance(roi.get(field_name), int):
                return f"roi.{field_name} must be an integer"
        if roi["width"] < 1 or roi["height"] < 1:
            return "roi width/height must be >= 1"
    question = body.get("question")
    if question is not None and not isinstance(question, str):
        return "question must be a string or null"
    allow_vlm = body.get("allow_vlm")
    if allow_vlm is not None and not isinstance(allow_vlm, bool):
        return "allow_vlm must be a boolean"
    return None
