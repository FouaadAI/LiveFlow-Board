"""Voice activity detection: RMS energy VAD frame state machine.

Pure numpy logic, no hardware — fully unit-testable (see tests/test_vad.py).
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import NamedTuple

import numpy as np


class VADState:
    IDLE = "idle"
    SPEAKING = "speech"
    TAIL = "tail"


class VADFrame(NamedTuple):
    is_speech: bool
    energy_rms: float


class FrameVAD:
    """Frame-level energy VAD with adaptive noise floor."""

    def __init__(self, threshold: float = 450.0, noise_factor: float = 1.6):
        self.base_threshold = threshold
        self.noise_factor = noise_factor
        self.noise_floor = threshold * 0.5

    def frame_ok(self, chunk: np.ndarray) -> VADFrame:
        chunk = np.asarray(chunk, dtype=np.float32)
        rms = float(np.sqrt(np.mean(np.square(chunk)))) if chunk.size else 0.0
        # adaptive floor: slowly track quiet background
        if rms < self.noise_floor:
            self.noise_floor = 0.95 * self.noise_floor + 0.05 * rms
        threshold = max(self.base_threshold, self.noise_floor * self.noise_factor)
        return VADFrame(is_speech=rms >= threshold, energy_rms=rms)


@dataclass
class Utterance:
    samples: np.ndarray          # int16 samples, sample_rate from settings
    sample_rate: int
    duration_s: float

    @property
    def has_minimum_length(self) -> bool:
        return self.duration_s >= 0.4


class VoiceActivityDetector:
    """State machine: idle -> speech -> tail(silence) -> emits Utterance.

    push() consumes one frame (int16 samples) and returns an Utterance
    when the tail expires (or max length clips).
    """

    def __init__(
        self,
        sample_rate: int = 16000,
        frame_ms: int = 30,
        threshold: float = 450.0,
        ring_ms: int = 450,
        max_utt_s: float = 12.0,
    ):
        if sample_rate <= 0:
            raise ValueError("sample_rate must be positive")
        self.sample_rate = sample_rate
        self.frame_samples = max(1, sample_rate * frame_ms // 1000)
        self.vad = FrameVAD(threshold=threshold)
        self.ring_frames = max(1, sample_rate * ring_ms // 1000 // self.frame_samples)
        self.max_samples = int(max_utt_s * sample_rate)
        self._state = VADState.IDLE
        self._buffer: list[np.ndarray] = []
        self._tail = 0

    @property
    def state(self) -> str:
        return self._state

    def reset(self) -> None:
        self._state = VADState.IDLE
        self._buffer.clear()
        self._tail = 0

    def push(self, frame: np.ndarray) -> Utterance | None:
        """Feed one audio frame (int16 numpy array). Returns Utterance at end of speech."""
        frame = np.asarray(frame, dtype=np.int16)
        if frame.size == 0:
            return None
        result = self.vad.frame_ok(frame.astype(np.float32))
        emitted: Utterance | None = None

        if self._state == VADState.IDLE:
            if result.is_speech:
                self._state = VADState.SPEAKING
                self._buffer = [frame]
                self._tail = 0
        elif self._state == VADState.SPEAKING:
            self._buffer.append(frame)
            if result.is_speech:
                self._tail = 0
            else:
                self._tail += 1
            if self._tail >= self.ring_frames or self._buffered_samples() >= self.max_samples:
                emitted = self._finish()
        return emitted

    def _buffered_samples(self) -> int:
        return sum(f.size for f in self._buffer)

    def _finish(self) -> Utterance:
        samples = np.concatenate(self._buffer) if self._buffer else np.zeros(0, dtype=np.int16)
        self.reset()
        dur = samples.size / self.sample_rate
        return Utterance(samples=samples, sample_rate=self.sample_rate, duration_s=dur)
