"""Daemon entry point.

Startup sequence (plan SS5.2):
1. Resolve config from the environment (token, runtime dir, loopback).
2. Bind 127.0.0.1:0 (ephemeral port chosen by the OS).
3. Write the runtime discovery file (daemon.json: pid, port, start time).
4. Print exactly one machine-readable ready line to stdout (no token).
5. Serve until /v1/shutdown or SIGTERM/SIGINT; remove the runtime file.
"""

from __future__ import annotations

import json
import signal
import sys
import threading

from .api.server import DaemonServer
from .lanes.manager import LaneManager
from .registry.executor import ToolService
from .runtime.config import ConfigError, DaemonConfig
from .runtime.lifecycle import DaemonState, remove_runtime_file, write_runtime_file


def create_server(config: DaemonConfig, lanes: LaneManager | None = None,
                  tools: ToolService | None = None) -> DaemonServer:
    state = DaemonState()
    if lanes is None:
        lanes = LaneManager.from_env(config.runtime_dir)
    if tools is None:
        # The tool service shares the lanes' event hub so
        # confirmation.requested events reach the app on the same
        # stream as the vision events.
        tools = ToolService.from_env(config.runtime_dir, hub=lanes.hub)
    server = DaemonServer(config, state, lanes=lanes, tools=tools)
    state.port = server.port
    return server


def main(argv: list[str] | None = None) -> int:
    try:
        config = DaemonConfig.from_env()
    except ConfigError as error:
        print(f"liveflow-daemon: {error}", file=sys.stderr)
        return 2

    server = create_server(config)
    state = server.state
    write_runtime_file(config.runtime_dir, state)

    def _signal_shutdown(signum, frame) -> None:  # noqa: ANN001 - signal API
        threading.Thread(target=server.shutdown, daemon=True).start()

    for sig in (signal.SIGTERM, signal.SIGINT):
        try:
            signal.signal(sig, _signal_shutdown)
        except (ValueError, OSError):
            pass  # not the main thread / unsupported on this platform

    # One ready line for the supervisor and for humans in dev mode.
    print(
        json.dumps(
            {
                "event": "daemon.ready",
                "pid": state.pid,
                "port": state.port,
                "host": config.host,
            }
        ),
        flush=True,
    )
    try:
        server.serve_forever(poll_interval=0.1)
    finally:
        remove_runtime_file(config.runtime_dir)
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
