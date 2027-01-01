"""LiveFlow desktop daemon (own component, NOT part of the Python core).

Loopback-only local daemon for the LiveFlow Windows desktop shell.
Phase 1 scope: lifecycle (bind 127.0.0.1:0, runtime file), session-token
auth, /v1/health, /v1/status, /v1/shutdown. Vision lanes and the tool
registry arrive in later phases (see docs/liveflow_desktop_daemon.md).
"""

__version__ = "0.1.0"

#: Wire protocol version; the REST surface lives under /v1/.
PROTOCOL_VERSION = 1
