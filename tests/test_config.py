import pytest

from liveflow.config import ConfigError, Settings, load_settings


@pytest.fixture()
def monkeypatch_env(monkeypatch):
    """Isolated LIVEFLOW_* env per test."""
    import os
    saved = {k: os.environ.get(k) for k in list(os.environ) if k.startswith("LIVEFLOW_")}
    for k in list(os.environ):
        if k.startswith("LIVEFLOW_"):
            monkeypatch.delenv(k, raising=False)
    yield
    for k, v in saved.items():
        if v is None:
            os.environ.pop(k, None)
        else:
            os.environ[k] = v


def test_defaults(monkeypatch_env):
    s = load_settings(env={})
    assert s.wake_phrase == "hey liveflow"
    assert s.whisper_lang == "de"
    assert s.vad_backend == "rms"


def test_env_overrides(monkeypatch_env):
    s = load_settings(env={"LIVEFLOW_WAKE_PHRASE": " Computer!", "LIVEFLOW_VAD_THRESHOLD": "600.5"})
    assert s.wake_phrase == " Computer!"
    assert s.vad_threshold == pytest.approx(600.5)


def test_invalid_wake_mode(monkeypatch_env):
    with pytest.raises(ConfigError):
        load_settings(env={"LIVEFLOW_WAKE_MODE": "nix"})


def test_invalid_vad_backend(monkeypatch_env):
    with pytest.raises(ConfigError):
        load_settings(env={"LIVEFLOW_VAD_BACKEND": "energy"})


def test_invalid_rate(monkeypatch_env):
    with pytest.raises(ConfigError):
        load_settings(env={"LIVEFLOW_SAMPLE_RATE": "abc"})


def test_fuzzy_bounds(monkeypatch_env):
    with pytest.raises(ConfigError):
        load_settings(env={"LIVEFLOW_WAKE_FUZZY": "1.5"})
    with pytest.raises(ConfigError):
        load_settings(env={"LIVEFLOW_WAKE_FUZZY": "0"})


def test_settings_frozen(monkeypatch_env):
    s = load_settings(env={})
    with pytest.raises(Exception):
        s.wake_phrase = "x"  # type: ignore


def test_env_int_invalid(monkeypatch_env):
    with pytest.raises(ConfigError):
        load_settings(env={"LIVEFLOW_SAMPLE_RATE": "abcde"})


def test_env_float_invalid(monkeypatch_env):
    with pytest.raises(ConfigError):
        load_settings(env={"LIVEFLOW_VAD_THRESHOLD": "much"})
