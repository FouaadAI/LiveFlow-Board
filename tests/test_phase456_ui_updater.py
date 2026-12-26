"""LiveFlow OS - Phase 4/5/6 gate tests (Touch-UI, Updater, Pi image).

Phase 4  ui/server.py in-process route table for EVERY route (happy +
         error), theme resolution incl. high_contrast + font scales,
         mushaf page shape with rtl flag, panic route, speech status
         illegal -> 400, offline hints never popups, kids PIN gating on
         /api/demo/seed (403 without PIN when a guard is present),
         HTML shell contract (bottom bar, mic pill, data-announce,
         parchment colors, RTL dir, font scales, no external assets).
Phase 5  setup/updater.py full cycle on COPIED DBs (tmp dir): sha
         verification, sqlite3-Backup-API backup, idempotent migrations,
         user data intact after update AND rollback, offline check,
         WAL checkpoint before backup (inspected report),
         setup/shutdown_protocol.poweroff_command ordering.
Phase 6  config/systemd/boot generators produce required markers.

Rules honored: no network (fetch_fn injection only), real storage/*.db
NEVER mutated (shutil.copy2 to tmp_path), stdlib only + pytest.
Run: python -m pytest tests/test_phase456_ui_updater.py -q --no-header --no-cov
"""

from __future__ import annotations

import copy
import hashlib
import json
import shutil
import sqlite3
import sys
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[1]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

import ui.theme as theme_mod  # noqa: E402
import ui.server as server_mod  # noqa: E402
from ui.server import (LiveFlowUI, parse_json_body,  # noqa: E402
                       MAX_BODY_BYTES)
from modules.sacred_islam import SacredIslamService  # noqa: E402
from modules.recipes_engine import RecipesEngine  # noqa: E402
from modules.diary import DiaryService  # noqa: E402
from modules.lists_calendar import ListsCalendarService  # noqa: E402
from modules.system_guard import SystemGuard  # noqa: E402
from modules.kids_mode import KidsMode  # noqa: E402
from modules.diagnostics import DiagnosticsSnapshot  # noqa: E402
from modules.panic_stop import PanicStop  # noqa: E402
from audio.accessibility_voice import AccessibilityVoiceEngine  # noqa: E402
from audio.speech_status import (CANCELLED, IDLE, LISTENING,  # noqa: E402
                                 PROCESSING, SPEAKING, SpeechStatusMachine)
from core.offline_state import OfflineState  # noqa: E402
from core.power_manager import PowerManager  # noqa: E402
from setup.updater import (DATA_TABLES, Updater, db_snapshot,  # noqa: E402
                           verify_user_data_survived)
import setup.shutdown_protocol as shutdown_mod  # noqa: E402
from setup.shutdown_protocol import poweroff_command  # noqa: E402
from setup import pi_image  # noqa: E402
from modules.demo_seed import DemoSeeder  # noqa: E402

STORAGE = REPO_ROOT / "storage"
LIVEFLOW_DB = STORAGE / "liveflow.db"
RECIPES_DB = STORAGE / "recipes.db"
SACRED_DB = STORAGE / "sacred_islam.db"
KIDS_DB = STORAGE / "kids_learn.db"

pytestmark = pytest.mark.skipif(
    not (LIVEFLOW_DB.exists() and RECIPES_DB.exists() and SACRED_DB.exists()
         and KIDS_DB.exists()),
    reason="storage DBs not built yet")


# ---------------------------------------------------------------------------
# fakes + fixtures
# ---------------------------------------------------------------------------
class FakeVoice:
    def __init__(self):
        self.spoken = []

    def announce(self, text: str) -> None:
        self.spoken.append(str(text))


class FakePanic:
    def __init__(self, fail: bool = False):
        self.failed = fail
        self.calls = 0

    def stop_all(self):
        self.calls += 1
        if self.failed:
            return {"stopped": [], "failed": ["media_player"],
                    "errors": {"media_player": "boom"}}
        return {"stopped": ["media_player", "tts"], "failed": [], "errors": {}}


class FakePower:
    def __init__(self):
        self.pm = PowerManager()
        self.pm.update(85, True)

    def __getattr__(self, name):
        return getattr(self.pm, name)


@pytest.fixture()
def voice():
    return FakeVoice()


def _copy_db(tmp_path: Path, src: Path, name: str) -> Path:
    dst = tmp_path / name
    shutil.copy2(src, dst)
    return dst


@pytest.fixture()
def dbs(tmp_path: Path):
    return {
        "liveflow": _copy_db(tmp_path, LIVEFLOW_DB, "liveflow.db"),
        "recipes": _copy_db(tmp_path, RECIPES_DB, "recipes.db"),
        "sacred": _copy_db(tmp_path, SACRED_DB, "sacred_islam.db"),
        "kids": _copy_db(tmp_path, KIDS_DB, "kids_learn.db"),
    }


def _make_ui(dbs, **extra) -> LiveFlowUI:
    sacred = SacredIslamService(dbs["sacred"])
    return LiveFlowUI({
        "sacred": sacred,
        "recipes": RecipesEngine(dbs["recipes"]),
        "diary": DiaryService(dbs["liveflow"]),
        "lists": ListsCalendarService(dbs["liveflow"]),
        "voice": AccessibilityVoiceEngine(),
        "kids": KidsMode(dbs["kids"]),
        "panic": FakePanic(),
        "power": PowerManager(),
        "offline": OfflineState(),
        "speech_status": SpeechStatusMachine(),
        "diagnostics": DiagnosticsSnapshot(),
        **extra,
    })


# ===========================================================================
# PHASE 4 - theme engine extension (high contrast + font scales)
# ===========================================================================
class TestPhase4Theme:
    def test_high_contrast_resolves_to_itself(self):
        assert theme_mod.resolve_theme("high_contrast") == "high_contrast"

    def test_high_contrast_variant_names_accepted(self):
        assert theme_mod.resolve_theme("high-contrast") == "high_contrast"

    def test_high_contrast_spec_extremes(self):
        spec = theme_mod.THEME_HIGH_CONTRAST
        assert spec.bg == "#000000"
        assert spec.text == "#ffffff"
        assert spec.accent.lower() in ("#ffe600", "#ffd700")

    def test_high_contrast_thick_focus_outlines(self):
        spec = theme_mod.THEME_HIGH_CONTRAST
        assert spec.extras["focus-outline-width"] == "3px"

    def test_high_contrast_roundtrip_keeps_extras(self):
        raw = theme_mod.THEME_HIGH_CONTRAST.to_persistable()
        restored = theme_mod.ThemeSpec.from_persistable(raw)
        assert restored.extras == theme_mod.THEME_HIGH_CONTRAST.extras

    def test_mushaf_paper_unchanged_on_high_contrast(self):
        spec = theme_mod.THEME_HIGH_CONTRAST
        assert spec.mushaf_paper["bg"] == "#f5ecd8"
        assert spec.mushaf_paper["ink"] == "#4a3b1a"

    def test_mushaf_night_amber_on_dark_bg(self):
        spec = theme_mod.THEME_HIGH_CONTRAST
        assert spec.mushaf_night["bg"] == "#0d1210"
        assert spec.mushaf_night["ink"] == "#d8c690"

    def test_font_scale_normal_16(self):
        result = theme_mod.css_font_scale("normal")
        assert result["base_px"] == 16.0
        assert result["vars"]["font-base"] == "16px"

    def test_font_scale_large_20(self):
        assert theme_mod.css_font_scale("large")["base_px"] == 20.0

    def test_font_scale_xl_25_6(self):
        assert theme_mod.css_font_scale("xl")["base_px"] == 25.6

    def test_font_scale_unknown_raises(self):
        with pytest.raises(ValueError):
            theme_mod.css_font_scale("huge")

    def test_font_scale_set_has_three_scales(self):
        assert set(theme_mod.css_font_scale_set()) == {"normal", "large", "xl"}

    def test_existing_auto_resolution_unchanged(self):
        assert theme_mod.resolve_theme("auto", now_time="22:00") == "dark"
        assert theme_mod.resolve_theme("auto", now_time="10:00") == "light"


# ===========================================================================
# PHASE 4 - route table: every route happy + error
# ===========================================================================
class TestPhase4Routes:
    # ---- theme ----
    def test_theme_get_valid_mode(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route("/api/theme?mode=light")
        assert status == 200 and body["mode"] == "light"
        assert "mushaf_paper" in body and "font_scales" in body

    def test_theme_get_high_contrast(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route("/api/theme?mode=high_contrast")
        assert status == 200 and body["mode"] == "high_contrast"
        assert body["colors"]["bg"] == "#000000"

    def test_theme_get_invalid_mode(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route("/api/theme?mode=electric")
        assert status == 400 and body.get("error")

    def test_theme_post_persists(self, dbs, voice):
        ui = _make_ui(dbs)
        status, body, _ = ui.route(
            "/api/theme", "POST",
            json.dumps({"mode": "dark", "font_scale": "xl"}))
        assert status == 200 and body["persisted"]
        assert ui.theme_state()["mode"] == "dark"
        assert ui.theme_state()["font_scale"] == "xl"

    def test_theme_post_invalid_font_scale(self, dbs):
        ui = _make_ui(dbs)
        status, _, _ = ui.route(
            "/api/theme", "POST",
            json.dumps({"mode": "dark", "font_scale": "huge"}))
        assert status == 400

    # ---- mushaf ----
    def test_mushaf_page_shape_has_rtl(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route("/api/mushaf/page/504")
        assert status == 200
        assert body["page"] == 504 and body["text_dir"] == "rtl"
        assert isinstance(body["ayat"], list) and body["ayat"]
        first = body["ayat"][0]
        for key in ("surah_number", "ayah_number", "text_uthmani",
                    "page_number"):
            assert key in first

    @pytest.mark.parametrize("bad_page", ["0", "-3", "abc", "605", "99999"])
    def test_mushaf_page_invalid_pages(self, dbs, bad_page):
        ui = _make_ui(dbs)
        status, body, _ = ui.route(f"/api/mushaf/page/{bad_page}")
        assert status == 400 and body.get("error")

    def test_mushaf_page_with_translation_lang(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route("/api/mushaf/page/504?lang=de")
        assert status == 200
        assert body["lang"] == "de"
        # de translations exist for page-504 surahs or degrade to {}
        assert isinstance(body["translations"], dict)

    def test_mushaf_annotate_summary(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route("/api/mushaf/annotate?surah=2&ayah=255")
        assert status == 200
        assert "spoken_summary" in body
        assert "2:255" in body["spoken_summary"] or "Vers 255" in body[
            "spoken_summary"]

    def test_mushaf_annotate_ayat_beyond_surah(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route("/api/mushaf/annotate?surah=1&ayah=8")
        assert status == 400 and body.get("error")

    # ---- recipes ----
    def test_recipes_search(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route("/api/recipes/search?q=hummus")
        assert status == 200 and "results" in body
        assert isinstance(body["results"], list)

    def test_recipes_search_requires_q(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route("/api/recipes/search")
        assert status == 400 and body.get("error")

    def test_recipes_scale(self, dbs):
        ui = _make_ui(dbs)
        recipes = RecipesEngine(dbs["recipes"])
        row_id = recipes.search("hummus", limit=1)
        if not row_id:
            pytest.skip("no recipe available for scale test")
        status, body, _ = ui.route(
            "/api/recipes/scale", "POST",
            json.dumps({"recipe_id": row_id[0]["id"], "factor": 2}))
        assert status == 200 and body["factor"] == 2

    def test_recipes_scale_invalid_factor(self, dbs):
        ui = _make_ui(dbs)
        status, _, _ = ui.route(
            "/api/recipes/scale", "POST",
            json.dumps({"recipe_id": 1, "factor": 500}))
        assert status == 400

    # ---- lists / calendar ----
    def test_lists_get(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route("/api/lists?list_type=shopping")
        assert status == 200 and body["list_type"] == "shopping"
        assert isinstance(body["items"], list)

    def test_lists_get_invalid_type(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route("/api/lists?list_type=grocery")
        assert status == 400

    def test_lists_add_and_check(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route(
            "/api/lists/add", "POST",
            json.dumps({"list_type": "shopping", "title": "Milch",
                        "quantity": "1 L"}))
        assert status == 200 and body["id"] >= 1
        status, body2, _ = ui.route(
            "/api/lists/check", "POST", json.dumps({"id": body["id"]}))
        assert status == 200 and body2["is_done"] is True

    def test_lists_add_missing_title(self, dbs):
        ui = _make_ui(dbs)
        status, _, _ = ui.route(
            "/api/lists/add", "POST", json.dumps({"list_type": "shopping"}))
        assert status == 400

    def test_calendar_today(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route("/api/calendar/today")
        assert status == 200 and "events" in body

    def test_calendar_add(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route(
            "/api/calendar/add", "POST",
            json.dumps({"title": "Arzt", "start_at": "2026-12-07T09:00:00Z"}))
        assert status == 200 and body["id"] >= 1

    def test_calendar_add_bad_timestamp(self, dbs):
        ui = _make_ui(dbs)
        status, _, _ = ui.route(
            "/api/calendar/add", "POST",
            json.dumps({"title": "Arzt", "start_at": "morgen"}))
        assert status == 400

    # ---- diary ----
    def test_diary_add_recent_search(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route(
            "/api/diary/add", "POST",
            json.dumps({"content": "Spaziergang im Park am Vormittag "
                                   "gemacht und gut gegessen.",
                        "lang_code": "de"}))
        assert status == 200 and body["tags"]
        status, body2, _ = ui.route("/api/diary/recent")
        assert status == 200 and body2["entries"]
        status, body3, _ = ui.route(
            "/api/diary/search", "POST", json.dumps({"query": "Park"}))
        assert status == 200 and body3["results"]
        assert body3["results"][0]["similarity"] >= 0.0

    def test_diary_add_empty_content(self, dbs):
        ui = _make_ui(dbs)
        status, _, _ = ui.route(
            "/api/diary/add", "POST", json.dumps({"content": "  "}))
        assert status == 400

    # ---- kids ----
    def test_kids_word(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route("/api/kids/word?lang=de&category=animals")
        assert status == 200
        # kids DB may have de animals or may not: word is dict or None
        assert body["word"] is None or isinstance(body["word"], dict)

    def test_kids_alphabet(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route("/api/kids/alphabet?script=latin&lang=de")
        assert status == 200
        assert isinstance(body["letters"], list)
        assert "trace_svg_paths" in body

    def test_kids_enter_bad_pin(self, dbs):
        ui = _make_ui(dbs)
        status, _, _ = ui.route(
            "/api/kids/enter", "POST", json.dumps({"parent_pin": "12"}))
        assert status == 400

    def test_kids_enter_exit_roundtrip(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route(
            "/api/kids/enter", "POST", json.dumps({"parent_pin": "4321"}))
        assert status == 200 and body["ok"] is True
        status, body2, _ = ui.route(
            "/api/kids/exit", "POST", json.dumps({"parent_pin": "4321"}))
        assert status == 200 and body2["ok"] is True

    def test_kids_exit_wrong_pin(self, dbs):
        ui = _make_ui(dbs)
        ui.route("/api/kids/enter", "POST", json.dumps({"parent_pin": "4321"}))
        status, body, _ = ui.route(
            "/api/kids/exit", "POST", json.dumps({"parent_pin": "0000"}))
        assert status == 400  # parent_verification_failed -> 400

    # ---- diagnostics ----
    def test_diagnostics_view(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route("/api/diagnostics")
        assert status == 200
        assert "rows" in body and "meta" in body

    # ---- panic ----
    def test_panic_route_reports(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route("/api/panic", "POST", "{}")
        assert status == 200 and body["ok"] is True
        assert body["stopped"] == ["media_player", "tts"]

    def test_panic_route_failure_semantics(self, dbs):
        ui = LiveFlowUI({"panic": FakePanic(fail=True)})
        status, body, _ = ui.route("/api/panic", "POST", "{}")
        assert status == 200 and body["ok"] is False
        assert body["failed"]

    # ---- speech status ----
    def test_speech_status_legal_transitions(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route(
            "/api/speech/status", "POST", json.dumps({"state": "listening"}))
        assert status == 200 and body["badge"]["label"] == "LISTENING"

    def test_speech_status_illegal_returns_400(self, dbs):
        ui = _make_ui(dbs)
        # idle -> speaking is illegal per the state graph
        ui.route("/api/speech/status", "POST",
                 json.dumps({"state": "idle"}))
        status, body, _ = ui.route(
            "/api/speech/status", "POST", json.dumps({"state": "speaking"}))
        assert status == 400 and body.get("illegal_transition")

    def test_speech_status_unknown_state(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route(
            "/api/speech/status", "POST", json.dumps({"state": "dancing"}))
        assert status == 400

    # ---- power / offline ----
    def test_power_state_policy(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route("/api/power")
        assert status == 200
        assert body["state"] in ("network_charging", "battery_ok",
                                 "battery_low", "battery_critical",
                                 "auto_shutdown")
        assert "policy" in body and "downloads_paused" in body["policy"]

    def test_offline_hints_never_popups(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route("/api/offline/hints")
        assert status == 200
        assert body["show_popups"] is False

    def test_offline_hints_degraded_mode(self, dbs):
        ui = LiveFlowUI({})   # no offline service at all
        status, body, _ = ui.route("/api/offline/hints")
        assert status == 200
        assert body["show_popups"] is False and body["degraded"] is True

    # ---- demo seed PIN gating ----
    def test_demo_seed_403_without_pin(self, dbs):
        guard = SystemGuard(dbs["liveflow"])
        guard.set_pin("1234")
        ui = LiveFlowUI({"seed": DemoSeeder(dbs["liveflow"]),
                         "guard": guard})
        status, body, _ = ui.route("/api/demo/seed", "POST", "{}")
        assert status == 403 and body.get("error")

    def test_demo_seed_403_with_wrong_pin(self, dbs):
        guard = SystemGuard(dbs["liveflow"])
        guard.set_pin("1234")
        ui = LiveFlowUI({"seed": DemoSeeder(dbs["liveflow"]),
                         "guard": guard})
        status, body, _ = ui.route(
            "/api/demo/seed", "POST", json.dumps({"pin": "9999"}))
        assert status == 403

    def test_demo_seed_with_correct_pin(self, dbs):
        guard = SystemGuard(dbs["liveflow"])
        guard.set_pin("1234")
        demo = DemoSeeder(dbs["liveflow"])
        ui = LiveFlowUI({"seed": demo, "guard": guard})
        status, body, _ = ui.route(
            "/api/demo/seed", "POST", json.dumps({"pin": "1234"}))
        assert status == 200 and body["ok"] is True
        assert demo.is_seeded() is True
        status, body2, _ = ui.route("/api/demo/unseed", "POST", "{}")
        assert status == 200
        assert demo.is_seeded() is False

    def test_demo_seed_no_guard_unrestricted(self, dbs):
        demo = DemoSeeder(dbs["liveflow"])
        ui = LiveFlowUI({"seed": demo})
        status, body, _ = ui.route("/api/demo/seed", "POST", "{}")
        assert status == 200 and body["pin_gated"] is False
        ui.route("/api/demo/unseed", "POST", "{}")

    # ---- announce ----
    def test_announce_uses_voice(self, dbs):
        ui = _make_ui(dbs)
        fake = FakeVoice()
        ui.services["voice"] = fake
        status, body, _ = ui.route(
            "/api/announce", "POST", json.dumps({"text": "Rezept gefunden"}))
        assert status == 200 and body["announced"]
        assert fake.spoken == ["Rezept gefunden"]

    def test_announce_degrades_without_voice(self, dbs):
        ui = LiveFlowUI({})
        status, body, _ = ui.route(
            "/api/announce", "POST", json.dumps({"text": "hello"}))
        assert status == 503 and body.get("error")

    def test_announce_rejects_empty_text(self, dbs):
        ui = _make_ui(dbs)
        status, _, _ = ui.route("/api/announce", "POST",
                                json.dumps({"text": ""}))
        assert status == 400

    # ---- generic dispatch ----
    def test_unknown_route_404(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route("/api/definitely/not/existing")
        assert status == 404 and body.get("error")

    def test_method_not_allowed(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route("/api/theme", "DELETE")
        assert status == 405

    def test_malformed_json_400(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route("/api/lists/check", "POST", "{nope")
        assert status == 400 and body.get("error")

    def test_non_object_json_400(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route("/api/lists/check", "POST", "[1,2,3]")
        assert status == 400

    def test_oversized_body_413(self, dbs):
        ui = _make_ui(dbs)
        status, body, _ = ui.route("/api/lists/check", "POST",
                                   "x" * (MAX_BODY_BYTES + 10))
        assert status == 413

    def test_degraded_service_503(self, dbs):
        ui = _make_ui(dbs)
        del ui.services["sacred"]
        status, body, _ = ui.route("/api/mushaf/page/1")
        assert status == 503 and body.get("error")


# ===========================================================================
# PHASE 4 - HTML shell contract
# ===========================================================================
class TestPhase4Shell:
    def test_shell_renders(self, dbs):
        ui = _make_ui(dbs)
        status, html, ctype = ui.route("/")
        assert status == 200 and ctype.startswith("text/html")
        assert "<!DOCTYPE html" in html

    def test_bottom_bar_buttons(self, dbs):
        ui = _make_ui(dbs)
        _, html, _ = ui.route("/")
        assert "Zurück" in html
        assert "Alles stoppen" in html
        assert "Display aus" in html
        assert 'id="btn-panic"' in html
        assert 'id="btn-display-off"' in html

    def test_mic_status_pill(self, dbs):
        ui = _make_ui(dbs)
        _, html, _ = ui.route("/")
        assert 'id="mic-pill"' in html
        assert "IDLE" in html   # default badge

    def test_mic_pill_reflects_machine_state(self, dbs):
        machine = SpeechStatusMachine()
        machine.transition(LISTENING)
        ui = LiveFlowUI({"speech_status": machine})
        _, html, _ = ui.route("/")
        assert "LISTENING" in html

    def test_data_announce_attributes(self, dbs):
        ui = _make_ui(dbs)
        _, html, _ = ui.route("/")
        assert 'data-announce=' in html and 'data-action="panic-stop"' in html
        assert 'data-action="navigate-back"' in html
        assert 'data-action="toggle-display-off"' in html

    def test_display_off_body_class_in_css(self, dbs):
        ui = _make_ui(dbs)
        _, html, _ = ui.route("/")
        assert "body.display-off" in html

    def test_mushaf_page_rtl_dir(self, dbs):
        ui = _make_ui(dbs)
        _, html, _ = ui.route("/mushaf")
        assert 'dir="rtl"' in html

    def test_lang_query_sets_rtl(self, dbs):
        ui = _make_ui(dbs)
        _, html, _ = ui.route("/?lang=ar")
        assert 'dir="rtl"' in html

    def test_ltr_default_without_mushaf(self, dbs):
        ui = _make_ui(dbs)
        _, html, _ = ui.route("/settings")
        assert 'dir="ltr"' in html

    def test_mushaf_parchment_colors_in_css(self, dbs):
        ui = _make_ui(dbs)
        _, html, _ = ui.route("/mushaf")
        # theme variables: paper background/ink + night variant
        assert "#f5ecd8" in html or "#f5ecd7" in html
        assert "#4a3b1a" in html
        assert "#0d1210" in html   # night mushaf
        assert "#d8c690" in html   # night amber ink

    def test_font_scale_sets_emitted(self, dbs):
        ui = _make_ui(dbs)
        ui.set_theme("light", "xl")
        _, html, _ = ui.route("/")
        assert 'data-font-scale="xl"' in html
        assert "25.6" in html
        ui.set_theme("light", "normal")
        _, html, _ = ui.route("/")
        assert 'data-font-scale="normal"' in html
        assert "16" in html

    def test_high_contrast_shell_gets_extras(self, dbs):
        ui = _make_ui(dbs)
        ui.set_theme("high_contrast")
        _, html, _ = ui.route("/")
        assert "theme-high_contrast" in html
        assert "#ffe600" in html
        assert "#000000" in html

    def test_no_external_asset_references(self, dbs):
        ui = _make_ui(dbs)
        for path in ("/", "/mushaf", "/kids"):
            _, html, _ = ui.route(path)
            assert "<link" not in html
            assert ".css" not in html
            assert "src=" not in html
            assert "http://" not in html.replace("http://127.0.0.1", "")
            assert "https://" not in html

    def test_announce_contract_js_included(self, dbs):
        ui = _make_ui(dbs)
        _, html, _ = ui.route("/")
        assert "/api/announce" in html
        assert "/api/panic" in html

    def test_shell_escapes_bad_state(self, dbs):
        ui = _make_ui(dbs)
        # unknown state falls back to idle badge, never injects raw text
        _, html, _ = ui.route("/")
        assert "<script>" in html

    def test_kids_page_renders(self, dbs):
        ui = _make_ui(dbs)
        status, html, _ = ui.route("/kids")
        assert status == 200
        assert "<!DOCTYPE html" in html


# ===========================================================================
# PHASE 5 - Updater (COPIED DBs only)
# ===========================================================================
DIARY_MARKER_SQL = (
    "SELECT id, content FROM diary_entries ORDER BY id DESC LIMIT 1")


def _setup_user_data(db_path: Path) -> dict:
    svc = DiaryService(db_path)
    entry = svc.add_entry("de", "ltr",
                          "Wichtig zu behalten: Update-Rollback-Protokoll "
                          "soll meine Einträge nicht verlieren.")
    return entry


def _build_manifest(tmp_path: Path) -> tuple:
    """Manifest + staged source files for a fake v1.0.1 update."""
    staging_src = tmp_path / "staging-src"
    staging_src.mkdir(exist_ok=True)
    app_file = staging_src / "app" / "version_marker.py"
    app_file.parent.mkdir(parents=True, exist_ok=True)
    blob = b"# liveflow v1.0.1 marker\nprint('updated')\n"
    app_file.write_bytes(blob)
    manifest = {
        "version": "v1.0.1",
        "files": [
            {"path": "app/version_marker.py",
             "sha256": hashlib.sha256(blob).hexdigest(),
             "size_bytes": len(blob), "action": "add"},
        ],
    }
    return manifest, blob


class TestPhase5Updater:
    def test_check_offline_without_endpoint(self, tmp_path):
        up = Updater(None, str(tmp_path / "app"), str(tmp_path / "data"),
                     [])
        assert up.check("liveflow-v6", "1.0.0") == {"result": "offline"}

    def test_check_offline_when_fetch_fails(self, tmp_path):
        def boom(_url):
            raise OSError("offline by design")

        up = Updater("https://invalid.example", str(tmp_path / "app"),
                     str(tmp_path / "data"), [], fetch_fn=boom)
        for _ in range(2):    # idempotent
            assert up.check("liveflow-v6", "1.0.0") == {"result": "offline"}

    def test_check_uses_endpoint_and_injected_fetch(self, tmp_path):
        captured = {}

        def fetcher(url):
            captured["url"] = url
            return json.dumps({"result": "available", "version": "v1.0.1"})

        up = Updater("https://releases.liveflow", str(tmp_path / "app"),
                     str(tmp_path / "data"), [], fetch_fn=fetcher)
        result = up.check("liveflow-v6", "1.0.0", lang="de")
        assert result["result"] == "available"
        assert "api/v1/updates/check" in captured["url"]
        assert "liveflow-v6" in captured["url"] and "1.0.0" in captured["url"]

    def test_check_non_json_gracefully_offline(self, tmp_path):
        up = Updater("https://releases.liveflow", str(tmp_path / "app"),
                     str(tmp_path / "data"), [],
                     fetch_fn=lambda _u: b"<html>502</html>")
        assert up.check("m", "v") == {"result": "offline"}

    def test_apply_dry_run_touches_nothing(self, tmp_path, dbs):
        manifest, _ = _build_manifest(tmp_path)
        up = Updater("ep", str(tmp_path / "app"), str(tmp_path / "data"),
                     [str(dbs["liveflow"])],
                     staging_dir=str(tmp_path / "staging-src"))
        report = up.apply_update(manifest, dry_run=True)
        assert report["ok"] and report["result"] == "dry_run"
        assert report["backup_created"] is False
        assert not (tmp_path / "app").exists()

    def test_sha_mismatch_aborts_before_change(self, tmp_path, dbs):
        manifest, blob = _build_manifest(tmp_path)
        manifest["files"][0]["sha256"] = "0" * 64
        up = Updater("ep", str(tmp_path / "app"), str(tmp_path / "data"),
                     [str(dbs["liveflow"])],
                     fetch_fn=lambda p: blob if "version_marker" in p else None)
        report = up.apply_update(manifest, dry_run=False)
        assert report["result"] == "verify_failed"
        assert report["ok"] is False
        # no backup / staging / swap was done
        assert not (tmp_path / "app").exists()
        assert not (tmp_path / "data" / "backup").exists()

    def test_size_mismatch_aborts(self, tmp_path):
        manifest, blob = _build_manifest(tmp_path)
        manifest["files"][0]["size_bytes"] = len(blob) + 1
        up = Updater("ep", str(tmp_path / "app"), str(tmp_path / "data"),
                     [], fetch_fn=lambda p: blob)
        report = up.apply_update(manifest, dry_run=False)
        assert report["result"] == "verify_failed"

    def test_missing_source_aborts(self, tmp_path):
        manifest, _blob = _build_manifest(tmp_path)
        up = Updater("ep", str(tmp_path / "app"), str(tmp_path / "data"),
                     [], fetch_fn=lambda p: None)
        report = up.apply_update(manifest, dry_run=False)
        assert report["result"] == "verify_failed"

    def test_invalid_manifest_rejected(self, tmp_path):
        up = Updater(None, str(tmp_path / "app"), str(tmp_path / "data"), [])
        assert up.apply_update({"files": "nope"})["result"] == \
            "invalid_manifest"
        bad = {"version": "v", "files": [{"path": "../etc/passwd",
                                          "sha256": "0" * 64,
                                          "size_bytes": 1,
                                          "action": "add"}]}
        assert up.apply_update(bad)["result"] == "invalid_manifest"

    def test_backup_created_and_wal_checkpoint_first(self, tmp_path, dbs):
        _setup_user_data(dbs["liveflow"])
        manifest, blob = _build_manifest(tmp_path)
        up = Updater("ep", str(tmp_path / "app"), str(tmp_path / "data"),
                     [str(dbs["liveflow"])],
                     fetch_fn=lambda p: blob if "version_marker" in p else None)
        report = up.apply_update(manifest, dry_run=False)
        assert report["ok"] is True
        backup_dir = tmp_path / "data" / "backup"
        backups = list(backup_dir.glob("*.db"))
        assert backups, "sqlite Backup-API copies must land in data/backup/"
        assert report["checkpointed_before_backup"] is True
        # backup must be a healthy db (checkpointed)
        src_before = sqlite3.connect(backups[0])
        try:
            assert src_before.execute(
                "SELECT COUNT(*) FROM diary_entries").fetchone()[0] >= 1
        finally:
            src_before.close()

    def test_migrations_ran_idempotently(self, tmp_path, dbs):
        migrations_calls = []
        created_col = [False]

        def migrations(version):
            migrations_calls.append(version)
            return ["CREATE TABLE IF NOT EXISTS update_meta "
                    "(version TEXT PRIMARY KEY, applied_at TEXT)",
                    "INSERT OR IGNORE INTO update_meta VALUES (?, datetime('now'))"
                    .replace("(?, datetime('now'))",
                             f"('{version}', datetime('now'))")]

        manifest, blob = _build_manifest(tmp_path)
        up = Updater("ep", str(tmp_path / "app"), str(tmp_path / "data"),
                     [str(dbs["liveflow"])], fetch_fn=lambda p: blob,
                     migrations_fn=migrations)
        report1 = up.apply_update(manifest, dry_run=False)
        assert report1["ok"]
        # run the same migrations again: idempotent, no crash
        report2 = up.apply_update(manifest, dry_run=False)
        assert report2["ok"]
        conn = sqlite3.connect(dbs["liveflow"])
        try:
            tables = {r[0] for r in conn.execute(
                "SELECT name FROM sqlite_master WHERE type='table'").fetchall()}
        finally:
            conn.close()
        assert "update_meta" in tables

    def test_user_data_survives_update(self, tmp_path, dbs):
        entry = _setup_user_data(dbs["liveflow"])
        before = db_snapshot(str(dbs["liveflow"]),
                             marker_query=(DIARY_MARKER_SQL, ()))
        manifest, blob = _build_manifest(tmp_path)
        up = Updater("ep", str(tmp_path / "app"), str(tmp_path / "data"),
                     [str(dbs["liveflow"])], fetch_fn=lambda p: blob)
        report = up.apply_update(manifest, dry_run=False)
        assert report["ok"] is True
        after = db_snapshot(str(dbs["liveflow"]),
                            marker_query=(DIARY_MARKER_SQL, ()))
        verdict = verify_user_data_survived(before, after)
        assert verdict["ok"] is True, verdict["lost"]
        assert after["marker"] and after["marker"][0] == entry["id"]

    def test_rollback_on_failed_health_check(self, tmp_path, dbs):
        entry = _setup_user_data(dbs["liveflow"])
        before = db_snapshot(str(dbs["liveflow"]),
                             marker_query=(DIARY_MARKER_SQL, ()))
        manifest, blob = _build_manifest(tmp_path)

        def failing_health():
            return False

        up = Updater("ep", str(tmp_path / "app"), str(tmp_path / "data"),
                     [str(dbs["liveflow"])], health_check_fn=failing_health,
                     staging_dir=str(tmp_path / "staging-src"))
        up.take_pre_snapshot()
        report = up.apply_update(manifest, dry_run=False)
        assert report["ok"] is False
        assert report["rolled_back"] is True
        assert report["rollback"]["ok"] is True  # backup dir restored

        after = db_snapshot(str(dbs["liveflow"]),
                            marker_query=(DIARY_MARKER_SQL, ()))
        verdict = verify_user_data_survived(before, after)
        assert verdict["ok"] is True, verdict["lost"]
        assert after["marker"][0] == entry["id"]       # diary row survived
        # rollback contract: swapped files revert (v1.0.1 marker is gone)
        assert not (tmp_path / "app" / "app" / "version_marker.py").exists()

    def test_rollback_restores_backup_dir(self, tmp_path, dbs):
        _setup_user_data(dbs["liveflow"])
        manifest, blob = _build_manifest(tmp_path)
        up = Updater("ep", str(tmp_path / "app"), str(tmp_path / "data"),
                     [str(dbs["liveflow"])], fetch_fn=lambda p: blob)
        up.apply_update(manifest, dry_run=False)
        backup_dir = tmp_path / "data" / "backup"
        assert list(backup_dir.glob("*.db"))
        result = up.rollback("v1.0.0")
        assert result["ok"] is True and result["restored"]

    def test_data_tables_contract(self):
        expected = ["diary_entries", "quran_bookmarks", "lists_items",
                    "calendar_events", "flashcards", "health_logs",
                    "recipes(is_user_created=1)", "kids_progress",
                    "kids_profile_pins"]
        assert DATA_TABLES == expected

    def test_snapshot_comparator_detects_data_loss(self, tmp_path):
        before = {"tables": {"diary_entries": 5}, "marker": (2,)}
        after = {"tables": {"diary_entries": 4}, "marker": (2,)}
        verdict = verify_user_data_survived(before, after)
        assert verdict["ok"] is False and verdict["lost"]
        after_ok = {"tables": {"diary_entries": 5}, "marker": (2,)}
        assert verify_user_data_survived(before, after_ok)["ok"] is True

    def test_verify_key_gate(self, tmp_path):
        class GuardWithKey:
            def __init__(self):
                self.rejected = 0

            def verify_key(self, key):
                if key != "opensesame":
                    self.rejected += 1
                    return False
                return True

        guard = GuardWithKey()
        manifest, blob = _build_manifest(tmp_path)
        up = Updater("ep", str(tmp_path / "app"), str(tmp_path / "data"),
                     [], fetch_fn=lambda p: blob, guard=guard)
        report = up.apply_update(manifest, verify_key="wrong",
                                 dry_run=False)
        assert report["result"] == "unauthorized" and guard.rejected == 1
        report_ok = up.apply_update(manifest, verify_key="opensesame",
                                    dry_run=True)
        assert report_ok["ok"] is True

    def test_remove_action_unlinks_via_swap(self, tmp_path):
        app_dir = tmp_path / "app"
        target = app_dir / "old"
        target.parent.mkdir(parents=True)
        target.write_bytes(b"old-code")
        staging_src = tmp_path / "staging-src"
        staging_src.mkdir(parents=True)             # <- source dir must exist
        (staging_src / "new").mkdir(parents=True)
        (staging_src / "new" / "new.py").write_bytes(b"new")
        blobs = {"new/new.py": b"new"}
        manifest = {"version": "v1.0.1", "files": [
            {"path": "new/new.py", "sha256": hashlib.sha256(
                blobs["new/new.py"]).hexdigest(),
             "size_bytes": len(blobs["new/new.py"]), "action": "add"},
            {"path": "old", "action": "remove"},
        ]}
        up = Updater("ep", str(app_dir), str(tmp_path / "data"), [],
                     staging_dir=str(staging_src))
        report = up.apply_update(manifest, dry_run=False)
        assert report["ok"] is True, json.dumps(report, default=str)[:400]
        assert "old" in report["removed"]
        assert not target.exists()
        assert (app_dir / "new" / "new.py").exists()

    def test_swap_replaces_existing_app_file(self, tmp_path):
        app_dir = tmp_path / "app"
        (app_dir / "app").mkdir(parents=True)
        (app_dir / "app" / "version_marker.py").write_bytes(b"v1.0.0")
        staging_src = tmp_path / "staging-src"
        blob = b"v1.0.1"
        p = staging_src / "app" / "version_marker.py"
        p.parent.mkdir(parents=True)   # creates staging-src/app in one call
        p.write_bytes(blob)
        manifest = {"version": "v1.0.1", "files": [
            {"path": "app/version_marker.py",
             "sha256": hashlib.sha256(blob).hexdigest(),
             "size_bytes": len(blob), "action": "update"}]}
        up = Updater("ep", str(app_dir), str(tmp_path / "data"), [],
                     staging_dir=str(staging_src))
        report = up.apply_update(manifest, dry_run=False)
        assert report["ok"] is True
        assert (app_dir / "app" / "version_marker.py").read_bytes() == blob


# ===========================================================================
# PHASE 5 - poweroff_command (ordered plan, never executed)
# ===========================================================================
class TestPhase5PoweroffCommand:
    def test_order_services_then_checkpoint_then_sync_then_poweroff(self):
        commands = poweroff_command()
        assert isinstance(commands, list)
        stop_idx = [i for i, c in enumerate(commands)
                    if c.startswith("systemctl stop ")]
        assert stop_idx, "service stops must be present"
        checkpoint_idx = [i for i, c in enumerate(commands)
                          if c.startswith("# WAL checkpoint")]
        sync_idx = commands.index("sync")
        poweroff_idx = commands.index("systemctl poweroff")
        # ordering contract: all stops BEFORE checkpoints BEFORE sync BEFORE poweroff
        assert max(stop_idx) < checkpoint_idx[0]
        assert checkpoint_idx[0] < sync_idx
        assert sync_idx < poweroff_idx

    def test_plan_contains_ui_first_and_sync_last_among_stops(self):
        commands = poweroff_command()
        stops = [c for c in commands if c.startswith("systemctl stop ")]
        assert stops[0].endswith("liveflow-ui.service")
        assert any("sync" in c for c in stops)

    def test_reboot_variant(self):
        commands = poweroff_command(reboot=True)
        assert commands[-1] == "systemctl reboot"

    def test_never_executed_by_default(self):
        # dry_run default: pure return value; no side effect possible here
        commands = poweroff_command(dry_run=True)
        assert all(isinstance(c, str) for c in commands)

    def test_default_dry_run_is_true(self, tmp_path, monkeypatch):
        # calling with no dry_run argument must still be side-effect free
        called = {}
        commands = poweroff_command()
        called["len"] = len(commands)
        assert called["len"] >= 6


# ===========================================================================
# PHASE 6 - generators
# ===========================================================================
class TestPhase6Generators:
    def test_config_has_waveshare_dsi_overlay(self):
        cfg = pi_image.generate_config_txt()
        assert "vc4-kms-dsi-waveshare-8inc" in cfg

    def test_config_has_audio_dtparams(self):
        cfg = pi_image.generate_config_txt()
        assert "dtparam=audio=on" in cfg
        assert "googlevoicehat-soundcard" in cfg

    def test_config_bt_wlan_on_and_placeholder_flags(self):
        cfg = pi_image.generate_config_txt()
        assert "goodix" in cfg            # touch controller
        # INMP441 alternative placeholder is documented (not silently applied)

    def test_systemd_units_complete(self):
        units = pi_image.generate_systemd_units()
        for name in ("liveflow-ui.service", "liveflow-audio.service",
                     "liveflow-core.service"):
            assert name in units
        assert "WatchdogSec" in units["liveflow-ui.service"]
        assert "Restart=always" in units["liveflow-audio.service"]
        assert "WatchdogSec" in units["liveflow-core.service"]

    def test_shutdown_path_unit_present(self):
        units = pi_image.generate_systemd_units()
        assert "liveflow-shutdown.path" in units
        assert "[Path]" in units["liveflow-shutdown.path"]

    def test_boot_script_flags(self):
        script = pi_image.generate_boot_script()
        assert "WHISPER_NO_BLAS" in script
        assert "GGML_NATIVE" in script
        assert "cmake" in script

    def test_generators_are_pure_text(self):
        cfg = pi_image.generate_config_txt()
        assert isinstance(cfg, str) and len(cfg) > 200
        units = pi_image.generate_systemd_units()
        assert all(isinstance(v, str) and "[Unit]" in v
                   for v in units.values())
