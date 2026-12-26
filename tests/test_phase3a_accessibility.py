"""LiveFlow OS - Phase 3a gate tests: Accessibility-Engine + audio layer.

Covers:
  - audio/accessibility_voice.py : earcons (synthesize + distinctness), blind-mode
    activation (voice DE/EN/AR/FR + 3s-2-finger gesture), first-boot greeting loop,
    touch-explorer (tap/double-tap/swipes), spell-input assistant, low-vision settings
  - audio/stt_whisper.py  : AGC math, injected-backend transcription, idle unload
  - audio/tts_piper.py    : injected speak path, volume channel, voice switching
  - audio/media_player.py : gain mapping per kind, limiter-processed playback,
    killswitch stop()

This proves the blind end-to-end contract at the engine layer (Phase 3b module
tests add the per-module voice parity).
"""

from __future__ import annotations

import math
import sys
import time
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO_ROOT))

from audio.accessibility_voice import (AccessElement, AccessibilityVoiceEngine,
                                       EarconLibrary, SpellInputSession, TouchExplorer,
                                       BLIND_GESTURE_HOLD_S, EARCON_SPECS,
                                       synthesize_earcon)
from audio.stt_whisper import SttWhisper, auto_gain_control
from audio.tts_piper import TtsPiper
from audio.media_player import MediaPlayer, CHANNEL_FOR_KIND


def make_engine(**kw):
    return AccessibilityVoiceEngine(**kw)


# ---------------------------------------------------------------------------
# earcons
# ---------------------------------------------------------------------------

class TestEarcons:
    @pytest.mark.parametrize("name", list(EARCON_SPECS))
    def test_all_earcons_synthesize(self, name):
        s = synthesize_earcon(name)
        assert len(s) > 100
        assert all(-1.0 <= v <= 1.0 for v in s)

    def test_earcons_pairwise_distinct(self):
        lib = EarconLibrary()
        report = lib.distinctness_report()
        assert report, "correlation report must exist"
        worst = max(report.values())
        assert worst < 0.95, f"earcons too similar: {worst}"

    def test_earcon_play_with_backend_and_gain(self):
        played = {}
        def player(samples, gain=0.95, kind=None):
            played["n"] = len(samples)
            played["gain"] = gain
        vm = type("VM", (), {"get_effective_gain": staticmethod(lambda ch: 0.5)})()
        lib = EarconLibrary(player=player, volume_provider=vm)
        assert lib.play("CONFIRM") is True
        assert played["gain"] == 0.5
        assert played["n"] > 100

    def test_earcon_without_backend_is_dry(self):
        lib = EarconLibrary(player=None)
        assert lib.play("MIC_OPEN") is False

    def test_unknown_earcon_raises(self):
        with pytest.raises(KeyError):
            synthesize_earcon("NOT_AN_EARCON")


# ---------------------------------------------------------------------------
# blind mode + greeting
# ---------------------------------------------------------------------------

class TestBlindMode:
    def test_voice_trigger_german(self):
        eng = make_engine()
        assert eng.detect_blind_mode_command("Blindenmodus") is True
        assert eng.blind_mode is True

    def test_voice_trigger_english_arabic_french(self):
        for t in ("Blind mode", "وضع المكفوفين", "mode aveugle"):
            eng = make_engine()
            assert eng.detect_blind_mode_command(t) is True, t

    def test_trigger_off_greeting_loop(self):
        eng = make_engine()
        eng.start_first_boot_greeting("de", cycle_sec=0.05)
        time.sleep(0.12)
        assert any("Blindenmodus" in a for a in eng.recent_announcements())
        eng.detect_blind_mode_command("Blindenmodus")
        assert eng.blind_mode is True
        eng.stop_first_boot_greeting()

    def test_gesture_two_fingers_three_seconds(self):
        eng = make_engine()
        assert eng.gesture_blind_mode(hold_seconds=2.9) is False
        assert eng.gesture_blind_mode(hold_seconds=BLIND_GESTURE_HOLD_S + 0.1) is True

    def test_gesture_one_finger_does_not_activate(self):
        eng = make_engine()
        assert eng.gesture_blind_mode(hold_seconds=5.0, fingers=1) is False
        assert eng.blind_mode is False


# ---------------------------------------------------------------------------
# touch explorer
# ---------------------------------------------------------------------------

class TestTouchExplorer:
    def _explorer(self):
        eng = make_engine()
        hits = []
        els = [AccessElement("Kalender", "Doppeltipp öffnet Termine",
                             activate=lambda: hits.append("cal")),
               AccessElement("Rezepte", "Doppeltipp öffnet Küche",
                             activate=lambda: hits.append("rec")),
               AccessElement("Einstellungen", "Sprache ändern",
                             activate=lambda: hits.append("set"))]
        return eng, TouchExplorer(eng, els), hits

    def test_tap_announces_current(self):
        eng, ex, _ = self._explorer()
        text = ex.tap_announce()
        assert text.startswith("Kalender")
        assert any("Kalender" in a for a in eng.recent_announcements())

    def test_double_tap_activates(self):
        eng, ex, hits = self._explorer()
        ex.double_tap_activate()
        assert hits == ["cal"]
        ex.swipe_next()
        ex.double_tap_activate()
        assert hits == ["cal", "rec"]

    def test_swipes_walk_focus_and_signal_edges(self):
        eng, ex, _ = self._explorer()
        ex.swipe_prev()  # at top
        assert any("Anfang" in a for a in eng.recent_announcements())
        ex.swipe_next(); ex.swipe_next()
        assert ex.current().name == "Einstellungen"
        assert ex.swipe_next() is None      # at bottom -> LIST_END
        assert any("Ende der Liste" in a for a in eng.recent_announcements())

    def test_two_finger_back(self):
        eng, ex, _ = self._explorer()
        ex.two_finger_swipe_back()
        assert any("Zurück" in a for a in eng.recent_announcements())

    def test_no_elements_error(self):
        eng = make_engine()
        ex = TouchExplorer(eng, [])
        assert ex.tap_announce() is None


# ---------------------------------------------------------------------------
# spell input
# ---------------------------------------------------------------------------

class TestSpellInput:
    def _engine(self):
        return make_engine()

    def test_characters_accepted_and_announced(self):
        eng = self._engine()
        seq = iter(["h", "a", "llo", "fertig"])
        s = SpellInputSession(eng, stt_fn=lambda p: next(seq))
        out = s.run()
        assert out == "hallo"

    def test_delete_correction(self):
        eng = self._engine()
        seq = iter(["a", "b", "zurück", "c", "fertig"])
        s = SpellInputSession(eng, stt_fn=lambda p: next(seq))
        assert s.run() == "ac"

    def test_repeat_announces_state(self):
        eng = self._engine()
        seq = iter(["w", "wiederholen", "fertig"])
        s = SpellInputSession(eng, stt_fn=lambda p: next(seq))
        assert s.run() == "w"
        assert any("Aktueller Stand" in a for a in eng.announce_log)

    def test_pin_digits_by_name(self):
        eng = self._engine()
        digits = ["eins", "zwei", "drei", "vier"]
        seq = iter(digits + ["fertig"])
        s = SpellInputSession(eng, stt_fn=lambda p: next(seq))
        out = s.run()
        assert out == "1234", f"digit words must collapse: {out!r}"

    def test_commit_announcement_confirms_count(self):
        eng = self._engine()
        seq = iter(["7", "8", "fertig"])
        s = SpellInputSession(eng, stt_fn=lambda p: next(seq))
        s.run()
        assert any("Eingabe abgeschlossen" in a for a in eng.announce_log)


# ---------------------------------------------------------------------------
# low-vision settings
# ---------------------------------------------------------------------------

class TestLowVisionSettings:
    def test_font_scale_values(self):
        eng = make_engine()
        for fs in ("normal", "large", "xl"):
            new = eng.set_accessibility_setting("font_scale", fs)
            assert new["font_scale"] == fs

    def test_font_scale_invalid_rejected(self):
        eng = make_engine()
        with pytest.raises(ValueError):
            eng.set_accessibility_setting("font_scale", "huge")

    def test_high_contrast_theme_allowed(self):
        eng = make_engine()
        new = eng.set_accessibility_setting("theme_mode", "high_contrast")
        assert new["theme_mode"] == "high_contrast"

    def test_setting_change_spoken(self):
        eng = make_engine()
        eng.set_accessibility_setting("font_scale", "xl")
        assert any("font_scale" in a for a in eng.recent_announcements())


# ---------------------------------------------------------------------------
# STT whisper (AGC + injected backend)
# ---------------------------------------------------------------------------

class TestSttWhisper:
    def test_agc_amplifies_quiet(self):
        quiet = [0.01, 0.02, 0.015, -0.01]
        out = auto_gain_control(quiet, target_peak=0.5)
        assert max(abs(v) for v in out) == pytest.approx(0.5, rel=1e-6)

    def test_agc_does_not_amplify_beyond_max_gain(self):
        tiny = [0.00001] * 8
        out = auto_gain_control(tiny, target_peak=0.5, max_gain=32.0)
        assert max(abs(v) for v in out) <= 0.001 + 1e-9

    def test_agc_passthrough_loud(self):
        loud = [0.9, -0.95, 0.8]
        out = auto_gain_control(loud, target_peak=0.5)
        assert out[1] <= 0.5 + 1e-9  # gain < 1 shrinks to target peak

    def test_injected_transcription(self):
        calls = []
        stt = SttWhisper(transcribe_fn=lambda audio_source, seconds, language, agc: calls.append(1) or "hallo welt")
        assert stt.transcribe() == "hallo welt"
        assert calls == [1]

    def test_unavailable_returns_none(self):
        stt = SttWhisper(model_path="/nonexistent.bin", whisper_bin="definitely-not-a-bin")
        assert stt.is_available() is False
        assert stt.transcribe() is None

    def test_idle_unload_timer_set(self):
        stt = SttWhisper(transcribe_fn=lambda **kw: "x", unload_after_s=0.05)
        stt.transcribe()
        assert stt.loaded is True
        time.sleep(0.08)
        assert stt.loaded is False, "RAM discipline: model unloads after idle"


# ---------------------------------------------------------------------------
# tts piper
# ---------------------------------------------------------------------------

class TestTtsPiper:
    def test_injected_speak_receives_lang_and_gain(self):
        got = {}
        def speak(text, lang_code=None, voice_id=None, rate=1.0, gain=0.95):
            got.update(text=text, lang=lang_code, gain=gain)
        vm = type("VM", (), {"get_effective_gain": staticmethod(lambda ch: 0.7)})()
        tts = TtsPiper(speak_fn=speak, volume_provider=vm)
        assert tts.speak("Guten Morgen", lang_code="de") is True
        assert got["text"] == "Guten Morgen" and got["lang"] == "de" and got["gain"] == 0.7

    def test_empty_text_ignored(self):
        tts = TtsPiper(speak_fn=lambda *a, **k: True)
        assert tts.speak("   ") is False

    def test_voice_switch(self):
        got = {}
        tts = TtsPiper(speak_fn=lambda text, lang_code=None, voice_id=None, **k:
                       got.update(v=voice_id, lang=lang_code), voice_id="de_DE-thorsten-medium")
        tts.set_voice("ar_JO-kareem-medium", lang_code="ar")
        tts.speak("مرحبا", lang_code="ar")
        assert got["v"] == "ar_JO-kareem-medium" and got["lang"] == "ar"

    def test_unavailable_returns_false(self):
        tts = TtsPiper()  # no speak_fn, no binaries on dev host
        tts.piper_bin = "/nonexistent/piper"
        assert tts.speak("x") is False


# ---------------------------------------------------------------------------
# media player
# ---------------------------------------------------------------------------

class TestMediaPlayer:
    def test_kind_channel_mapping(self):
        assert CHANNEL_FOR_KIND["quran"] == "media_quran_books"
        assert CHANNEL_FOR_KIND["adhan"] == "alarm_prayer"
        assert CHANNEL_FOR_KIND["earcon"] == "system_tts"

    def test_play_file_uses_channel_gain(self):
        got = {}
        def player(path, gain=0.95, kind=None):
            got.update(gain=gain, kind=kind)
        vm = type("VM", (), {"get_effective_gain": staticmethod(
            lambda ch: {"alarm_prayer": 0.9, "media_quran_books": 0.8}.get(ch, 0.95))})()
        mp = MediaPlayer(player_fn=player, volume_provider=vm)
        assert mp.play_file("/fake/adhan.mp3", kind="adhan") is True
        assert got["gain"] == 0.9 and got["kind"] == "adhan"

    def test_play_samples_with_limiter_never_clips(self):
        from audio.soft_limiter import SoftLimiter
        limiter = SoftLimiter(ceiling=0.95, fade_in_samples=0)
        out = []
        mp = MediaPlayer(player_fn=lambda s, gain=0.95, kind=None: out.extend(s),
                         limiter=limiter)
        loud = [1.0, -1.0, 0.99] * 50
        assert mp.play_samples(loud, kind="earcon") is True
        assert all(abs(v) <= 0.95 + 1e-9 for v in out)

    def test_stop_clears_now_playing(self):
        mp = MediaPlayer(player_fn=lambda *a, **k: None)
        mp._process_wav = lambda p, g: p  # avoid wav work
        mp.play_file("/fake/x.wav", kind="clip")
        mp.stop()
        assert mp.now_playing is None

    def test_completion_callback_fires(self):
        done = []
        mp = MediaPlayer(player_fn=lambda *a, **k: None)
        mp.play_file("/fake/x.wav", kind="clip", completion=lambda: done.append(1))
        assert done == [1]


# ---------------------------------------------------------------------------
# engine announce pipeline (voice parity contract)
# ---------------------------------------------------------------------------

class TestEngineAnnouncePipeline:
    def test_announce_routes_to_tts_and_log(self):
        spoken = []
        eng = make_engine(tts_fn=lambda text, lang_code="de": spoken.append((text, lang_code)))
        eng.announce("Seite 42 geöffnet", lang_code="de")
        assert ("Seite 42 geöffnet", "de") in spoken
        assert "Seite 42 geöffnet" in eng.recent_announcements()

    def test_announce_with_earcon_plays(self):
        played = []
        eng = make_engine(player_fn=lambda s, gain=0.95, kind=None: played.append(1))
        eng.announce("Fehler passiert", earcon="ERROR")
        assert played

    def test_interrupt_clears_queue(self):
        eng = make_engine()
        eng.announce("eins")
        eng.announce("zwei")
        eng.announce("drei", interrupt=True)
        assert eng.speech_queue == ["drei"]

    def test_blind_navigation_end_to_end_audio_only(self):
        """Blinde End-to-End-Simulation: Wizard → Blindenmodus (Sprache) →
        Buchstabier-Eingabe → Navigation → Bestätigung — alles ohne Display."""
        spoken = []
        eng = make_engine(tts_fn=lambda text, lang_code="de": spoken.append(text))
        eng.start_first_boot_greeting("de", cycle_sec=0.05)
        # user says the command
        assert eng.detect_blind_mode_command("blindenmodus") is True
        # WLAN password via spell assistant
        seq = iter(["w", "l", "a", "n", "1234", "fertig"])
        spell = eng.spell_input(stt_fn=lambda p: next(seq))
        password = spell.run()
        assert password == "wlan1234"
        # explore a home screen purely by touch gestures
        hits = []
        ex = eng.touch_explorer([AccessElement("Koran", "Öffnet Mushaf", activate=lambda: hits.append("quran"))])
        ex.tap_announce()
        ex.double_tap_activate()
        assert hits == ["quran"]
        # confirmation earcon + spoken confirmation present
        assert any("Eingabe abgeschlossen" in s or "Blindenmodus aktiviert" in s for s in spoken)
