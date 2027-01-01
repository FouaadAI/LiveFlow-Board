"""Loopback-bind contract: the daemon never listens anywhere else."""

from __future__ import annotations

import socket

import pytest

from liveflow_daemon.runtime.config import ConfigError, DaemonConfig


def test_server_binds_loopback_only(daemon):
    host, _port = daemon.server_address
    assert host == "127.0.0.1"


def test_server_uses_ephemeral_port(daemon):
    # Port 0 was requested; the OS assigned a real, non-zero port.
    assert daemon.port > 0


def test_config_rejects_non_loopback_host(tmp_path):
    env = {
        "LIVEFLOW_DAEMON_TOKEN": "t" * 64,
        "LIVEFLOW_DAEMON_RUNTIME_DIR": str(tmp_path),
        "LIVEFLOW_DAEMON_HOST": "0.0.0.0",
    }
    with pytest.raises(ConfigError):
        DaemonConfig.from_env(env)


def test_config_rejects_lan_host(tmp_path):
    env = {
        "LIVEFLOW_DAEMON_TOKEN": "t" * 64,
        "LIVEFLOW_DAEMON_RUNTIME_DIR": str(tmp_path),
        "LIVEFLOW_DAEMON_HOST": "192.168.1.10",
    }
    with pytest.raises(ConfigError):
        DaemonConfig.from_env(env)


def test_daemon_not_reachable_on_external_interface(daemon):
    """Connecting via a non-loopback local address must fail."""
    external = None
    for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
        candidate = info[4][0]
        if not candidate.startswith("127."):
            external = candidate
            break
    if external is None:
        pytest.skip("no non-loopback IPv4 address on this machine")
    sock = socket.socket()
    sock.settimeout(2)
    try:
        result = sock.connect_ex((external, daemon.port))
        assert result != 0, "daemon answered on a non-loopback interface"
    finally:
        sock.close()
