"""Application settings: env-first, optional TOML overlay. No hardcoded secrets."""
from __future__ import annotations

import os
from dataclasses import dataclass, field
from pathlib import Path


class ConfigError(ValueError):
    """Raised when configuration values are invalid."""


VALID_WAKE_MODES = ("always", "button")
VALID_VAD_BACKENDS = ("rms", "webrtcvad")


def _env_str(env: dict, name: str, default: str) -> str:
    v = env.get(name)
    return v if v not in (None, "") else default


def _env_float(env: dict, name: str, default: float) -> float:
    raw = env.get(name)
    if raw in (None, ""):
        return default
    try:
        return float(raw)
    except (ValueError, TypeError) as exc:
        raise ConfigError(f"{name} ist keine Zahl: {raw!r}") from exc


def _env_int(env: dict, name: str, default: int) -> int:
    raw = env.get(name)
    if raw in (None, ""):
        return default
    try:
        return int(raw)
    except (ValueError, TypeError) as exc:
        raise ConfigError(f"{name} ist keine Ganzzahl: {raw!r}") from exc


@dataclass(frozen=True)
class Settings:
    sample_rate: int = 16000
    frame_ms: int = 30

    # VAD
    vad_backend: str = "rms"
    vad_threshold: float = 450.0        # RMS energy threshold (int16)
    vad_ring_ms: int = 450              # silence tail before utterance end
    vad_max_utt_s: float = 12.0         # hard clip of one utterance

    # Wake word (transcript-based)
    wake_mode: str = "always"
    wake_phrase: str = "hey liveflow"
    wake_fuzzy: float = 0.62            # difflib ratio threshold
    wake_window_s: int = 120            # seconds gate stays open after wake

    # STT
    whisper_bin: str = "/opt/whisper.cpp/build/bin/whisper-cli"
    whisper_model: str = "/opt/whisper.cpp/models/ggml-base.bin"
    whisper_lang: str = "de"
    whisper_threads: int = 4
    stt_timeout_s: float = 15.0

    # TTS
    piper_bin: str = "piper"
    piper_voice: str = "~/.liveflow/voices/de_DE-thorsten-medium.onnx"
    piper_out_rate: int = 22050
    speaker_device: str = ""            # empty = ALSA default
    tts_max_chars: int = 400

    # GPIO push-to-talk (button mode)
    gpio_button_pin: int = 17

    extra: dict = field(default_factory=dict, repr=False, compare=False)


def load_settings(env: dict | None = None) -> Settings:
    """Build Settings from environment (LIVEFLOW_*) with sane Pi defaults.

    Raises ConfigError for unknown enum values so bad config fails fast at boot.
    """
    e = env if env is not None else os.environ
    s = Settings(
        sample_rate=_env_int(e, "LIVEFLOW_SAMPLE_RATE", 16000),
        frame_ms=_env_int(e, "LIVEFLOW_FRAME_MS", 30),
        vad_backend=_env_str(e, "LIVEFLOW_VAD_BACKEND", "rms"),
        vad_threshold=_env_float(e, "LIVEFLOW_VAD_THRESHOLD", 450.0),
        vad_ring_ms=_env_int(e, "LIVEFLOW_VAD_RING_MS", 450),
        vad_max_utt_s=_env_float(e, "LIVEFLOW_VAD_MAX_UTT_S", 12.0),
        wake_mode=_env_str(e, "LIVEFLOW_WAKE_MODE", "always"),
        wake_phrase=_env_str(e, "LIVEFLOW_WAKE_PHRASE", "hey liveflow"),
        wake_fuzzy=_env_float(e, "LIVEFLOW_WAKE_FUZZY", 0.62),
        wake_window_s=_env_int(e, "LIVEFLOW_WAKE_WINDOW_S", 120),
        whisper_bin=_env_str(e, "LIVEFLOW_WHISPER_BIN", "/opt/whisper.cpp/build/bin/whisper-cli"),
        whisper_model=_env_str(e, "LIVEFLOW_WHISPER_MODEL", "/opt/whisper.cpp/models/ggml-base.bin"),
        whisper_lang=_env_str(e, "LIVEFLOW_WHISPER_LANG", "de"),
        whisper_threads=_env_int(e, "LIVEFLOW_WHISPER_THREADS", 4),
        stt_timeout_s=_env_float(e, "LIVEFLOW_STT_TIMEOUT_S", 15.0),
        piper_bin=_env_str(e, "LIVEFLOW_PIPER_BIN", "piper"),
        piper_voice=_env_str(
            e,
            "LIVEFLOW_PIPER_VOICE",
            "~/.liveflow/voices/de_DE-thorsten-medium.onnx",
        ),
        piper_out_rate=_env_int(e, "LIVEFLOW_PIPER_RATE", 22050),
        speaker_device=_env_str(e, "LIVEFLOW_SPEAKER_DEVICE", ""),
        tts_max_chars=_env_int(e, "LIVEFLOW_TTS_MAX_CHARS", 400),
        gpio_button_pin=_env_int(e, "LIVEFLOW_GPIO_BUTTON_PIN", 17),
    )
    if s.wake_mode not in VALID_WAKE_MODES:
        raise ConfigError(
            f"LIVEFLOW_WAKE_MODE muss einer von {VALID_WAKE_MODES} sein, war: {s.wake_mode!r}"
        )
    if s.vad_backend not in VALID_VAD_BACKENDS:
        raise ConfigError(
            f"LIVEFLOW_VAD_BACKEND muss einer von {VALID_VAD_BACKENDS} sein, war: {s.vad_backend!r}"
        )
    if s.sample_rate < 8000 or s.sample_rate > 96000:
        raise ConfigError(f"LIVEFLOW_SAMPLE_RATE unplausibel: {s.sample_rate}")
    if s.wake_fuzzy <= 0.0 or s.wake_fuzzy >= 1.0:
        raise ConfigError(f"LIVEFLOW_WAKE_FUZZY muss in (0,1) liegen, war: {s.wake_fuzzy}")
    if s.tts_max_chars < 10:
        raise ConfigError(f"LIVEFLOW_TTS_MAX_CHARS zu klein: {s.tts_max_chars}")
    return s


def expand_path(p: str) -> Path:
    return Path(os.path.expanduser(p))
