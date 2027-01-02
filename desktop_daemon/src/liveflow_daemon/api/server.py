"""Loopback HTTP API for the LiveFlow desktop daemon.

Routes (all under /v1, all require `Authorization: Bearer <token>`):
  GET  /v1/health          liveness + protocol/version/uptime
  GET  /v1/status          daemon state, degradation, domains,
                           capabilities and per-lane state (Phase 2)
  POST /v1/shutdown        clean self-shutdown (stops lanes first)
  POST /v1/panic           PanicStop: stop both lanes immediately
  POST /v1/lanes/a/start   start Lane A (camera; default is OFF, D4)
  POST /v1/lanes/a/stop    stop Lane A (idempotent)
  POST /v1/lanes/c/start   start Lane C background scanning (default OFF)
  POST /v1/lanes/c/stop    stop Lane C background scanning
  POST /v1/screen/query    Lane B screen/ROI analysis (JSON body)
  POST /v1/screen/scan     Lane C manual full-screen snapshot
  GET  /v1/screen/index/search?q=...&limit=...
                           Lane C FTS5 index search (newest first)
  GET  /v1/tools           tool registry (entries + availability)
  POST /v1/tools/{name}/invoke
                           run a tool through the policy gate; a
                           side_effect_confirm tool answers
                           `confirmation_required` and runs nothing
  POST /v1/confirmations/{id}
                           approve/deny a pending confirmation
                           (60 s window; expiry = denial)
  GET  /v1/tools/audit     recent audit-log records (hashes only)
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
import urllib.parse
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from .. import PROTOCOL_VERSION, __version__
from ..lanes.lane_a_camera import LaneUnavailableError
from ..lanes.manager import LaneManager
from ..registry.executor import ToolService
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
                 lanes: LaneManager | None = None,
                 tools: ToolService | None = None):
        self.config = config
        self.state = state
        self.lanes = lanes
        self.tools = tools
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
        if self.tools is not None:
            self.tools.shutdown()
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
        elif route == ("POST", f"{API_PREFIX}/lanes/c/start"):
            self._handle_lane_c_start(request_id)
        elif route == ("POST", f"{API_PREFIX}/lanes/c/stop"):
            self._handle_lane_c_stop(request_id)
        elif route == ("POST", f"{API_PREFIX}/screen/query"):
            self._handle_screen_query(request_id)
        elif route == ("POST", f"{API_PREFIX}/screen/scan"):
            self._handle_screen_scan(request_id)
        elif route == ("GET", f"{API_PREFIX}/screen/index/search"):
            self._handle_screen_search(request_id)
        elif route == ("GET", f"{API_PREFIX}/tools"):
            self._handle_tools_list(request_id)
        elif route == ("GET", f"{API_PREFIX}/tools/audit"):
            self._handle_tools_audit(request_id)
        elif self.command == "POST" and path.startswith(
                f"{API_PREFIX}/tools/") and path.endswith("/invoke"):
            name = path[len(f"{API_PREFIX}/tools/"):-len("/invoke")]
            self._handle_tool_invoke(request_id, name)
        elif self.command == "POST" and path.startswith(
                f"{API_PREFIX}/confirmations/"):
            confirmation_id = path[len(f"{API_PREFIX}/confirmations/"):]
            self._handle_confirmation_decision(request_id, confirmation_id)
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
            # Phase 4: the degradation level IS the resource guard's
            # level, and the resources block is its snapshot. Without
            # a manager the honest fallback is level 0 / sampler none.
            "degradation_level": lanes.degradation_level if lanes is not None else 0,
            "resources": lanes.resources_payload() if lanes is not None else {
                "cpu_percent": None, "ram_percent": None, "gpu_percent": None,
                "level": 0, "level_since": None, "sampler": "none",
            },
            "domains": list(DOMAINS),
            # Honest capability surface: a lane is listed only when
            # its adapters are actually available on this machine;
            # tools come from the registry's own availability view.
            "capabilities": self._capabilities(lanes),
            "lanes": lanes.lanes_status() if lanes is not None else {},
        }
        self._send_json(200, body, request_id)

    def _handle_shutdown(self, request_id: str) -> None:
        self._send_json(200, {"status": "shutting_down"}, request_id)
        self.server.initiate_shutdown()

    def _capabilities(self, lanes: LaneManager | None) -> dict:
        capabilities = lanes.capabilities() if lanes is not None \
            else {"lanes": [], "tools": []}
        tools = self.server.tools
        if tools is not None:
            capabilities = dict(capabilities)
            capabilities["tools"] = tools.capability_names()
        return capabilities

    def _handle_panic(self, request_id: str) -> None:
        lanes = self.server.lanes
        body: dict = {"status": "ok", "lanes": {}}
        if lanes is not None:
            body["lanes"] = lanes.panic_stop()
        tools = self.server.tools
        if tools is not None:
            # PanicStop cuts tool execution too: pending
            # confirmations die and queued calls are dropped.
            body["tools"] = tools.panic_stop()
        self._send_json(200, body, request_id)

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

    # -- Lane C (Phase 4) ----------------------------------------------------

    def _lane_c_or_503(self, request_id: str):
        """The configured Lane C, or a 503 already sent (returns None)."""
        lanes = self.server.lanes
        if lanes is None or lanes.lane_c is None:
            self._send_json(503, _error("lane_unavailable", "no lanes configured"),
                            request_id)
            return None
        lane_c = lanes.lane_c
        if not lane_c.available:
            self._send_json(
                503,
                _error("lane_unavailable",
                       lane_c.unavailable_reason or "lane C unavailable"),
                request_id,
            )
            return None
        return lane_c

    def _handle_lane_c_start(self, request_id: str) -> None:
        lane_c = self._lane_c_or_503(request_id)
        if lane_c is None:
            return
        try:
            status = lane_c.start()
        except LaneUnavailableError as error:
            self._send_json(503, _error("lane_unavailable", str(error)), request_id)
            return
        self._send_json(200, {"status": "ok", "lane_c": status}, request_id)

    def _handle_lane_c_stop(self, request_id: str) -> None:
        lane_c = self._lane_c_or_503(request_id)
        if lane_c is None:
            return
        status = lane_c.stop()
        self._send_json(200, {"status": "ok", "lane_c": status}, request_id)

    def _handle_screen_scan(self, request_id: str) -> None:
        lane_c = self._lane_c_or_503(request_id)
        if lane_c is None:
            return
        try:
            scan = lane_c.scan_now(timeout_s=SCREEN_QUERY_TIMEOUT_S)
        except LaneUnavailableError as error:
            self._send_json(503, _error("lane_unavailable", str(error)), request_id)
            return
        except TimeoutError:
            self._send_json(
                503,
                _error("scan_timeout",
                       "a scan was already running and did not finish "
                       "within the request timeout"),
                request_id,
            )
            return
        self._send_json(200, {"status": "ok", "scan": scan}, request_id)

    def _handle_screen_search(self, request_id: str) -> None:
        lanes = self.server.lanes
        if lanes is None or lanes.lane_c is None:
            self._send_json(503, _error("lane_unavailable", "no lanes configured"),
                            request_id)
            return
        params = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
        query = (params.get("q") or [""])[0]
        if not query.strip():
            self._send_json(400, _error("bad_request", "query parameter q is required"),
                            request_id)
            return
        raw_limit = (params.get("limit") or ["20"])[0]
        try:
            limit = int(raw_limit)
        except ValueError:
            self._send_json(400, _error("bad_request", "limit must be an integer"),
                            request_id)
            return
        limit = max(1, min(limit, 100))
        # The index stays searchable even when capture/OCR are gone:
        # it is stored text, not a live adapter.
        results = lanes.lane_c.search_index(query, limit)
        self._send_json(
            200,
            {"status": "ok", "query": query, "total": len(results),
             "results": results},
            request_id,
        )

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

    # -- tool registry (Phase 3) -------------------------------------------

    def _handle_tools_list(self, request_id: str) -> None:
        tools = self.server.tools
        if tools is None:
            self._send_json(503, _error("tools_unavailable",
                                        "no tool registry configured"),
                            request_id)
            return
        self._send_json(200, {"status": "ok",
                              "tools": tools.list_tools()}, request_id)

    def _handle_tools_audit(self, request_id: str) -> None:
        tools = self.server.tools
        if tools is None:
            self._send_json(503, _error("tools_unavailable",
                                        "no tool registry configured"),
                            request_id)
            return
        limit = 50
        if "?" in self.path:
            for pair in self.path.split("?", 1)[1].split("&"):
                key, _, value = pair.partition("=")
                if key == "limit":
                    try:
                        limit = int(value)
                    except ValueError:
                        limit = 50
        self._send_json(200, {"status": "ok",
                              "entries": tools.audit.recent(limit)},
                        request_id)

    def _handle_tool_invoke(self, request_id: str, name: str) -> None:
        tools = self.server.tools
        if tools is None:
            self._send_json(503, _error("tools_unavailable",
                                        "no tool registry configured"),
                            request_id)
            return
        if not name or "/" in name:
            self._send_json(404, _error("not_found",
                                        f"no such tool route: {name!r}"),
                            request_id)
            return
        body = self._read_json_body()
        if body is None:
            self._send_json(400, _error("bad_request",
                                        "request body must be a JSON object"),
                            request_id)
            return
        if "params" not in body or \
                set(body) - {"params", "dry_run"}:
            self._send_json(400, _error(
                "bad_request",
                "body must be {params: object, dry_run?: boolean}"),
                request_id)
            return
        dry_run = body.get("dry_run", False)
        if not isinstance(dry_run, bool):
            self._send_json(400, _error("bad_request",
                                        "dry_run must be a boolean"),
                            request_id)
            return
        result = tools.invoke(name, body["params"], dry_run=dry_run)
        self._send_json(200, result, request_id)

    def _handle_confirmation_decision(self, request_id: str,
                                      confirmation_id: str) -> None:
        tools = self.server.tools
        if tools is None:
            self._send_json(503, _error("tools_unavailable",
                                        "no tool registry configured"),
                            request_id)
            return
        if not confirmation_id or "/" in confirmation_id:
            self._send_json(404, _error("not_found",
                                        "no such confirmation route"),
                            request_id)
            return
        body = self._read_json_body()
        if body is None or set(body) != {"decision"} or \
                body.get("decision") not in ("approve", "deny"):
            self._send_json(400, _error(
                "bad_request",
                "body must be {decision: 'approve'|'deny'}"), request_id)
            return
        result = tools.decide(confirmation_id,
                              approve=body["decision"] == "approve")
        if result is None:
            self._send_json(404, _error(
                "confirmation_not_found",
                f"no confirmation with id {confirmation_id!r}"), request_id)
            return
        error = result.get("error") or {}
        if error.get("code") == "confirmation_expired":
            self._send_json(410, result, request_id)
            return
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
