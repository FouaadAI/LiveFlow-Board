"""Config contract: token + runtime dir are mandatory, read from env only."""

from __future__ import annotations

import pytest

from liveflow_daemon.runtime.config import ConfigError, DaemonConfig


def _env(tmp_path, **overrides):
    env = {
        "LIVEFLOW_DAEMON_TOKEN": "a" * 64,
        "LIVEFLOW_DAEMON_RUNTIME_DIR": str(tmp_path),
    }
    env.update(overrides)
    return env


def test_config_ok(tmp_path):
    config = DaemonConfig.from_env(_env(tmp_path))
    assert config.host == "127.0.0.1"
    assert config.runtime_dir == tmp_path


def test_missing_token_rejected(tmp_path):
    env = _env(tmp_path)
    del env["LIVEFLOW_DAEMON_TOKEN"]
    with pytest.raises(ConfigError):
        DaemonConfig.from_env(env)


def test_short_token_rejected(tmp_path):
    with pytest.raises(ConfigError):
        DaemonConfig.from_env(_env(tmp_path, LIVEFLOW_DAEMON_TOKEN="short"))


def test_missing_runtime_dir_rejected(tmp_path):
    env = _env(tmp_path)
    del env["LIVEFLOW_DAEMON_RUNTIME_DIR"]
    with pytest.raises(ConfigError):
        DaemonConfig.from_env(env)
