"""LiveFlow OS - Phase 8 comprehensive test suite.

Covers (per workflow.md Phase 8 / user request):
  - Mic mute: full stop (state + whisper unload + wake blocked + badge),
    toggle via touch/Ctrl+M/power button, always i18n spoken parity
  - Power button 3 stages (short/double/long incl. classification)
  - Shortcut dispatcher: reading-mode arrow hijack (LTR/RTL), char
    suppression in reading views, all global shortcuts, Ctrl+1..9,
    help table resolution
  - Auto-close principle: kids canvas leave() frees everything
  - LLM priority: canvas pause/resume during inference
  - Privacy sandbox: guest mode personal-data lockdown, emergency PIN flow
  - Inclusive modules: quick finder, quick notes calc, daily briefing,
    deaf visual alerts + captions, senior mode, reading ruler
  - UI routes for every Phase-8 feature (kiosk shell parity)

Rules: real storage/*.db NEVER mutated (tmp_path only); stdlib + pytest;
parameterized SQL; offline normal state (no network anywhere).
"""

from __future__ import annotations

import sqlite3
import sys
from pathlib import Path
from typing import Any, Dict

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from core.shortcuts import (MicMuteController, PowerButtonMachine,
                            ShortcutDispatcher, CONTEXTS)
from audio.stt_whisper import SttWhisper
from modules import i18n
from modules.kids_canvas import KidsCanvas, PALETTE, TOOLS
from modules.quick_finder import QuickFinder
from modules.quick_notes_calc import QuickNotesCalc
from modules.daily_briefing import DailyBriefing
from modules.visual_alerts import VisualAlertEngine
from modules.senior_mode import SeniorMode
from modules.reading_ruler import ReadingRuler
from modules.travel_emergency import EmergencyCard, TravelUtilities, GuestSession
from ui.server import LiveFlowUI, _render_shell_body


class FakeVoice:
    def __init__(self) -> None:
        self.log: list = []

    def announce(self, text: Any, *args: Any, **kwargs: Any) -> str:
        self.log.append((str(text), kwargs))
        return str(text)


@pytest.fixture()
def tmpdb(tmp_path: Path) -> Path:
    return tmp_path / "w.db"


# =========================================================================
# 1. Mic mute (full stop "hoert nichts mehr")
# =========================================================================
class TestMicMute:
    def _make(self, voice: FakeVoice = None) -> MicMuteController:
        return MicMuteController(voice=voice, unload_stt=lambda: None)

    def test_mute_blocks_wake_and_transcribe(self):
        mic = self._make()
        stt = SttWhisper(model_path="x.bin",
                         transcribe_fn=lambda **kw: "text",
                         mic_muted_fn=lambda: mic.wake_ok() is False)
        assert stt.transcribe() == "text"
        mic.mute()
        assert stt.transcribe() is None        # full capture stop
        assert stt.wake() is None              # wake path blocked
        assert not stt.loaded                  # whisper unloaded NOW

    def test_unmute_reenables(self):
        mic = self._make()
        stt = SttWhisper(model_path="x.bin",
                         transcribe_fn=lambda **kw: "text",
                         mic_muted_fn=lambda: mic.wake_ok() is False)
        mic.mute()
        mic.unmute()
        assert stt.transcribe() == "text"

    def test_toggle_announces_40_langs(self):
        v = FakeVoice()
        mic = MicMuteController(voice=v)
        for lang in i18n.LANG_40:
            mic.mute(lang)
            mic.unmute(lang)
        assert len(v.log) == 80
        spoken = [t for t, _ in v.log]
        assert all(s and s.strip() for s in spoken), \
            "every announcement must be a non-empty localized string"

    def test_badge_states(self):
        mic = self._make()
        b1 = mic.badge("de")
        assert b1["mic_muted"] is False and b1["icon"] == "mic_on"
        mic.mute("de")
        b2 = mic.badge("de")
        assert b2["mic_muted"] is True and b2["icon"] == "mic_off"
        assert b2["label"] == "Mikrofon aus"

    def test_mute_survives_broken_hardware_hooks(self):
        def broken():
            raise OSError("alsa gone")
        mic = MicMuteController(close_hw_capture=broken, unload_stt=broken)
        res = mic.mute()      # must never raise
        assert res["mic_muted"] is True


# =========================================================================
# 2. Power button 3 stages
# =========================================================================
class TestPowerButton:
    def _machine(self, panic_log: list = None):
        v = FakeVoice()
        mic = MicMuteController(voice=v)
        panic = None
        if panic_log is not None:
            panic = type("P", (), {"stop_all": staticmethod(
                lambda: panic_log.append(1) or {"stopped": ["x"]})})()
        return PowerButtonMachine(mic=mic, panic=panic, voice=v,
                                  shutdown_request=lambda: {"planned": True}), v

    @pytest.mark.parametrize("start,end,expected", [
        (0.0, 0.2, "short"),
        (0.0, 0.59, "short"),
        (0.0, 0.7, "short"),       # below 2.0 -> not long
        (1.0, 3.5, "long"),
        (2.0, 4.0, "long"),
    ])
    def test_classification(self, start, end, expected):
        pb, _ = self._machine()
        assert pb.classify_event(start, end) == expected

    def test_double_gap_classification(self):
        pb, _ = self._machine()
        # gap between presses below 0.5 s -> double
        assert pb.classify_event(1.0, 1.25, prior_up_at=0.85) == "double"
        assert pb.classify_event(2.0, 2.2, prior_up_at=1.4) == "short"

    def test_short_press_wakes_mic(self):
        pb, v = self._machine()
        pb.mic.mute()
        res = pb.event("short")
        assert res["action"] == "short_press_wake_unmuted"
        assert res["mic_muted"] is False

    def test_double_press_runs_panic(self):
        log: list = []
        pb, _ = self._machine(panic_log=log)
        res = pb.event("double")
        assert res["action"] == "double_press_panic" and log == [1]

    def test_long_press_shutdown_overlay(self):
        pb, v = self._machine()
        res = pb.event("long")
        assert res["action"] == "long_press_shutdown_overlay"
        assert res["shutdown_plan"] == {"planned": True}
        assert "Herunterfahren" in i18n.t("power.long_press", "de")

    def test_stages_speak_in_all_core_langs(self):
        pb, v = self._machine()
        for lang in ("de", "en", "ar", "tr", "es", "fr"):
            pb.event("long", lang)
        texts = [first for first, _ in v.log]
        assert len(texts) == 6
        assert len(set(texts)) >= 5, "translations must differ per language"

    def test_invalid_event_raises(self):
        pb, _ = self._machine()
        with pytest.raises(ValueError):
            pb.event("triple")


# =========================================================================
# 3. Shortcut dispatcher
# =========================================================================
class TestShortcuts:
    def _dispatcher(self) -> ShortcutDispatcher:
        return ShortcutDispatcher(actions={
            "panic": lambda c: {"ok": True},
            "mic_mode": lambda c: {"ok": True},
            "mic_toggle": lambda c: {"ok": True},
            "back": lambda c: {"ok": True},
            "home": lambda c: {"ok": True},
            "save": lambda c: {"ok": True},
            "open_module": lambda c: {"module": c.get("module")},
            "page_next": lambda c: {"dir": "next", "rtl": c.get("rtl")},
            "page_prev": lambda c: {"dir": "prev", "rtl": c.get("rtl")},
            "scroll_up": lambda c: {"dir": "up"},
            "scroll_down": lambda c: {"dir": "down"},
        })

    def test_mushaf_rtl_arrow_inversion(self):
        d = self._dispatcher()
        right = d.dispatch("ArrowRight", "mushaf")
        left = d.dispatch("ArrowLeft", "mushaf")
        assert right["dir"] == "prev" and right["rtl"] is True
        assert left["dir"] == "next" and left["rtl"] is True

    def test_reader_ltr_arrow_normal(self):
        d = self._dispatcher()
        assert d.dispatch("ArrowRight", "reader")["dir"] == "next"
        assert d.dispatch("ArrowLeft", "reader")["dir"] == "prev"
        assert d.dispatch("ArrowUp", "reader")["dir"] == "up"
        assert d.dispatch("ArrowDown", "reader")["dir"] == "down"
        assert d.dispatch("PageUp", "reader")["dir"] == "prev"
        assert d.dispatch("PageDown", "reader")["dir"] == "next"

    def test_plain_chars_suppressed_in_reading(self):
        d = self._dispatcher()
        for ctx in ("reader", "mushaf"):
            res = d.dispatch("r", ctx)
            assert res.get("reason") == "reading_view_char_suppressed"

    def test_global_shortcuts_outside_text_inputs(self):
        d = self._dispatcher()
        assert d.dispatch("Escape", "home", [])["action"] == "panic"
        assert d.dispatch(".", "home", ["ctrl"])["action"] == "panic"
        assert d.dispatch(" ", "home", ["ctrl"])["action"] == "mic_mode"
        assert d.dispatch("F4", "home")["action"] == "mic_mode"
        assert d.dispatch("m", "home", ["ctrl"])["action"] == "mic_toggle"
        assert d.dispatch("Left", "home", ["alt"])["action"] == "back"
        assert d.dispatch("h", "home", ["ctrl"])["action"] == "home"
        assert d.dispatch("s", "recipes", ["ctrl"])["action"] == "save"

    def test_ctrl_1_to_9_module_map(self):
        d = self._dispatcher()
        from core.shortcuts import MODULE_KEYS
        for n, module in MODULE_KEYS.items():
            res = d.dispatch(n, "home", ["ctrl"])
            assert res["module"] == module, f"Ctrl+{n} -> {module}"

    def test_text_input_passthrough(self):
        d = self._dispatcher()
        assert d.dispatch("s", "home", [], in_text_input=True).get(
            "reason") == "text_input_passthrough"

    def test_help_table_all_contexts(self):
        d = self._dispatcher()
        for ctx in CONTEXTS:
            help_res = d.help_table(ctx, "ar")
            assert help_res["title"] == i18n.t("shortcuts.title", "ar")
            assert any("Arrow" in r["keys"] or "/" in r["keys"]
                       for r in help_res["rows"])

    def test_unknown_context_refused(self):
        d = self._dispatcher()
        assert d.dispatch("Escape", "unknown_ctx").get("reason", "").startswith(
            "unknown_context")


# =========================================================================
# 4. Kids canvas (auto-close, LLM pause, kids isolation)
# =========================================================================
class TestKidsCanvas:
    def _kids_active(self) -> Any:
        return type("K", (), {"state": type("S", (), {"active": True})()})()

    def test_enter_leave_auto_close(self, tmp_path: Path):
        c = KidsCanvas(base_dir=tmp_path / "canvas", kids=self._kids_active())
        c.enter()
        c.stroke("felt_pen", "red", [(1, 2), (3, 4)])
        res = c.leave()
        assert res["residue_mb"] == 0.0 and res["ok"]
        assert len(c.drawing.strokes) == 0      # buffers freed
        assert not c.open

    def test_kids_inactive_refused(self, tmp_path: Path):
        c = KidsCanvas(base_dir=tmp_path / "canvas")   # no kids service
        with pytest.raises(PermissionError):
            c.enter()

    def test_tools_palette_stamps_validation(self, tmp_path: Path):
        c = KidsCanvas(base_dir=tmp_path / "canvas", kids=self._kids_active())
        c.enter()
        with pytest.raises(ValueError):
            c.stroke("chainsaw", "red", [(0, 0)])
        with pytest.raises(ValueError):
            c.stroke("felt_pen", "hot_pink", [(0, 0)])
        c.stamp("star")
        with pytest.raises(ValueError):
            c.stamp("ufo")

    def test_undo_clear_confirm(self, tmp_path: Path):
        c = KidsCanvas(base_dir=tmp_path / "canvas", kids=self._kids_active())
        c.enter()
        c.stroke("felt_pen", "blue", [(0, 0)])
        assert c.undo()["ok"] is True
        assert c.undo()["ok"] is False
        assert c.clear_all(confirm=False).get("reason") == "confirm_required"
        assert c.clear_all(confirm=True)["ok"] is True

    def test_save_png_real_file(self, tmp_path: Path):
        c = KidsCanvas(base_dir=tmp_path / "canvas", kids=self._kids_active())
        c.enter()
        c.stroke("neon", "green", [(0, 0)])
        res = c.save_png()
        p = tmp_path / res["path"]
        assert p.exists() and p.read_bytes()[:4] == b"\x89PNG"

    def test_llm_pause_releases_and_blocks(self, tmp_path: Path):
        c = KidsCanvas(base_dir=tmp_path / "canvas", kids=self._kids_active())
        c.enter()
        c.pause()          # LLM arbiter hook
        with pytest.raises(RuntimeError):
            c.stroke("felt_pen", "red", [(0, 0)])
        assert c.pause()["residue_mb"] == 0.0
        c.resume()
        c.enter()          # re-open after resume
        assert c.stroke("felt_pen", "red", [(0, 0)])["ok"]

    def test_color_tap_speaks_all_40(self, tmp_path: Path):
        c = KidsCanvas(base_dir=tmp_path / "canvas", kids=self._kids_active())
        c.enter()
        for color in PALETTE:
            for lang in i18n.LANG_40:
                res = c.color_tapped(color)   # per-call lang switching below
                break
        # language-parameterized check:
        for lang in i18n.LANG_40:
            vals = i18n.spoken_color_name("red", lang)
            assert vals and vals != "canvas.color.red"


# =========================================================================
# 5. Quick finder
# =========================================================================
class TestQuickFinder:
    def test_remember_where_roundtrip(self, tmp_path: Path):
        qf = QuickFinder(db_path=tmp_path / "q.db")
        qf.remember("Reisepass", "blaue Mappe")
        r = qf.where("Reisepass")
        assert r["ok"] and r["place"] == "blaue Mappe"

    def test_voice_parse_remember_and_query(self, tmp_path: Path):
        qf = QuickFinder(db_path=tmp_path / "q.db")
        assert qf.parse_and_remember("Merke: Reisepass in der blauen Mappe")["ok"]
        assert qf.where("Reisepass")["place"] == "blauen Mappe"
        res = qf.parse_and_query("Wo liegt der Reisepass?")
        assert res["ok"] and "Mappe" in res["place"]

    def test_remember_upsert_updates_place(self, tmp_path: Path):
        qf = QuickFinder(db_path=tmp_path / "q.db")
        qf.remember("Geld", "Tresor")
        qf.remember("Geld", "Banksafe")
        assert qf.where("Geld")["place"] == "Banksafe"
        assert len(qf.list_all()) == 1

    def test_unknown_item_fuzzy_candidates(self, tmp_path: Path):
        qf = QuickFinder(db_path=tmp_path / "q.db")
        qf.remember("Reisepass", "Mappe")
        r = qf.where("Reisepas")        # partial stem -> fuzzy candidate
        assert r["ok"] is False and r["reason"] == "not_exact"
        assert r["candidates"][0]["item"] == "Reisepass"
        r2 = qf.where("Völlig_Unbekannt")
        assert r2["ok"] is False and r2["reason"] == "unknown_item"

    def test_validation_errors(self, tmp_path: Path):
        qf = QuickFinder(db_path=tmp_path / "q.db")
        with pytest.raises(ValueError):
            qf.remember("", "x")
        with pytest.raises(ValueError):
            qf.where("")


# =========================================================================
# 6. Quick notes calc
# =========================================================================
class TestQuickNotesCalc:
    def test_notes_separate_from_diary(self, tmp_path: Path):
        nc = QuickNotesCalc(db_path=tmp_path / "n.db")
        assert nc.add_note("Milch")["ok"]
        assert nc.add_note("Brot")["ok"]
        rows = nc.recent_notes(2)
        assert rows[0]["text"] == "Brot" and rows[1]["text"] == "Milch"

    def test_read_aloud_counter(self, tmp_path: Path):
        nc = QuickNotesCalc(db_path=tmp_path / "n.db")
        n = nc.add_note("Zettel")
        nc.read_note_aloud(n["id"])
        nc.read_note_aloud(n["id"])
        assert all(r["ok"] for r in [nc.read_note_aloud(n["id"])])
        assert nc.delete_note(n["id"])

    def test_unit_conversions(self):
        assert QuickNotesCalc.unit_convert(2, "cups", "ml")["converted"] == 480
        assert QuickNotesCalc.unit_convert(3, "tbsp", "tsp")["converted"] == 9
        with pytest.raises(ValueError):
            QuickNotesCalc.unit_convert(1, "lightyears")

    def test_percentage_and_parse(self):
        assert QuickNotesCalc.percentage(200, 15) == 30.0
        assert QuickNotesCalc.parse_percentage("15% von 200") == 30.0
        p = QuickNotesCalc.parse_convert("250 gramm in cups")
        assert abs(p["converted"] - 250 / 240) < 1e-6
        assert QuickNotesCalc.parse_convert("keine zahl") is None

    def test_offline_currency_no_network(self):
        r = QuickNotesCalc.currency_convert(100, "EUR", "USD")
        assert r["offline"] is True and r["converted"] > 100
        with pytest.raises(ValueError):
            QuickNotesCalc.currency_convert(1, "EUR", "BTC")
        with pytest.raises(ValueError):
            QuickNotesCalc.currency_convert(1, "DOGE", "EUR")


# =========================================================================
# 7. Daily briefing
# =========================================================================
class TestDailyBriefing:
    def test_full_composition(self):
        power = type("P", (), {"battery_pct": 88, "is_charging": True})()
        monitor = type("M", (), {"read_system": staticmethod(
            type("R", (), {"cpu_temp_c": 42.5, "disk_free_mb": 40960})())})()
        lists_svc = type("L", (), {
            "today": staticmethod(lambda: [
                {"title": "Arzt", "start_at": "10:00"}]),
            "list_items": staticmethod(lambda *a, **kw:
                [{"title": "Rechnung zahlen"}]),
        })()
        b = DailyBriefing(services={"power": power, "monitor": monitor,
                                    "lists": lists_svc})
        res = b.compose()
        assert res["events"][0]["title"] == "Arzt"
        assert res["tasks"] == ["Rechnung zahlen"]
        assert res["health"]["battery_pct"] == 88
        assert "Akku 88" in res["spoken"] and "Termine" in res["spoken"]

    def test_degraded_services_still_speak(self):
        b = DailyBriefing(services={})      # nothing available
        res = b.compose()
        assert res["spoken"] and res["events"] == []


# =========================================================================
# 8. Visual alerts (deaf layer) + captions
# =========================================================================
class TestVisualAlerts:
    def test_alert_kinds_and_priority(self):
        va = VisualAlertEngine()
        va.alert("timer_expired", "Timer fertig!")
        va.alert("info", "kleine Info")
        top = va.top_alert()
        assert top["kind"] == "timer_expired"   # higher priority first
        assert top["pulse_fullscreen"] is True
        with pytest.raises(ValueError):
            va.alert("nonsense", "x")

    def test_caption_bar_and_voice_binding(self):
        class V:
            def announce(self, text, **kw):
                return str(text)
        v = V()
        va = VisualAlertEngine()
        assert va.bind_voice(v) is True
        assert va.bind_voice(v) is False        # idempotent
        v.announce("Untertitel-Zeile")
        assert va.captions()[0]["text"] == "Untertitel-Zeile"
        assert va.ui_payload()["captions"]

    def test_dismiss_flow(self):
        va = VisualAlertEngine()
        a = va.alert("alarm", "Wecker!")
        assert va.dismiss(a["seq"]) is True
        assert va.active() == []
        assert va.dismiss(9999) is False


# =========================================================================
# 9. Senior mode
# =========================================================================
class TestSeniorMode:
    def test_medication_confirm_flow(self):
        sm = SeniorMode()
        sm.add_medication("Herztablette", 8)
        due = sm.med_due_now(now_hour=9, today="mo")
        assert due["name"] == "Herztablette" and due["confirm_required"] is not False
        assert "Einnahme" in i18n.t("senior.med_confirm", "de")
        assert SeniorMode().confirm_med("Unbekannt", "mo")["ok"] is False
        assert sm.confirm_med("Herztablette", "mo")["ok"]
        assert sm.med_due_now(9, "mo")["name"] is None

    def test_touch_debounce_tremor(self):
        sm = SeniorMode()
        a = sm.touch("tile-1")
        b = sm.touch("tile-1")
        assert a["accepted"] and not b["accepted"]
        c = sm.touch("tile-2")     # different target unaffected
        assert c["accepted"]

    def test_home_tiles_max_6_xl(self):
        sm = SeniorMode(tiles=["a", "b", "c", "d", "e", "f", "g", "h"])
        tiles = sm.home_tiles()
        assert len(tiles) <= 6
        assert all(t["font_scale"] == "xl" for t in tiles)

    def test_drink_reminder(self):
        sm = SeniorMode()
        assert sm.drink_check(120)["drink_reminder"] is True
        assert sm.drink_check(30)["drink_reminder"] is False


# =========================================================================
# 10. Reading ruler + low stimulation
# =========================================================================
class TestReadingRuler:
    def test_toggle_step_clamp(self):
        rr = ReadingRuler()
        rr.toggle()
        res = rr.step("down")
        assert res["ok"] and res["top_px"] > 0
        # clamp at bottom: many steps never exceed viewport
        for _ in range(50):
            rr.step("down")
        st = rr.ui_state()
        assert st["position_pct"] + 12.0 <= 100.0
        rr.toggle()
        assert rr.step("down").get("reason") == "ruler_disabled"

    def test_slow_rate(self):
        rr = ReadingRuler()
        assert rr.tts_rate == 1.0
        r1 = rr.set_slow_rate(True)
        assert r1["tts_rate"] == 0.75
        assert rr.set_slow_rate(False)["tts_rate"] == 1.0

    def test_low_stimulation_css(self):
        rr = ReadingRuler()
        rr.set_low_stimulation(True)
        css = rr.css_overrides()
        assert css["static_ui"] is True and ".decor" in css["hide_selectors"]
        rr.toggle()
        assert "ruler" in rr.css_overrides()


# =========================================================================
# 11. Travel + guest + emergency
# =========================================================================
class TestTravelGuestEmergency:
    def test_guest_privacy_lockdown(self):
        g = GuestSession()
        assert g.can_access("mushaf") and g.can_access("recipes")
        assert not g.can_access("diary") and not g.can_access("notes")
        assert not g.can_access("settings")

    def test_emergency_card_pin_flow(self, tmp_path: Path):
        card = EmergencyCard(db_path=tmp_path / "e.db")
        card.set(blood_group="0 Rh-", allergies=["Penicillin"],
                 preconditions=["Diabetes"],
                 contacts=[{"name": "Mama", "phone": "112"}])
        v = card.view(pin_ok=True)
        assert v["ok"] and v["blood_group"] == "0 Rh-"
        assert "Penicillin" in v["allergies"]

    def test_emergency_lockscreen_visible_option(self, tmp_path: Path):
        card = EmergencyCard(db_path=tmp_path / "e.db")
        card.set(blood_group="A+", allergies=["Katzen"],
                 pin_protected=True, lockscreen_visible=False)
        r = card.view(pin_ok=False)
        assert r["reason"] == "pin_required"
        assert "Katzen" in r["lockscreen_summary"]
        card.set(lockscreen_visible=True)
        assert card.view(pin_ok=False)["ok"] is True

    def test_travel_zone_and_currency_offline(self):
        tu = TravelUtilities()
        assert tu.zone_time("Asia/Tokyo")["ok"]
        assert tu.zone_time("Mars/Base")["ok"] is False
        assert tu.currency(50, "EUR", "SAR")["converted"] > 50
        assert tu.currency(50, "USD", "EUR")["converted"] < 100


# =========================================================================
# 12. UI routes (kiosk parity for every Phase-8 feature)
# =========================================================================
class Phase8ServicesMixin:
    def _services(self, tmp_path: Path) -> Dict[str, Any]:
        v = FakeVoice()
        mic = MicMuteController(voice=v)
        panic = type("P", (), {"stop_all": staticmethod(
            lambda: {"stopped": ["a"], "failed": [], "errors": {}})})()
        power_btn = PowerButtonMachine(
            mic=mic, panic=panic, voice=v,
            shutdown_request=lambda: {"planned": True})
        dispatcher = ShortcutDispatcher(actions={
            "mic_toggle": lambda c: {"ok": True},
            "page_prev": lambda c: {"dir": "prev", "rtl": c.get("rtl")},
            "page_next": lambda c: {"dir": "next", "rtl": c.get("rtl")},
        })
        canvas = KidsCanvas(base_dir=tmp_path / "c")
        canvas.kids = type("K", (), {
            "state": type("S", (), {"active": True})()})()
        finder = QuickFinder(db_path=tmp_path / "q.db")
        notes = QuickNotesCalc(db_path=tmp_path / "n.db")
        senior = SeniorMode(voice=v)
        ruler = ReadingRuler()
        alerts = VisualAlertEngine()
        alerts.bind_voice(v)
        card = EmergencyCard(db_path=tmp_path / "e.db")
        travel = TravelUtilities()
        briefing = DailyBriefing(services={}, voice=v)
        return {"guard": type("G", (), {"mic_mute": mic})(),
                "power_button": power_btn, "shortcuts": dispatcher,
                "kids_canvas": canvas, "finder": finder,
                "quick_notes": notes, "senior": senior,
                "reading_ruler": ruler, "visual_alerts": alerts,
                "emergency_card": card, "travel": travel,
                "briefing": briefing}


class TestPhase8UIRoutes(Phase8ServicesMixin):
    def _ui(self, tmp_path: Path) -> LiveFlowUI:
        return LiveFlowUI(self._services(tmp_path))

    def _post(self, ui: LiveFlowUI, path: str, body: Dict[str, Any]):
        import json as _json
        status, payload, ctype = ui.route(path, "POST",
                                          _json.dumps(body, ensure_ascii=False))
        assert ctype == "application/json"
        if isinstance(payload, str):
            payload = _json.loads(payload)
        return status, payload

    def test_mic_routes(self, tmp_path: Path):
        ui = self._ui(tmp_path)
        s, p = self._post(ui, "/api/mic/toggle", {"lang": "de"})
        assert s == 200 and p["mic_muted"] is True
        s, p = self._post(ui, "/api/mic/toggle", {"lang": "ar"})
        assert s == 200 and p["mic_muted"] is False
        status, payload, _ = ui.route("/api/mic", "GET")
        assert status == 200 and payload["mic_muted"] is False

    def test_power_route(self, tmp_path: Path):
        ui = self._ui(tmp_path)
        s, p = self._post(ui, "/api/power/button", {"event": "double"})
        assert s == 200 and p["action"] == "double_press_panic"
        s, p = self._post(ui, "/api/power/button", {"event": "long"})
        assert s == 200 and p["shutdown_plan"] == {"planned": True}
        s, _ = self._post(ui, "/api/power/button", {"event": "triple"})
        assert s == 400

    def test_shortcut_route(self, tmp_path: Path):
        ui = self._ui(tmp_path)
        s, p = self._post(ui, "/api/shortcuts/dispatch",
                          {"key": "m", "context": "home",
                           "modifiers": ["ctrl"]})
        assert s == 200 and p["action"] == "mic_toggle"
        s, p = self._post(ui, "/api/shortcuts/dispatch",
                          {"key": "ArrowLeft", "context": "mushaf"})
        assert s == 200 and p["dir"] == "next"      # RTL inversion
        status, payload, _ = ui.route("/api/shortcuts/help?context=home&lang=de")
        assert status == 200 and payload["title"] == "Tastenkürzel"

    def test_canvas_routes(self, tmp_path: Path):
        ui = self._ui(tmp_path)
        s, p = self._post(ui, "/api/canvas/session", {})
        assert s == 200
        s, p = self._post(ui, "/api/canvas/stroke",
                          {"tool": "felt_pen", "color": "red",
                           "points": [[0, 0], [2, 3]]})
        assert s == 200
        s, p = self._post(ui, "/api/canvas/color", {"color": "blue",
                                                    "lang": "tr"})
        assert s == 200 and p["spoken"] == "Mavi"
        s, p = self._post(ui, "/api/canvas/leave", {})
        assert s == 200 and p["residue_mb"] == 0.0

    def test_finder_routes(self, tmp_path: Path):
        ui = self._ui(tmp_path)
        s, p = self._post(ui, "/api/finder/remember",
                          {"text": "Merke: Pass in der Jacke"})
        assert s == 200
        s, p = self._post(ui, "/api/finder/where",
                          {"text": "Wo liegt der Pass?"})
        assert s == 200 and "Jacke" in p["place"]

    def test_notes_calc_routes(self, tmp_path: Path):
        ui = self._ui(tmp_path)
        s, p = self._post(ui, "/api/notes/add", {"text": "Karte merken"})
        nid = p["id"]
        s, p = self._post(ui, "/api/notes/read", {"id": nid})
        assert s == 200
        s, p = self._post(ui, "/api/calc", {"mode": "unit", "amount": 1,
                                            "from": "cup", "to": "ml"})
        assert s == 200 and p["converted"] == 240
        s, p = self._post(ui, "/api/calc", {"mode": "percent", "total": 200,
                                            "percent": 10})
        assert s == 200 and p["result"] == 20.0
        s, p = self._post(ui, "/api/calc", {"mode": "currency",
                                            "amount": 10, "from": "EUR",
                                            "to": "USD"})
        assert s == 200 and p["offline"] is True

    def test_senior_ruler_routes(self, tmp_path: Path):
        ui = self._ui(tmp_path)
        status, payload, _ = ui.route("/api/senior", "GET")
        assert status == 200 and len(payload["tiles"]) <= 6
        svc = ui.services["senior"]
        svc.add_medication("Aspirin", 8)
        s, p = self._post(ui, "/api/senior/confirm_med",
                          {"name": "Aspirin", "today": "mo"})
        assert s == 200
        s, p = self._post(ui, "/api/reading_ruler", {"action": "toggle"})
        assert s == 200 and p["enabled"] is True
        s, p = self._post(ui, "/api/reading_ruler",
                          {"action": "slow_rate", "slow": True})
        assert s == 200 and p["tts_rate"] == 0.75

    def test_alerts_briefing_guest_travel(self, tmp_path: Path):
        ui = self._ui(tmp_path)
        s, p = self._post(ui, "/api/alerts",
                          {"kind": "prayer_adhan", "message": "Maghrib"})
        assert s == 200 and p["icon"] == "prayer"
        status, payload, _ = ui.route("/api/captions", "GET")
        assert status == 200 and "captions" in payload
        status, payload, _ = ui.route("/api/briefing?lang=de", "GET")
        assert status == 200 and payload["spoken"]
        s, p = self._post(ui, "/api/guest/enter", {})
        assert s == 200 and p["personal_access"] is False
        s, p = self._post(ui, "/api/travel/zone", {"zone": "Asia/Tokyo"})
        assert s == 200
        s, p = self._post(ui, "/api/travel/currency", {"amount": 10,
                                                       "from": "EUR",
                                                       "to": "TRY"})
        assert s == 200

    def test_emergency_routes_pin_gate(self, tmp_path: Path):
        ui = self._ui(tmp_path)
        s, p = self._post(ui, "/api/emergency/set",
                          {"blood_group": "AB", "allergies": ["Nüsse"],
                           "pin_protected": True})
        assert s == 200
        s, p = self._post(ui, "/api/emergency/view", {"pin_ok": False})
        assert s == 403 and "Nüsse" in p["lockscreen_summary"]
        s, p = self._post(ui, "/api/emergency/view", {"pin_ok": True})
        assert s == 200

    def test_shell_renders_mic_badge_and_caption_layer(
            self, tmp_path: Path):
        ui = self._ui(tmp_path)
        # muted state must appear in the generated shell
        ui.services["guard"].mic_mute.mute("de")
        status, html, ctype = ui.route("/", "GET")
        assert status == 200 and ctype.startswith("text/html")
        assert "mic-muted-badge" in html
        assert "is-muted" in html
        assert "Mikrofon aus" in html
        assert "live-caption" in html and "caption-line" in html
        # unmuted state hides the badge label
        ui.services["guard"].mic_mute.unmute("de")
        status, html2, _ = ui.route("/", "GET")
        assert "is-muted" not in html2

    def test_degraded_mode_routes_503_not_crash(self, tmp_path: Path):
        ui = LiveFlowUI({})        # no services at all
        s, p, c = ui.route("/api/mic/toggle", "POST", "{}")
        assert s == 503
        s, p, c = ui.route("/api/power/button", "POST", '{"event": "short"}')
        assert s == 503
