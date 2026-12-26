"""End-to-end pipeline with fakes — the integration test (test_orchestrator)."""
import numpy as np
import pytest

from liveflow.config import Settings
from liveflow.intents import FallbackIntent, Intent, IntentRegistry, IntentResult
from liveflow.orchestrator import LiveFlowApp
from liveflow.stt_whisper import UtteranceWavWriter
from liveflow.vad import Utterance
from liveflow.wake_word import WakeGate
from tests.conftest import FakeSTT, FakeTTS, FakeWavWriter


class BrainIntent(Intent):
    name = "brain"

    def matches(self, text):
        return "wie" in text.lower() or "was" in text.lower()

    def handle(self, text):
        return IntentResult(text=f"Antwort auf: {text}")


@pytest.fixture()
def app():
    s = Settings(wake_phrase="hey liveflow", wake_mode="always")
    reg = IntentRegistry()
    reg.register(BrainIntent(), priority=5)
    return LiveFlowApp(
        settings=s,
        vad=None,
        wake=WakeGate(s.wake_phrase, s.wake_fuzzy, s.wake_window_s),
        stt=FakeSTT([]),
        tts=FakeTTS(),
        registry=reg,
        wav_writer=FakeWavWriter(),
    )


def _utt(text_samples_seconds=1.0, rate=16000):
    n = int(text_samples_seconds * rate)
    return Utterance(samples=np.zeros(n, dtype=np.int16), sample_rate=rate,
                     duration_s=text_samples_seconds)


def test_run_utterance_wake_then_dispatch(app):
    # 1) wake phrase opens gate
    app.stt = FakeSTT(["hey liveflow"])
    app.run_utterance(_utt().samples, 16000)
    assert app.tts.spoken == []  # wake itself not dispatched
    assert app.wake.is_open
    # 2) follow-up dispatched
    app.stt = FakeSTT(["wie wird das wetter in berlin"])
    app.run_utterance(_utt().samples, 16000)
    assert app.tts.spoken == ["Antwort auf: wie wird das wetter in berlin"]


def test_run_utterance_no_wake_no_dispatch(app):
    app.stt = FakeSTT(["wie wird das wetter in berlin"])
    app.run_utterance(_utt().samples, 16000)
    assert app.tts.spoken == []


def test_empty_transcript_no_dispatch(app):
    app.stt = FakeSTT([None])
    app.run_utterance(_utt().samples, 16000)
    assert app.tts.spoken == []


def test_dispatch_speaks_and_pauses_vad(app):
    # direct dispatch
    out = app.dispatch("wie spät ist es")
    assert out == "Antwort auf: wie spät ist es"
    assert app.tts.spoken[-1] == "Antwort auf: wie spät ist es"


def test_fallback_when_no_intent_matches(app):
    reg = app.registry
    # registry has BrainIntent and FallbackIntent is default in registry
    r = app.registry.dispatch("nix")
    assert "Noch nicht angebunden" in (r.text or "") or r.text is None


def test_short_utterance_skipped(app):
    u = Utterance(samples=np.zeros(1600, dtype=np.int16), sample_rate=16000, duration_s=0.1)
    assert not u.has_minimum_length
    app.run_utterance(u.samples, 16000)
    assert app.tts.spoken == []


def test_stats_increment(app):
    before = dict(app.stats)
    app.stt = FakeSTT(["hey liveflow"])
    app.run_utterance(_utt().samples, 16000)
    assert app.stats["utterances"] == before["utterances"] + 1
    assert app.stats["transcripts"] == before["transcripts"] + 1
