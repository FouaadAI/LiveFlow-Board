"""LiveFlow desktop daemon (own component, NOT part of the Python core).

Loopback-only local daemon for the LiveFlow Windows desktop shell.
Phase 1 scope: lifecycle (bind 127.0.0.1:0, runtime file), session-token
auth, /v1/health, /v1/status, /v1/shutdown. Phase 2 adds Lane A
(camera) and Lane B (screen/ROI) behind lazily-loaded vision adapters,
the WebSocket event stream and /v1/panic. Phase 3 adds the tool
registry + policy gate (registry/): classified tools, a 60-second
app-side confirmation flow for side effects, an audit log and
/v1/tools + /v1/confirmations routes. The Lane C scanner arrives in
Phase 4 (see docs/liveflow_desktop_daemon.md).
"""

__version__ = "0.3.0"

#: Wire protocol version; the REST surface lives under /v1/.
PROTOCOL_VERSION = 1
