"""Daemon lifecycle state and the runtime discovery file (daemon.json).

The supervisor (app side) learns the daemon's ephemeral port from this
file; the file never contains the session token. It is written
atomically (temp file + os.replace) so a reader never sees a torn
write, and removed on clean shutdown.
"""

from __future__ import annotations

import json
import os
import time
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path

from .. import PROTOCOL_VERSION, __version__

RUNTIME_FILE_NAME = "daemon.json"


def _utc_now_iso() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")


@dataclass
class DaemonState:
    """Mutable per-process state shared by the API handlers."""

    pid: int = field(default_factory=os.getpid)
    started_epoch: float = field(default_factory=time.time)
    started_at: str = field(default_factory=_utc_now_iso)
    port: int = 0
    shutting_down: bool = False

    @property
    def uptime_s(self) -> float:
        return max(0.0, time.time() - self.started_epoch)

    def runtime_payload(self) -> dict:
        """The exact daemon.json shape the app supervisor consumes."""
        return {
            "pid": self.pid,
            "port": self.port,
            "started_at": self.started_at,
            "started_epoch": self.started_epoch,
            "protocol": PROTOCOL_VERSION,
            "version": __version__,
        }


def write_runtime_file(runtime_dir: Path, state: DaemonState) -> Path:
    runtime_dir.mkdir(parents=True, exist_ok=True)
    target = runtime_dir / RUNTIME_FILE_NAME
    tmp = runtime_dir / (RUNTIME_FILE_NAME + ".tmp")
    tmp.write_text(json.dumps(state.runtime_payload(), indent=2), encoding="utf-8")
    try:
        os.chmod(tmp, 0o600)  # POSIX tightening; Windows ACLs come from the profile dir.
    except OSError:
        pass
    os.replace(tmp, target)
    return target


def remove_runtime_file(runtime_dir: Path) -> None:
    try:
        (runtime_dir / RUNTIME_FILE_NAME).unlink(missing_ok=True)
    except OSError:
        pass
