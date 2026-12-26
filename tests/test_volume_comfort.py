"""LiveFlow OS - Phase 11: unaufdringliche Touch- & Sprachsteuerung für
Lautstärke & Alltags-Komfort (flexible comfort layer, no extra HW keys).

Covers (per request):
  1. FastRouter intents (<5 ms): relative (lauter/leiser/fine/strong),
     absolute set (%), mute/unmute, comfort (back/home/display/font/theme/
     panic), channel hints, no false-positive against domain intents
     (sure/rezept/tagebuch etc.)
  2. VolumeManager contracts: clamped 0..100, fine/coarse/strong steps,
     mute (level stored, reported 0, restore-on-unmute, up-step revives),
     active channel (media context, alarm_prayer NEVER auto-targeted),
     adjust() one-call surface, persistence (to_persistable/from_dict)
  3. ShortcutDispatcher: Ctrl+Alt+Up/Down volume, F8 mute toggle
  4. TwoFingerGestures: vertical swipes map to volume up/down, horizontal
     to back, too-short/ambiguous swipes rejected (no guessing)
  5. UI routes: /api/volume (state), /api/volume/adjust (set/up/down/mute/
     toggle incl. strength + active-channel default + validation 400 +
     503 degradation), /api/volume/channel (per-channel state/set/mute)
  6. Kiosk shell renders the quick-control drawer (tab, sliders, mute
     toggles, quick actions, auto-close JS, 2-finger gesture listeners)
  7. 40-language parity for all new volume.* keys (core-7 direct + 40
     sweep + arabic script + RTL flags untouched)

Rules: real storage/*.db NEVER touched; no network; stdlib + pytest.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path
from typing import Any

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from core.fast_router import FastRouter
from audio.volume_profiles import (VolumeManager, CHANNEL_DEFAULTS,
                                   SYSTEM_TTS, MEDIA_QURAN_BOOKS,
                                   ALARM_PRAYER, STEP_COARSE, STEP_FINE,
                                   MASTER_GAIN_CAP)
from core.shortcuts import ShortcutDispatcher, TwoFingerGestures
from modules import i18n
from ui.server import LiveFlowUI


# =========================================================================
# 1. Router intents
# =========================================================================
class TestRouterVolumeComfort:
    @pytest.fixture(scope="class")
    def router(self) -> FastRouter:
        return FastRouter()

    @pytest.mark.parametrize("probe,expected", [
        ("lauter", "volume_up"),
        ("leiser", "volume_down"),
        ("Lauter bitte", "volume_up"),
        ("\u0623\u0639\u0644\u0649 \u0627\u0644\u0635\u0648\u062a", "volume_up"),
        ("louder please", "volume_up"),
        ("quieter", "volume_down"),
        ("stumm", "volume_mute"),
        ("Ton aus", "volume_mute"),
        ("Wecker lautlos", "volume_mute"),
        ("Ton wieder an", "volume_unmute"),
        ("entstummschalten", "volume_unmute"),
        ("Lautst\u00e4rke auf 50 %", "volume_set"),
        ("Setze Lautst\u00e4rke auf 65 %", "volume_set"),
        ("Volume to 80 percent", "volume_set"),
        ("Zur\u00fcck", "comfort_back"),
        ("Startseite", "comfort_home"),
        ("Display aus", "comfort_display_off"),
        ("Schrift gr\u00f6\u00dfer", "comfort_font"),
        ("Schrift kleiner", "comfort_font"),
        ("Theme wechseln", "comfort_theme"),
        ("Alles stoppen", "panic_stop"),
    ])
    def test_intent_match(self, router: FastRouter, probe: str, expected: str):
        d = router.route(probe)
        assert d.intent == expected, (probe, d.intent, d.confidence)

    @pytest.mark.parametrize("probe", [
        ("\u00d6ffne Sure Al-Mulk"),
        ("Rezept f\u00fcr Hummus"),
        ("Tagebuch: sch\u00f6ner Tag"),
        ("Timer auf 5 Minuten"),
        ("Einkaufsliste Milch"),
        ("Kindermodus f\u00fcr ABC lernen"),
        ("Was ist das Wetter morgen?"),
    ])
    def test_no_false_positives(self, router: FastRouter, probe: str):
        d = router.route(probe)
        assert not d.intent.startswith(("volume_", "comfort_")), \
            (probe, d.intent)

    @pytest.mark.parametrize("probe,intent,strength", [
        ("ein bisschen lauter", "volume_up", "fine"),
        ("leicht lauter", "volume_up", "fine"),
        ("deutlich leiser", "volume_down", "strong"),
        ("viel lauter", "volume_up", "strong"),
        ("lauter", "volume_up", "coarse"),
    ])
    def test_strength_extraction(self, router: FastRouter, probe: str,
                                 intent: str, strength: str):
        d = router.route(probe)
        assert d.intent == intent and d.params["strength"] == strength

    @pytest.mark.parametrize("probe,expected_channel", [
        ("Koran lauter", MEDIA_QURAN_BOOKS),
        ("Stimme leiser", SYSTEM_TTS),
        ("Wecker lautlos", ALARM_PRAYER),
        ("Rezitation leiser", MEDIA_QURAN_BOOKS),
    ])
    def test_channel_extraction(self, router: FastRouter, probe: str,
                                expected_channel: str):
        d = router.route(probe)
        assert d.params.get("channel") == expected_channel, \
            (probe, d.params)

    @pytest.mark.parametrize("probe,percent", [
        ("Lautst\u00e4rke auf 50 %", 50),
        ("Setze Lautst\u00e4rke auf 65 %", 65),
        ("Volume to 20 percent", 20),
    ])
    def test_percent_extraction(self, router: FastRouter, probe: str,
                                percent: int):
        d = router.route(probe)
        assert d.intent == "volume_set" and d.params.get("percent") == percent

    @pytest.mark.parametrize("probe,direction", [
        ("Schrift gr\u00f6\u00dfer", "up"),
        ("Schrift kleiner", "down"),
    ])
    def test_font_direction(self, router: FastRouter, probe: str, direction: str):
        d = router.route(probe)
        assert d.params.get("direction") == direction

    def test_latency_budget(self, router: FastRouter):
        import time
        probes = ["lauter", "leiser", "stumm", "Alles stoppen",
                  "Lautst\u00e4rke auf 50 %", "Koran lauter"]
        t0 = time.perf_counter()
        for _ in range(500):
            for p in probes:
                router.route(p)
        avg = (time.perf_counter() - t0) / (500 * len(probes)) * 1000
        assert avg < 5.0, f"{avg:.2f} ms"


# =========================================================================
# 2. VolumeManager contracts
# =========================================================================
class TestVolumeManager:
    def test_defaults(self):
        v = VolumeManager()
        assert v.get_level(SYSTEM_TTS) == CHANNEL_DEFAULTS[SYSTEM_TTS]
        assert v.all_levels()[ALARM_PRAYER]["level"] == 100

    @pytest.mark.parametrize("strength,expected_min", [("fine", STEP_FINE),
                                                       ("coarse", STEP_COARSE),
                                                       ("strong", STEP_COARSE * 3)])
    def test_relative_steps(self, strength: str, expected_min: int):
        v = VolumeManager()
        start = v.get_level(SYSTEM_TTS)
        res = v.step_channel(SYSTEM_TTS, "up", strength)
        assert res["level"] == min(100, start + expected_min)   # clamped
        res2 = v.step_channel(SYSTEM_TTS, "down", strength)
        assert res2["level"] == min(100, start + expected_min) \
            - min(expected_min, start)          # symmetric down-step
        assert res["changed_by"] == expected_min

    def test_clamped_boundaries(self):
        v = VolumeManager()
        for _ in range(10):
            v.step_channel(ALARM_PRAYER, "up", "strong")
        assert v.get_channel_level(ALARM_PRAYER) == 100
        for _ in range(10):
            v.step_channel(ALARM_PRAYER, "down", "strong")
        assert v.get_channel_level(ALARM_PRAYER) == 0

    def test_absolute_set_and_validation(self):
        v = VolumeManager()
        v.set_channel_level(MEDIA_QURAN_BOOKS, 42)
        assert v.get_level(MEDIA_QURAN_BOOKS) == 42
        with pytest.raises(ValueError):
            v.set_channel_level(MEDIA_QURAN_BOOKS, 101)
        with pytest.raises(ValueError):
            v.set_channel_level(MEDIA_QURAN_BOOKS, -1)
        with pytest.raises(ValueError):
            v.set_channel_level("bogus", 10)
        with pytest.raises(ValueError):
            v.step_channel("bogus", "up")

    def test_mute_lossless(self):
        v = VolumeManager()
        v.set_channel_level(MEDIA_QURAN_BOOKS, 55)
        v.mute(MEDIA_QURAN_BOOKS)
        assert v.is_muted(MEDIA_QURAN_BOOKS)
        assert v.get_channel_level(MEDIA_QURAN_BOOKS) == 0
        # gain reflects mute
        assert v.get_effective_gain(MEDIA_QURAN_BOOKS) == 0.0
        # unmute restores the stored level EXACTLY
        v.unmute(MEDIA_QURAN_BOOKS)
        assert v.get_channel_level(MEDIA_QURAN_BOOKS) == 55

    def test_up_step_revives_sound(self):
        v = VolumeManager()
        v.mute(SYSTEM_TTS)
        res = v.step_channel(SYSTEM_TTS, "up", "fine")
        assert v.is_muted(SYSTEM_TTS) is False
        assert res["level"] > 0

    def test_toggle_mute(self):
        v = VolumeManager()
        v.toggle_mute(ALARM_PRAYER)
        assert v.is_muted(ALARM_PRAYER)
        v.toggle_mute(ALARM_PRAYER)
        assert not v.is_muted(ALARM_PRAYER)

    def test_active_channel_never_alarm(self):
        v = VolumeManager()
        assert v.active_channel() == SYSTEM_TTS
        assert v.active_channel({"media_active": True}) == MEDIA_QURAN_BOOKS
        # alarm is NEVER auto-targeted, even with weird context
        for ctx in ({"media_active": False}, {"alarm_active": True}, {}):
            assert v.active_channel(ctx) != ALARM_PRAYER

    def test_adjust_one_call(self):
        v = VolumeManager()
        res = v.adjust(SYSTEM_TTS, "set", value=77)
        assert res["level"] == 77 and res["action"] == "set"
        res = v.adjust(SYSTEM_TTS, "up", strength="fine")
        assert res["level"] == 79
        res = v.adjust(SYSTEM_TTS, "toggle")
        assert res["muted"] is True
        res = v.adjust(SYSTEM_TTS, "toggle")
        assert res["muted"] is False
        with pytest.raises(ValueError):
            v.adjust(SYSTEM_TTS, "set")               # missing value
        with pytest.raises(ValueError):
            v.adjust(SYSTEM_TTS, "explode")
        with pytest.raises(ValueError):
            v.adjust("bogus", "up")

    def test_persistence_roundtrip(self):
        v = VolumeManager()
        v.set_channel_level(MEDIA_QURAN_BOOKS, 33)
        v2 = VolumeManager.from_dict(json.loads(v.to_persistable()))
        assert v2.get_level(MEDIA_QURAN_BOOKS) == 33

    def test_master_cap(self):
        v = VolumeManager()
        for _ in range(10):
            v.step_channel(ALARM_PRAYER, "up", "strong")
        # level capped at 100, gain at MASTER_GAIN_CAP
        assert v.get_channel_level(ALARM_PRAYER) == 100
        assert v.get_effective_gain(ALARM_PRAYER) == MASTER_GAIN_CAP

    def test_mute_gain_zero_while_level_stored(self):
        v = VolumeManager()
        v.set_channel_level(SYSTEM_TTS, 80)
        v.mute(SYSTEM_TTS)
        assert v.get_effective_gain(SYSTEM_TTS) == 0.0
        assert v.to_dict()[SYSTEM_TTS] == 80      # stored level survives


# =========================================================================
# 3. Shortcuts
# =========================================================================
class TestVolumeShortcuts:
    def _dispatcher(self) -> ShortcutDispatcher:
        return ShortcutDispatcher(actions={
            "volume_up": lambda c: {"ok": True, "action": "volume_up"},
            "volume_down": lambda c: {"ok": True, "action": "volume_down"},
            "volume_mute_toggle": lambda c: {"ok": True},
            "back": lambda c: {"ok": True},
        })

    def test_ctrl_alt_arrows(self):
        d = self._dispatcher()
        assert d.dispatch("ArrowUp", "home", ["ctrl", "alt"])["action"] == \
            "volume_up"
        assert d.dispatch("ArrowDown", "home", ["ctrl", "alt"])["action"] == \
            "volume_down"
        # works in module contexts too (writing, recipes...)
        for ctx in ("scribe_board", "recipes", "mushaf", "notes_calc"):
            assert d.dispatch("ArrowDown", ctx, ["ctrl", "alt"])["action"] == \
                "volume_down"

    def test_f8_mute_toggle(self):
        d = self._dispatcher()
        assert d.dispatch("F8", "home")["action"] == "volume_mute_toggle"

    def test_reader_arrows_unaffected(self):
        d = ShortcutDispatcher(actions={
            "volume_up": lambda c: {"ok": True},
            "volume_down": lambda c: {"ok": True},
            "volume_mute_toggle": lambda c: {"ok": True},
            "back": lambda c: {"ok": True},
            "scroll_up": lambda c: {"dir": "up"},
            "scroll_down": lambda c: {"dir": "down"},
            "page_next": lambda c: {"dir": "next", "rtl": c.get("rtl")},
            "page_prev": lambda c: {"dir": "prev", "rtl": c.get("rtl")},
        })
        # plain arrows in reading contexts still page (no modifiers)
        assert d.dispatch("ArrowUp", "reader")["dir"] == "up"
        assert d.dispatch("ArrowUp", "mushaf")["dir"] == "up"
        # with modifiers they reach the volume shortcuts
        assert d.dispatch("ArrowUp", "reader", ["ctrl", "alt"])["action"] == \
            "volume_up"


# =========================================================================
# 4. Two-finger gestures
# =========================================================================
class TestTwoFingerGestures:
    @pytest.mark.parametrize("dx,dy,expected", [
        (0, -80, "volume_up"),
        (5, 90, "volume_down"),
        (-100, 4, "back"),
        (120, -3, "back"),
    ])
    def test_axis_mapping(self, dx: int, dy: int, expected: str):
        res = TwoFingerGestures.classify(dx, dy)
        assert res["accepted"] is True and res["action"] == expected

    @pytest.mark.parametrize("dx,dy", [(10, 10), (2, 3), (0, 0)])
    def test_short_rejected(self, dx: int, dy: int):
        res = TwoFingerGestures.classify(dx, dy)
        assert res["accepted"] is False and res["reason"] == "too_short"

    @pytest.mark.parametrize("dx,dy", [(30, 30), (60, 40), (-40, 25)])
    def test_ambiguous_rejected(self, dx: int, dy: int):
        res = TwoFingerGestures.classify(dx, dy)
        assert res["accepted"] is False and res["reason"] == "ambiguous_swipe"


# =========================================================================
# 5. UI routes
# =========================================================================
def _ui() -> LiveFlowUI:
    return LiveFlowUI({"volume": VolumeManager()})


def _post(ui: LiveFlowUI, path: str, body: dict):
    status, payload, ctype = ui.route(
        path, "POST", json.dumps(body, ensure_ascii=False))
    assert ctype == "application/json"
    if isinstance(payload, str):
        payload = json.loads(payload)
    return status, payload


def _get(ui: LiveFlowUI, path: str):
    status, payload, ctype = ui.route(path, "GET")
    assert ctype == "application/json"
    if isinstance(payload, str):
        payload = json.loads(payload)
    return status, payload


class TestVolumeUIRoutes:
    def test_state_route(self, tmp_path=None):
        ui = _ui()
        s, p = _get(ui, "/api/volume?lang=de")
        assert s == 200
        assert set(p["channels"]) == {SYSTEM_TTS, MEDIA_QURAN_BOOKS,
                                      ALARM_PRAYER}
        assert p["active_channel"] == SYSTEM_TTS
        assert p["active_label"] == "Sprachausgabe"
        assert p["spoken"]

    def test_adjust_steps(self, tmp_path=None):
        ui = _ui()
        start = _get(ui, "/api/volume?lang=de")[1]["channels"][SYSTEM_TTS]["level"]
        s, p = _post(ui, "/api/volume/adjust",
                     {"action": "up", "strength": "fine", "lang": "de"})
        assert s == 200 and p["level"] == start + STEP_FINE
        s, p = _post(ui, "/api/volume/adjust",
                     {"action": "down", "strength": "fine", "lang": "de"})
        assert s == 200 and p["level"] == start

    def test_adjust_strong(self, tmp_path=None):
        ui = _ui()
        s, p = _post(ui, "/api/volume/adjust",
                     {"action": "up", "strength": "strong", "lang": "de"})
        assert s == 200
        expected = min(100, CHANNEL_DEFAULTS[SYSTEM_TTS] + 3 * STEP_COARSE)
        assert p["level"] == expected

    def test_adjust_set_percent(self, tmp_path=None):
        ui = _ui()
        s, p = _post(ui, "/api/volume/adjust",
                     {"action": "set", "value": 42, "lang": "ar"})
        assert s == 200 and p["level"] == 42
        assert "%\u0627\u0644\u0646\u0637\u0642" in p["spoken"] or "42" in p["spoken"]

    def test_adjust_mute_unmute(self, tmp_path=None):
        ui = _ui()
        s, p = _post(ui, "/api/volume/adjust", {"action": "mute", "lang": "de"})
        assert s == 200 and p["muted"] is True and p["level"] == 0
        s, p = _post(ui, "/api/volume/channel",
                     {"channel": SYSTEM_TTS, "op": "state"})
        assert s == 200 and p["muted"] is True and p["level"] == 0
        s, p = _post(ui, "/api/volume/adjust", {"action": "unmute", "lang": "de"})
        assert s == 200 and p["muted"] is False
        assert p["level"] == CHANNEL_DEFAULTS[SYSTEM_TTS]

    def test_media_active_targets_media(self, tmp_path=None):
        ui = _ui()
        s, p = _post(ui, "/api/volume/adjust",
                     {"action": "down", "media_active": True, "lang": "de"})
        assert s == 200 and p["channel"] == MEDIA_QURAN_BOOKS

    def test_validation_400(self, tmp_path=None):
        ui = _ui()
        s, p = _post(ui, "/api/volume/adjust", {"action": "explode"})
        assert s == 400
        s, p = _post(ui, "/api/volume/adjust", {"action": "set"})   # no value
        assert s == 400
        s, p = _post(ui, "/api/volume/adjust", {"action": "set", "value": 101})
        assert s == 400
        s, p = _post(ui, "/api/volume/adjust", {"action": "set", "value": "50"})
        assert s == 400
        s, p = _post(ui, "/api/volume/channel", {"channel": "bogus"})
        assert s == 400
        s, p = _post(ui, "/api/volume/channel",
                     {"channel": SYSTEM_TTS, "op": "destroy"})
        assert s == 400                      # op whitelist
        s, p = _post(ui, "/api/volume/adjust",
                     {"action": "up", "strength": "mega"})
        assert s == 400                      # strength whitelist

    def test_degraded_503(self, tmp_path=None):
        ui = LiveFlowUI({})
        s, p, _ = ui.route("/api/volume", "GET", None)
        assert s == 503
        s, p, _ = ui.route("/api/volume/adjust", "POST", "{}")
        assert s == 503
        s, p, _ = ui.route("/api/volume/channel", "POST", "{}")
        assert s == 503

    def test_shell_renders_quick_drawer(self):
        ui = _ui()
        status, html, ctype = ui.route("/", "GET")
        assert status == 200 and ctype.startswith("text/html")
        for marker in ("quick-ctl", "quick-ctl-tab", "quick-ctl-volumes",
                       "qc-display", "qc-theme", "quick-ctl-status",
                       "touchstart", "quickScheduleAutoClose", "quick-open"):
            assert marker in html, marker


# =========================================================================
# 6. 40-language parity
# =========================================================================
VOLUME_KEYS = (
    "volume.channel.system_tts", "volume.channel.media_quran_books",
    "volume.channel.alarm_prayer", "volume.state_spoken",
    "volume.report_up", "volume.report_down", "volume.report_up_fine",
    "volume.report_down_fine", "volume.report_up_strong",
    "volume.report_down_strong", "volume.report_set",
    "volume.report_muted", "volume.report_unmuted", "volume.quickctl_title",
)


class TestVolume40Languages:
    @pytest.mark.parametrize("key", VOLUME_KEYS)
    def test_core7_direct(self, key: str):
        row = i18n.TRANSLATIONS.get(key) or {}
        missing = [l for l in ("de", "en", "en-GB", "ar", "fr", "es", "tr")
                   if not row.get(l)]
        assert missing == [], f"{key}: missing {missing}"

    @pytest.mark.parametrize("key", VOLUME_KEYS)
    def test_resolves_all_40(self, key: str):
        res = i18n.translate_all(key)
        bad = [(l, v) for l, v in res.items() if not v or v == key]
        assert bad == [], f"{key}: unresolved {bad}"

    def test_arabic_script(self):
        for key in ("volume.report_muted", "volume.channel.alarm_prayer"):
            ar = i18n.t(key, "ar")
            assert any("\u0600" <= c <= "\u06ff" for c in ar), key

    def test_rtl_flags_unchanged(self):
        for lang in ("ar", "he", "fa", "ur"):
            assert i18n.is_rtl(lang)

    def test_channel_labels_distinct(self):
        vals = {i18n.t(k, "de") for k in VOLUME_KEYS[:3]}
        assert len(vals) == 3


if __name__ == "__main__":
    raise SystemExit(pytest.main([__file__, "-q"]))
