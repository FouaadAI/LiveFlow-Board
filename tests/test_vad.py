import numpy as np
import pytest

from liveflow.vad import VoiceActivityDetector
from tests.conftest import sine_frame


@pytest.fixture()
def vad() -> VoiceActivityDetector:
    return VoiceActivityDetector(sample_rate=16000, frame_ms=30, threshold=450.0,
                                 ring_ms=450, max_utt_s=12.0)


def test_idle_silence_keeps_idle(vad):
    for _ in range(10):
        assert vad.push(sine_frame(None)) is None
    assert vad.state == "idle"


def test_speech_then_silence_emits_utterance(vad):
    for _ in range(16):
        out = vad.push(sine_frame(440))
        assert out is None
    assert vad.state == "speech"
    # tail 450 ms at 30 ms/frame = 15 silent frames; emission on the 15th
    emitted = [u for u in (vad.push(sine_frame(None)) for _ in range(16)) if u is not None]
    assert len(emitted) == 1
    out = emitted[0]
    assert out.sample_rate == 16000
    dur = out.samples.size / 16000
    assert 0.6 < dur < 1.5
    assert vad.state == "idle"
    assert out.has_minimum_length


def test_min_length_reject_chirps(vad):
    vad.push(sine_frame(440))
    out = None
    for _ in range(20):
        out = vad.push(sine_frame(None))
    if out is not None:
        assert not out.has_minimum_length


def test_reset_clears_state(vad):
    vad.push(sine_frame(440))
    assert vad.state == "speech"
    vad.reset()
    assert vad.state == "idle"


def test_max_utt_clip(vad):
    vad.max_samples = 3 * vad.frame_samples
    emitted = [u for u in (vad.push(sine_frame(440)) for _ in range(10)) if u is not None]
    assert emitted and emitted[0].samples.size == 3 * vad.frame_samples


def test_invalid_sample_rate():
    with pytest.raises(ValueError):
        VoiceActivityDetector(sample_rate=0)


def test_energy_threshold_detection():
    v = VoiceActivityDetector(sample_rate=16000, frame_ms=30, threshold=100.0,
                              ring_ms=300, max_utt_s=5)
    quiet = np.full(480, 5, dtype=np.int16)
    loud = np.full(480, 2000, dtype=np.int16)
    assert v.push(quiet) is None
    assert v.push(loud) is None  # speech begins
    emitted = [u for u in (v.push(quiet) for _ in range(12)) if u is not None]
    assert emitted  # ring 300 ms = 10 frames 
