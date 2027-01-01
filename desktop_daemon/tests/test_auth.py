"""Auth contract: without a valid token there is no answer but 401."""

from __future__ import annotations

from conftest import TEST_TOKEN, http_request


def test_health_without_token_is_401(daemon):
    status, body = http_request(daemon.port, "GET", "/v1/health")
    assert status == 401
    assert body["error"]["code"] == "unauthorized"
    assert body["request_id"]


def test_health_with_wrong_token_is_401(daemon):
    status, body = http_request(daemon.port, "GET", "/v1/health", token="x" * 64)
    assert status == 401
    assert body["error"]["code"] == "unauthorized"


def test_status_without_token_is_401(daemon):
    status, _ = http_request(daemon.port, "GET", "/v1/status")
    assert status == 401


def test_shutdown_without_token_is_401_and_daemon_survives(daemon):
    status, _ = http_request(daemon.port, "POST", "/v1/shutdown")
    assert status == 401
    ok, body = http_request(daemon.port, "GET", "/v1/health", token=TEST_TOKEN)
    assert ok == 200
    assert body["status"] == "ok"


def test_non_bearer_authorization_is_401(daemon):
    status, _ = http_request(
        daemon.port, "GET", "/v1/health",
        headers={"Authorization": f"Token {TEST_TOKEN}"},
    )
    assert status == 401


def test_valid_token_gets_health(daemon):
    status, body = http_request(daemon.port, "GET", "/v1/health", token=TEST_TOKEN)
    assert status == 200
    assert body["status"] == "ok"
    assert body["protocol"] == 1


def test_unknown_route_is_structured_404(daemon):
    status, body = http_request(daemon.port, "GET", "/v1/bogus", token=TEST_TOKEN)
    assert status == 404
    assert body["error"]["code"] == "not_found"


def test_request_id_is_echoed(daemon):
    status, body = http_request(
        daemon.port, "GET", "/v1/health", token=TEST_TOKEN,
        headers={"X-Request-Id": "req-123"},
    )
    assert status == 200
    assert body["request_id"] == "req-123"
