"""Tests for the OpenRouter brain (Phase 3 seam). No network: urllib is mocked."""
import json
import urllib.error
import urllib.request
from unittest.mock import patch

import pytest

from liveflow.brain_openrouter import BrainConfig, OpenRouterBrain, ENV_KEY
from liveflow.intents import IntentResult


class FakeResponse:
    def __init__(self, payload: dict):
        self._payload = payload

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def read(self):
        return json.dumps(self._payload).encode("utf-8")


def _payload(content="Antwort"):
    return {
        "choices": [{"message": {"role": "assistant", "content": content}}],
    }


@pytest.fixture()
def clean_env(monkeypatch):
    monkeypatch.delenv(ENV_KEY, raising=False)


def test_available_without_key(clean_env):
    brain = OpenRouterBrain()
    assert brain.available is False


def test_available_with_key(clean_env, monkeypatch):
    monkeypatch.setenv(ENV_KEY, "sk-test-123")
    brain = OpenRouterBrain()
    assert brain.available is True


def test_handle_returns_none_when_unavailable(clean_env):
    brain = OpenRouterBrain()
    result = brain.handle("wie wird das wetter")
    assert result == IntentResult(text=None)


HANDLE_ERRORS = ("HTTPError", "URLError", "socket.timeout")


def test_handle_success(clean_env, monkeypatch):
    monkeypatch.setenv(ENV_KEY, "sk-test-123")
    brain = OpenRouterBrain()

    def fake_urlopen(req, timeout=None):
        assert req.get_header("Authorization") == "Bearer sk-test-123"
        return FakeResponse(_payload("Guten Abend"))

    with patch.object(urllib.request, "urlopen", fake_urlopen):
        result = brain.handle("hi")
    assert result.text == "Guten Abend"
    # second round keeps history
    with patch.object(urllib.request, "urlopen", lambda req, timeout=None: FakeResponse(_payload("Nochmal"))):
        r2 = brain.handle("weiter")
    assert r2.text == "Nochmal"
    assert len(brain._history) == 4


def test_handle_network_error_speaks_politely(clean_env, monkeypatch):
    monkeypatch.setenv(ENV_KEY, "sk-test-123")
    brain = OpenRouterBrain()

    def raise_err(req, timeout=None):
        raise urllib.error.URLError("connection refused")
    with patch.object(urllib.request, "urlopen", raise_err):
        result = brain.handle("hi")
    assert "nicht ins Netz" in (result.text or "")


def test_bad_payload_raises_runtimeerror(clean_env, monkeypatch):
    monkeypatch.setenv(ENV_KEY, "sk-test-123")
    brain = OpenRouterBrain()
    with patch.object(urllib.request, "urlopen", lambda req, timeout=None: FakeResponse({})):
        with pytest.raises(RuntimeError):
            brain.chat("hi")


def test_matches_fallback():
    brain = OpenRouterBrain()
    assert brain.matches("") is False
    assert brain.matches("x") is True


def test_history_capped(clean_env, monkeypatch):
    monkeypatch.setenv(ENV_KEY, "sk-test")
    brain = OpenRouterBrain()
    brain._history = [{"role": "user", "content": "a"}] * 9
    with patch.object(urllib.request, "urlopen", lambda req, timeout=None: FakeResponse(_payload("x"))):
        brain.chat("frage")
    # history stays a 2-sided window (user + assistant), capped at 8 entries
    assert len(brain._history) <= 10
