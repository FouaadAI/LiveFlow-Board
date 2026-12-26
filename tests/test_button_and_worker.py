"""Push-to-talk button + thread worker test."""
import builtins
import queue
import types

import numpy as np
import pytest

from liveflow.config import Settings
from liveflow.orchestrator import LiveFlowApp
from liveflow.vad import VoiceActivityDetector
from liveflow.wake_word import ButtonListener, WakeGate
from tests.conftest import FakeSTT, FakeTTS, FakeWavWriter, sine_frame


def test_button_listener_without_gpio():
    b = ButtonListener(pin=17)
    ok = b.start()
    assert ok is False
    assert b.pressed is False
    b.stop()


def test_button_listener_fake_gpio(monkeypatch):
    """Fake gpiozero module to exercise press/release wiring."""
    fake_mod = types.ModuleType("gpiozero")

    class FakeButton:
        def __init__(self, pin, hold_time=0, pull_up=True):
            self.when_pressed = None
            self.when_released = None

        def close(self):
            pass

    fake_mod.Button = FakeButton
    real_import = builtins.__import__

    def fake_import(name, *a, **kw):
        if name == "gpiozero":
            return fake_mod
        return real_import(name, *a, **kw)
    monkeypatch.setattr(builtins, "__import__", fake_import)
    b = ButtonListener(pin=17)
    assert b.start() is True
    b._press()
    assert b.pressed is True
    b._release()
    assert b.pressed is False
    b.stop()


def test_worker_thread_processes_frames():
    """Integration: submit_frame -> process_frame with real VAD, fake STT/TTS."""
    s = Settings(wake_mode="always", wake_phrase="hey liveflow")
    vad = VoiceActivityDetector(sample_rate=16000, frame_ms=30, threshold=100.0,
                                ring_ms=300, max_utt_s=6.0)
    app = LiveFlowApp(settings=s, vad=vad, wake=WakeGate(s.wake_phrase, 0.62, 60),
                      stt=FakeSTT(["hey liveflow", "wie spät ist es"]),
                      tts=FakeTTS(), wav_writer=FakeWavWriter())

    speech = sine_frame(440).tobytes()
    silence = sine_frame(None).tobytes()
    for _ in range(25):
        app.submit_frame(speech)
    for _ in range(12):
        app.submit_frame(silence)
    drained = 0
    while True:
        try:
            f = app._frame_queue.get_nowait()
        except queue.Empty:
            break
        app.process_frame(f)
        drained += 1
    assert drained == 37
    assert app.stats["utterances"] >= 1
    assert app.stats["transcripts"] >= 1
    # wake phrase opens gate, not dispatched -> nothing spoken yet
    assert app.tts.spoken == []


def test_vad_paused_during_speak():
    s = Settings(wake_mode="always")
    vad = VoiceActivityDetector()
    app = LiveFlowApp(settings=s, vad=vad, wake=WakeGate("hey liveflow", 0.62, 60),
                      stt=FakeSTT([]), tts=FakeTTS(), wav_writer=FakeWavWriter())
    assert app.vad_push_paused() is False
    app._speaking.set()
    assert app.vad_push_paused() is True
    app._speaking.clear()
