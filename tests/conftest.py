"""Shared fixtures: fake STT/TTS/VAD + tmp settings. No real hardware tests here."""
from __future__ import annotations

import numpy as np
import pytest

from liveflow.config import Settings
from liveflow.intents import Intent, IntentResult, IntentRegistry


@pytest.fixture()
def settings() -> Settings:
    return Settings()


class FakeSTT:
    """Returns scripted transcripts in order."""

    def __init__(self, transcripts):
        self._transcripts = list(transcripts)
        self.calls: list = []

    def transcribe(self, wav_path) -> str | None:
        self.calls.append(wav_path)
        return self._transcripts.pop(0) if self._transcripts else None


class FakeTTS:
    def __init__(self):
        self.spoken: list[str] = []

    def speak(self, text: str) -> bool:
        self.spoken.append(text)
        return True


class FakeVAD:
    """Emits scripted utterances."""

    def __init__(self, utterances):
        self._utterances = list(utterances)
        self._idx = 0

    def push(self, frame):
        return None

    def reset(self):
        pass

    def next_utterance(self):
        if self._idx < len(self._utterances):
            u = self._utterances[self._idx]
            self._idx += 1
            return u
        return None


class FakeWavWriter:
    def __init__(self):
        self.paths = []

    def write(self, samples):
        p = f"/tmp/fake_{len(self.paths)}.wav"
        self.paths.append((p, samples))
        import pathlib
        return pathlib.Path(p)


class EchoLower(Intent):
    name = "echo_lower"

    def matches(self, text):
        return "echo" in text.lower()

    def handle(self, text):
        return IntentResult(text=f"Echo: {text}")


@pytest.fixture()
def registry() -> IntentRegistry:
    reg = IntentRegistry()
    reg.register(EchoLower(), priority=5)
    return reg


def sine_frame(freq: int | None, n: int = 480, amp: float = 3000.0, rate: int = 16000) -> np.ndarray:
    """Generate one int16 frame: freq None -> silence."""
    if freq is None:
        return np.zeros(n, dtype=np.int16)
    t = np.arange(n) / rate
    return (np.sin(2 * np.pi * freq * t) * amp).astype(np.int16)
