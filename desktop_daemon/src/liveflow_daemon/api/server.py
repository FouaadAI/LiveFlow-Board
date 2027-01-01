"""Loopback HTTP API for the LiveFlow desktop daemon (Phase 1 surface).

Routes (all under /v1, all require `Authorization: Bearer <token>`):
  GET  /v1/health    liveness + protocol/version/uptime
  GET  /v1/status    daemon state, degradation level, domains, capabilities
  POST /v1/shutdown  clean self-shutdown (removes the runtime file)

Contract rules (docs/liveflow_desktop_daemon.md):
- Without a valid token there is no response other than 401 - including
  for /v1/health. Unknown routes answer a structured 404, never an HTML
  error page.
- Every response is JSON and carries a top-level `request_id` (echoed
  from the X-Request-Id header when the client sends one).
- Errors are structured: {"error": {"code": ..., "message": ...}}.
- The token is never logged; request logging is limited to method,
  path and status code.
"""

from __future__ import annotations

import hmac
import json
import sys
import threading
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from .. import PROTOCOL_VERSION, __version__
from ..runtime.config import DaemonConfig
from ..runtime.events import DOMAINS
from ..runtime.lifecycle import DaemonState, remove_runtime_file

API_PREFIX = "/v1"


class DaemonServer(ThreadingHTTPServer):
    """Threading HTTP server bound to the loopback address only."""

    daemon_threads = True
    allow_reuse_address = False

    def __init__(self, config: DaemonConfig, state: DaemonState):
        self.config = config
        self.state = state
        super().__init__((config.host, 0), _Handler)

    @property
    def port(self) -> int:
        return int(self.server_address[1])

    def initiate_shutdown(self) -> None:
        """Begin a clean shutdown from a worker thread.

        BaseHTTPRequestHandler runs in its own thread; shutdown() must be
        called from a different thread than serve_forever().
        """
        if self.state.shutting_down:
            return
        self.state.shutting_down = True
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
        elif path.startswith(API_PREFIX + "/"):
            self._send_json(404, _error("not_found", f"no such route: {self.command} {path}"), request_id)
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
        self._send_json(
            200,
            {
                "status": "ok",
                "daemon": {
                    "version": __version__,
                    "pid": state.pid,
                    "started_at": state.started_at,
                    "uptime_s": round(state.uptime_s, 3),
                },
                # Resource-guard degradation levels 0-3 arrive with the
                # guard in Phase 4; Phase 1 has no lanes to degrade.
                "degradation_level": 0,
                "domains": list(DOMAINS),
                # Honest Phase 1 capability surface: no lanes, no tools yet.
                "capabilities": {"lanes": [], "tools": []},
            },
            request_id,
        )

    def _handle_shutdown(self, request_id: str) -> None:
        self._send_json(200, {"status": "shutting_down"}, request_id)
        self.server.initiate_shutdown()
