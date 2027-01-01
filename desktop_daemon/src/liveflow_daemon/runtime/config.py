"""Daemon configuration, resolved exclusively from environment variables.

Security contract (plan SS4 / SS5.2):
- The session token arrives ONLY via the environment of the spawned
  process (never as a CLI argument - process lists are readable, never
  in a file, never in logs).
- The bind host is hard-pinned to the loopback address. A non-loopback
  value in LIVEFLOW_DAEMON_HOST aborts startup (fail-closed) instead of
  silently widening the bind.
"""

from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path

ENV_TOKEN = "LIVEFLOW_DAEMON_TOKEN"
ENV_RUNTIME_DIR = "LIVEFLOW_DAEMON_RUNTIME_DIR"
ENV_HOST = "LIVEFLOW_DAEMON_HOST"

LOOPBACK_HOST = "127.0.0.1"

#: The app generates 32 random bytes (64 hex chars) per daemon start.
#: Anything shorter is treated as a configuration error, not a token.
MIN_TOKEN_LENGTH = 32


class ConfigError(Exception):
    """Raised when the daemon environment is missing or unsafe."""


@dataclass(frozen=True)
class DaemonConfig:
    token: str
    runtime_dir: Path
    host: str = LOOPBACK_HOST

    @classmethod
    def from_env(cls, env: dict[str, str] | None = None) -> "DaemonConfig":
        env = os.environ if env is None else env

        token = env.get(ENV_TOKEN, "")
        if len(token) < MIN_TOKEN_LENGTH:
            raise ConfigError(
                f"{ENV_TOKEN} is missing or shorter than {MIN_TOKEN_LENGTH} "
                "characters; the daemon refuses to start without a real "
                "session token."
            )

        runtime_dir_raw = env.get(ENV_RUNTIME_DIR, "").strip()
        if not runtime_dir_raw:
            raise ConfigError(
                f"{ENV_RUNTIME_DIR} is not set; the daemon needs a runtime "
                "directory for its daemon.json discovery file."
            )

        host = env.get(ENV_HOST, LOOPBACK_HOST).strip() or LOOPBACK_HOST
        if host != LOOPBACK_HOST:
            raise ConfigError(
                f"{ENV_HOST}={host!r} rejected: the daemon binds to "
                f"{LOOPBACK_HOST} only (loopback-only security model)."
            )

        return cls(token=token, runtime_dir=Path(runtime_dir_raw), host=host)
