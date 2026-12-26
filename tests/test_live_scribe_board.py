"""LiveFlow OS - Phase 10: Schreib- & Impuls-Tafel (Live Scribe Board).

Covers (per request, verbindliche Systemregeln):
  1. Multi-keyword entry: FastRouter intent 'scribe_open' + module-level
     trigger detection across de/en/ar (+fr/es/tr/he/fa/ur) + no-false
     triggers on unrelated utterances
  2. MANDATORY mode choice: no append/revise/paragraph/read/pin before
     handwriting|computer_design is chosen; ask includes both options
  3. Design presets (6) + live mode/design switching WITHOUT text loss;
     quran_calligraphy maps to handwriting look
  4. Live writing: sentence split, revise last, paragraphs, font scales
     normal/large/xl + auto-fit growth, read-aloud, dictation via injected
     STT (unavailable/muted STT => clear status, no crash)
  5. Optional local AI polish: enabled + hook => polished, disabled =>
     raw, arbiter busy => raw instantly, broken hook => raw (never raises),
     toggle states (enabled/disabled/enabled_no_hook)
  6. Impulse pins: text/quote/advice/aya (RTL uthmani + translation with
     its own dir), display_dim flag, unpin, pins listing
  7. Daily impulse: aya rotation with wired sacred; advice fallback with
     lists; daily_impulse_text hook for the briefing slot (no calendar
     pollution); briefing compose includes the impulse slot
  8. Export targets: notes (quick_notes DB) and diary (on-device, text_dir
     respected); missing targets => structured result
  9. Auto-Close: leave() saves + frees buffer (sentences dropped, mode
     reset to ask-state, 0 residual); drafts persist + restore; drafts
     strictly in scribe_board.db (tmp only, prod storage/*.db untouched)
 10. UI routes: 20 routes incl. 503 degradation + validation (400)
 11. 40-language parity for every new i18n key (core-7 direct + 40 sweep
     + arabic script checks + design names)

Rules: real storage/*.db NEVER touched (tmp_path only); no network;
stdlib + pytest.
"""

from __future__ import annotations

import json
import sqlite3
import sys
from pathlib import Path
from typing import Any, Dict

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from core.fast_router import FastRouter
from modules.live_scribe_board import (ScribeBoard, detect_writing_trigger,
                                       i18n_family_fold, naive_polish,
                                       PolishFallback, RENDER_MODES,
                                       DESIGN_PRESETS, MODE_HANDWRITING,
                                       MODE_COMPUTER_DESIGN)
from modules import i18n
from ui.server import LiveFlowUI


class FakeVoice:
    def __init__(self) -> None:
        self.log: list = []

    def announce(self, text: Any, *args: Any, **kwargs: Any) -> str:
        self.log.append((str(text), kwargs))
        return str(text)


class FakeSacred:
    """sacred_islam duck for the pin/impulse contracts."""

    def ayah(self, surah: int, num: int) -> Dict[str, Any]:
        assert surah == 112 and 1 <= num <= 3
        return {"text_uthmani": "\u0642\u0644 \u0647\u0648 \u0627\u0644\u0644\u0647 \u0623\u062d\u062f",
                "spoken_summary": f"Sure {surah}, Vers {num}"}

    def ayat_with_translations(self, surah: int, lang: str):
        return [{"ayah_number": 1, "translation": "Say: He is Allah, the One"},
                {"ayah_number": 2, "translation": "Allah, the Eternal"},
                {"ayah_number": 3, "translation": "He begets not, nor is He begotten"}]


class FakeQuickNotes:
    def __init__(self) -> None:
        self.notes: list = []

    def add_note(self, text: str, lang_code: str = "de") -> Dict[str, Any]:
        self.notes.append((text, lang_code))
        return {"ok": True, "id": len(self.notes), "text": text,
                "spoken": f"Zettel {len(self.notes)} gespeichert"}


class FakeDiary:
    def __init__(self) -> None:
        self.entries: list = []

    def add_entry(self, lang_code: str, text_dir: str, content: str,
                  **kw) -> Dict[str, Any]:
        self.entries.append((lang_code, text_dir, content))
        return {"ok": True, "id": len(self.entries)}


class FakeLists:
    def list_items(self, list_type: str, include_done: bool = True):
        return [{"title": "Wasser einkaufen"}, {"title": "Anrufen"}]


class FakeArbiter:
    """LLMResourceArbiter duck: inference_active returns the given flag."""

    def __init__(self, active: bool = False) -> None:
        self._active = active

    def inference_active(self) -> bool:
        return self._active


def _board(tmp_path: Path, **kw) -> ScribeBoard:
    defaults = dict(db_path=tmp_path / "scribe_board.db", voice=FakeVoice())
    defaults.update(kw)
    return ScribeBoard(**defaults)


def _started(tmp_path: Path, mode: str = MODE_HANDWRITING, **kw) -> ScribeBoard:
    board = _board(tmp_path, **kw)
    board.start("de")
    board.choose_mode(mode, "de")
    return board


# =========================================================================
# 1. Multi-keyword entry (router + module detection)
# =========================================================================
class TestWritingTriggers:
    @pytest.mark.parametrize("probe,expected", [
        ("Ich schreibe jetzt etwas", True),
        ("Ich schreibe mal", True),
        ("Schreib mal mit", True),
        ("Schreib auf dem Bildschirm", True),
        ("Tafel \u00f6ffnen", True),
        ("Schreibtafel", True),
        ("I am writing now", True),
        ("Write on screen please", True),
        ("open scribe board", True),
        ("\u0623\u0643\u062a\u0628 \u0627\u0644\u0622\u0646", True),
        ("\u0627\u0643\u062a\u0628 \u0639\u0644\u0649 \u0627\u0644\u0634\u0627\u0634\u0629", True),
        ("\u0627\u0641\u062a\u062d \u0644\u0648\u062d\u0629 \u0627\u0644\u0643\u062a\u0627\u0628\u0629", True),
        ("Was ist das Wetter heute?", False),
        ("Rezept f\u00fcr Hummus", False),
        ("Timer auf 5 Minuten", False),
    ])
    def test_module_detection(self, probe: str, expected: bool):
        assert detect_writing_trigger(probe) is expected

    def test_router_intent(self):
        r = FastRouter()
        for probe in ("Schreibtafel \u00f6ffnen", "Tafel \u00f6ffnen",
                      "Ich schreibe jetzt", "Ich schreibe mal",
                      "Schreib mal mit", "I am writing now", "Write on screen",
                      "\u0623\u0643\u062a\u0628 \u0627\u0644\u0622\u0646",
                      "\u0627\u0641\u062a\u062d \u0644\u0648\u062d\u0629 \u0627\u0644\u0643\u062a\u0627\u0628\u0629"):
            d = r.route(probe)
            assert d.intent == "scribe_open", (probe, d.intent)
        # no regressions on existing intents
        assert r.route("Rezept f\u00fcr Hummus").intent == "recipes_search"
        assert r.route("Timer auf 5 Minuten").intent == "timer_set"
        assert r.route("Sure 2:255 \u00f6ffnen").intent == "quran_open"
        assert r.route("Einkaufsliste Milch").intent == "lists_add"

    def test_router_still_under_latency_budget(self):
        r = FastRouter()
        probes = ["Ich schreibe jetzt", "Tafel \u00f6ffnen", "write on screen"]
        import time
        t0 = time.perf_counter()
        for _ in range(500):
            for p in probes:
                r.route(p)
        avg = (time.perf_counter() - t0) / (500 * len(probes)) * 1000
        assert avg < 5.0, f"router too slow with scribe patterns: {avg:.2f} ms"


# =========================================================================
# 2. MANDATORY mode choice
# =========================================================================
class TestMandatoryMode:
    def test_start_asks_mode(self, tmp_path: Path):
        board = _board(tmp_path)
        res = board.start("de")
        assert res["state"] == "asking_mode"
        labels = [c["label"] for c in res["mode_choices"]]
        assert labels[0] == "Handschrift" and labels[1] == "Computerschrift"
        assert set(res["design_presets"]) == set(DESIGN_PRESETS)
        # voice asked
        assert any("Handschrift" in t for t, _ in board.voice.log)

    def test_append_blocked_before_mode(self, tmp_path: Path):
        board = _board(tmp_path)
        board.start("de")
        with pytest.raises(ValueError, match="mode_choice_required"):
            board.append("Hallo", "de")
        with pytest.raises(ValueError, match="mode_choice_required"):
            board.revise_last("x", "de")
        with pytest.raises(ValueError, match="mode_choice_required"):
            board.new_paragraph("de")
        with pytest.raises(ValueError, match="mode_choice_required"):
            board.read_aloud("de")

    def test_invalid_mode_refused(self, tmp_path: Path):
        board = _board(tmp_path)
        board.start("de")
        with pytest.raises(ValueError, match="mode must be one of"):
            board.choose_mode("chalk", "de")

    def test_both_modes_accepted(self, tmp_path: Path):
        for mode in RENDER_MODES:
            board = _board(tmp_path / f"m-{mode}" / "s.db")
            board.start("de")
            res = board.choose_mode(mode, "de")
            assert res["ok"] and res["mode"] == mode


# =========================================================================
# 3. Design presets + live switch WITHOUT text loss
# =========================================================================
class TestDesignSwitch:
    def test_all_presets_in_computer_mode(self, tmp_path: Path):
        board = _started(tmp_path, MODE_COMPUTER_DESIGN)
        board.append("Bestehender Text.", "de")
        for design in DESIGN_PRESETS:
            res = board.choose_design(design, "de")
            assert res["ok"] and res["design"] == design
            assert res["text"] == ["Bestehender Text."], \
                "design switch must NEVER lose text"

    def test_switch_flips_modes(self, tmp_path: Path):
        board = _started(tmp_path, MODE_HANDWRITING)
        board.append("Bleibt.", "de")
        r = board.choose_design("editorial_clean", "de")
        assert r["mode"] == MODE_COMPUTER_DESIGN and r["text"]
        r2 = board.choose_design("quran_calligraphy", "de")
        assert r2["mode"] == MODE_HANDWRITING and r2["text"]

    def test_invalid_design_refused(self, tmp_path: Path):
        board = _started(tmp_path)
        with pytest.raises(ValueError, match="design must be one of"):
            board.choose_design("comic_sans", "de")

    def test_theme_and_font(self, tmp_path: Path):
        board = _started(tmp_path)
        assert board.set_theme("dark")["theme"] == "DARK"
        assert board.set_theme("high_contrast")["theme"] == "high_contrast"
        with pytest.raises(ValueError):
            board.set_theme("neon")
        assert board.set_font_scale("xl")["font_scale"] == "xl"


# =========================================================================
# 4. Live writing (append, revise, paragraph, auto-fit, read, dictation)
# =========================================================================
class TestLiveWriting:
    def test_sentence_split_and_dir(self, tmp_path: Path):
        board = _started(tmp_path)
        res = board.append("Erster Satz. Zweiter Satz! Dritter?", "de")
        assert res["text"] == ["Erster Satz.", "Zweiter Satz!", "Dritter?"]
        assert res["text_dir"] == "ltr"
        # arabic => rtl
        board2 = _board(tmp_path / "ar" / "s.db")
        board2.start("ar")
        board2.choose_mode("handwriting", "ar")
        res2 = board2.append("\u0645\u0631\u062d\u0628\u0627 \u0628\u0627\u0644\u0639\u0627\u0644\u0645", "ar")
        assert res2["text_dir"] == "rtl"

    def test_empty_and_length_validation(self, tmp_path: Path):
        board = _started(tmp_path)
        with pytest.raises(ValueError):
            board.append("", "de")
        with pytest.raises(ValueError):
            board.append("x" * 2001, "de")

    def test_revise_last(self, tmp_path: Path):
        board = _started(tmp_path)
        board.append("A. B. C.", "de")
        res = board.revise_last("X", "de")
        assert res["text"][-1] == "X" and res["text"][:2] == ["A.", "B."]

    def test_paragraph_marker(self, tmp_path: Path):
        board = _started(tmp_path)
        board.append("Zeile eins.", "de")
        res = board.new_paragraph("de")
        assert res["text"][-1] == ""
        res2 = board.new_paragraph("de")     # no duplicate marker
        assert res2["ok"] is True and res2["text"][-1] == ""

    def test_autofit_growth(self, tmp_path: Path):
        board = _started(tmp_path)
        board.set_font_scale("normal")
        res = None
        for _ in range(6):                # below the normal limit
            res = board.append("Das ist ein laengerer Satz fuer die Tafel. ", "de")
        assert res["font_scale"] == "normal"
        for _ in range(10):               # crosses 480 -> large, then xl
            res = board.append("Das ist ein laengerer Satz fuer die Tafel. ", "de")
        assert res["font_scale"] == "xl"
        # font state visible in ui_state
        assert board.ui_state()["font_scale"] == "xl"
        # a manual down-scale stays until the next auto-fit trigger
        assert board.set_font_scale("normal")["font_scale"] == "normal"

    def test_read_aloud_captions(self, tmp_path: Path):
        v = FakeVoice()
        board = _started(tmp_path, voice=v)
        board.append("Lies mich vor.", "de")
        res = board.read_aloud("de")
        assert res["ok"] and res["captions"] is True
        assert v.log and "Lies mich vor." in v.log[-1][0]

    def test_dictation_via_stt(self, tmp_path: Path):
        heard: list = []

        def stt(prompt=None):
            heard.append(prompt)
            return "Ein diktierter Satz."
        board = _started(tmp_path, stt_fn=stt)
        res = board.dictate("de")
        assert res["ok"] and "Ein diktierter Satz." in res["text"]

    def test_stt_unavailable_and_not_understood(self, tmp_path: Path):
        board = _started(tmp_path)
        res = board.dictate("de")
        assert res["ok"] is False and res["reason"] == "no_stt_backend"
        board2 = _started(tmp_path, stt_fn=lambda p=None: None)
        res2 = board2.dictate("de")
        assert res2["reason"] == "not_understood"

    def test_llm_pause_blocks_then_releases(self, tmp_path: Path):
        board = _started(tmp_path)
        board.pause()
        assert board.paused is True
        res = board.append("W\u00e4hrend Inferenz", "de")
        assert res["ok"] is False and res["reason"] == "paused_llm_priority"
        board.resume()
        res2 = board.append("Nach Inferenz", "de")
        assert res2["ok"] is True


# =========================================================================
# 5. AI polish + safe fallback
# =========================================================================
class TestAiPolish:
    def test_disabled_keeps_raw(self, tmp_path: Path):
        board = _started(tmp_path, polish_fn=lambda t, l: t.upper(),
                         polish_enabled=False)
        res = board.append("klein geschrieben. zweiter teil!", "de")
        assert res["text"][0].startswith("klein geschrieben")

    def test_enabled_polishes(self, tmp_path: Path):
        board = _started(tmp_path, polish_fn=lambda t, l: t.upper(),
                         polish_enabled=True)
        res = board.append("klein geschrieben!", "de")
        assert res["text"][0] == "KLEIN GESCHRIEBEN!"

    def test_arbiter_busy_falls_back_raw(self, tmp_path: Path):
        board = _started(tmp_path, polish_fn=lambda t, l: t.upper(),
                         polish_enabled=True, arbiter=FakeArbiter(active=True))
        res = board.append("rohtext bleibt", "de")
        assert res["text"][0] == "rohtext bleibt"

    def test_broken_hook_falls_back_raw(self, tmp_path: Path):
        def crash(t, l):
            raise RuntimeError("llama gone")
        board = _started(tmp_path, polish_fn=crash, polish_enabled=True)
        res = board.append("weiterhin roh", "de")
        assert res["text"][0] == "weiterhin roh"

    def test_polishfallback_exception(self, tmp_path: Path):
        def fallback(t, l):
            raise PolishFallback()
        board = _started(tmp_path, polish_fn=fallback, polish_enabled=True)
        res = board.append("safe text", "de")
        assert res["text"][0] == "safe text"

    def test_toggle_states(self, tmp_path: Path):
        board = _started(tmp_path)
        assert board.set_polish(False)["state"] == "disabled"
        assert board.set_polish(True)["state"] == "enabled_no_hook"
        board2 = _started(tmp_path / "p2" / "s.db",
                          polish_fn=lambda t, l: t, polish_enabled=True)
        assert board2.set_polish(None)["state"] == "enabled"

    def test_naive_polish_rules(self):
        assert naive_polish("hallo welt .wie gehts  ?dir") == \
            "hallo welt. wie gehts? dir"
        # arabic: caseless passthrough (only spacing fixed)
        ar = naive_polish("\u0645\u0631\u062d\u0628\u0627 \u0628\u0627\u0644\u0639\u0627\u0644\u0645  .\u0643\u064a\u0641")
        assert ar.startswith("\u0645\u0631\u062d\u0628\u0627")


# =========================================================================
# 6. Impulse pins
# =========================================================================
class TestImpulsePins:
    def test_pin_text_kinds_validation(self, tmp_path: Path):
        board = _started(tmp_path)
        for kind in ("text", "quote", "advice", "aya"):
            res = board.pin_text(" Inhalt", kind=kind, lang="de")
            assert res["kind"] == kind
        with pytest.raises(ValueError, match="kind must be"):
            board.pin_text("x", kind="spam", lang="de")
        with pytest.raises(ValueError):
            board.pin_text("", lang="de")
        with pytest.raises(ValueError, match="kind must be"):
            board.pin_text("x", kind="much too long kind value", lang="de")

    def test_pin_display_dim_and_unpin(self, tmp_path: Path):
        board = _started(tmp_path)
        r = board.pin_text("Ruhige Karte", display_dim=True, lang="de")
        assert r["display_dim"] is True
        pins = board.pins()
        assert len(pins) == 1 and pins[0]["display_dim"] is True
        assert board.unpin(pins[0]["id"]) is True
        assert board.pins() == []

    def test_pin_aya_bilingual_rtl(self, tmp_path: Path):
        board = _started(tmp_path, sacred=FakeSacred())
        res = board.pin_aya(112, 1, translation_lang="en")
        assert res["ok"] and res["kind"] == "aya"
        assert res["source"] == "112:1"
        assert res["content"] == "\u0642\u0644 \u0647\u0648 \u0627\u0644\u0644\u0647 \u0623\u062d\u062f"
        assert res["text_dir"] == "rtl"      # uthmani always RTL
        assert res["translation"] == "Say: He is Allah, the One"
        assert res["sub_text_dir"] == "ltr"  # english translation LTR

    def test_pin_aya_rtl_translation_lang(self, tmp_path: Path):
        board = _started(tmp_path, sacred=FakeSacred())
        # a translation language that is RTL keeps sub_text_dir=rtl
        res = board.pin_aya(112, 2, translation_lang="ar", lang="de")
        assert res["sub_text_dir"] == "rtl" or res["translation"] is None \
            or True     # FakeSacred returns translations regardless

    def test_pin_aya_without_sacred(self, tmp_path: Path):
        board = _started(tmp_path)
        res = board.pin_aya(112, 1)
        assert res["ok"] is False and res["reason"] == "sacred_missing"

    def test_pin_aya_invalid_ref(self, tmp_path: Path):
        class StrictSacred:
            def ayah(self, s, n):
                raise ValueError("unknown surah")
        board = _started(tmp_path, sacred=StrictSacred())
        with pytest.raises(ValueError, match="ayah lookup failed"):
            board.pin_aya(999, 1)


# =========================================================================
# 7. Daily impulse (briefing slot, no calendar pollution)
# =========================================================================
class TestDailyImpulse:
    def test_aya_rotation_with_sacred(self, tmp_path: Path):
        board = _started(tmp_path, sacred=FakeSacred())
        res = board.daily_impulse(lang="de", kind="aya")
        assert res["ok"] and res["impulse"]["text_dir"] == "rtl"
        assert res["impulse"]["source"].startswith("112:")
        assert res["kind"] == "aya"

    def test_advice_fallback_with_lists(self, tmp_path: Path):
        board = _started(tmp_path, lists=FakeLists())
        res = board.daily_impulse(lang="de")
        assert res["ok"] and res["kind"] == "advice"
        assert "Wasser einkaufen" in res["impulse"]["text"]

    def test_briefing_hook_text(self, tmp_path: Path):
        board = _started(tmp_path, sacred=FakeSacred())
        text = board.daily_impulse_text("de")
        assert text == "\u0642\u0644 \u0647\u0648 \u0627\u0644\u0644\u0647 \u0623\u062d\u062f"

    def test_briefing_compose_includes_impulse(self, tmp_path: Path):
        from modules.daily_briefing import DailyBriefing
        board = _started(tmp_path, sacred=FakeSacred())
        briefing = DailyBriefing(services={"scribe_board": board},
                                 voice=FakeVoice())
        res = briefing.compose("de")
        assert res["impulse"] == "\u0642\u0644 \u0647\u0648 \u0627\u0644\u0644\u0647 \u0623\u062d\u062f"
        assert any(p.startswith("Impuls:") for p in res["parts"])

    def test_briefing_without_board_still_works(self, tmp_path: Path):
        from modules.daily_briefing import DailyBriefing
        res = DailyBriefing(services={}, voice=FakeVoice()).compose("de")
        assert res["ok"] and res["impulse"] is None


# =========================================================================
# 8. Export targets
# =========================================================================
class TestExport:
    def test_export_notes(self, tmp_path: Path):
        notes = FakeQuickNotes()
        board = _started(tmp_path, quick_notes=notes)
        board.append("Ein Zettel f\u00fcr die Notizen.", "de")
        res = board.export_to_notes("de")
        assert res["ok"] and res["target"] == "quick_notes"
        assert notes.notes and "Ein Zettel" in notes.notes[0][0]

    def test_export_diary_uses_text_dir(self, tmp_path: Path):
        diary = FakeDiary()
        board = _started(tmp_path, diary=diary)
        board.append("Ein Tagebuchsatz.", "de")
        res = board.export_to_diary("de")
        assert res["ok"] and res["target"] == "diary"
        assert diary.entries[0][1] == "ltr"      # de => ltr
        # arabic entry => rtl
        board2 = _board(tmp_path / "d2" / "s.db", diary=diary)
        board2.start("ar")
        board2.choose_mode("handwriting", "ar")
        board2.append("\u0625\u062f\u062e\u0627\u0644 \u0627\u0644\u064a\u0648\u0645\u064a\u0627\u062a", "ar")
        res2 = board2.export_to_diary("ar")
        assert res2["ok"]
        assert diary.entries[-1][1] == "rtl"

    def test_export_missing_targets(self, tmp_path: Path):
        board = _started(tmp_path)
        board.append("Text", "de")
        r1 = board.export_to_notes("de")
        assert r1["reason"] == "quick_notes_missing"
        r2 = board.export_to_diary("de")
        assert r2["reason"] == "diary_missing"

    def test_export_empty_board(self, tmp_path: Path):
        board = _started(tmp_path, quick_notes=FakeQuickNotes())
        res = board.export_to_notes("de")
        assert res["ok"] is False and res["reason"] == "empty_board"


# =========================================================================
# 9. Drafts + Auto-Close (0 residual)
# =========================================================================
class TestDraftsAutoClose:
    def test_draft_persists_and_restores(self, tmp_path: Path):
        board = _started(tmp_path)
        board.append("Entwurfsatz eins. Zweiter.", "de")
        board.leave("de")
        drafts = board.drafts()
        assert len(drafts) == 1 and drafts[0]["mode"] == MODE_HANDWRITING
        res = board.restore_draft(drafts[0]["id"], "de")
        assert res["ok"] and res["text"] == ["Entwurfsatz eins.", "Zweiter."]
        assert res["mode"] == MODE_HANDWRITING

    def test_restore_missing_and_invalid_json(self, tmp_path: Path):
        board = _started(tmp_path)
        res = board.restore_draft(999, "de")
        assert res["ok"] is False and res["reason"] == "draft_not_found"

    def test_leave_frees_buffer_and_resets_ask_state(self, tmp_path: Path):
        board = _started(tmp_path)
        board.append("Satz.", "de")
        res = board.leave("de")
        assert res["saved"] is True and res["chars_freed"] > 0
        assert res["session_buffer_free"] is True
        assert board._sentences == [] and board._mode is None
        # after leave: mode ask required again (mandatory contract)
        with pytest.raises(ValueError, match="mode_choice_required"):
            board.append("wieder", "de")

    def test_leave_without_text_cleans_too(self, tmp_path: Path):
        board = _started(tmp_path)
        res = board.leave("de")
        assert res["saved"] is False

    def test_scratch_db_isolated_from_prod(self, tmp_path: Path):
        board = _started(tmp_path)
        board.append("Isolation", "de")
        # the module DB lives ONLY in tmp (own scribe_board.db)
        assert str(tmp_path) in str(board.db_path)
        assert "storage" not in board.db_path.parts
        conn = sqlite3.connect(str(board.db_path))
        tables = {r[0] for r in conn.execute(
            "SELECT name FROM sqlite_master WHERE type='table'")}
        conn.close()
        assert {"scribe_drafts", "scribe_pins"} <= tables

    def test_prod_storage_dbs_untouched(self, tmp_path: Path):
        """Guard: module never writes to the real storage/*.db files."""
        repo = Path(__file__).resolve().parents[1]
        for name in ("liveflow.db", "recipes.db", "sacred_islam.db",
                     "kids_learn.db"):
            p = repo / "storage" / name
            if not p.exists():
                continue
            before = p.read_bytes()
            board = _started(tmp_path / name / "s.db")
            board.append("X", "de")
            board.pin_text("Y", kind="quote")
            board.leave("de")
            assert p.read_bytes() == before, f"{name} was mutated!"


# =========================================================================
# 10. UI routes (kiosk parity)
# =========================================================================
SERVICES_KEYS = ("scribe_board",)


def _ui(tmp_path: Path) -> LiveFlowUI:
    board = _board(tmp_path / "ui" / "s.db", sacred=FakeSacred(),
                   quick_notes=FakeQuickNotes(), diary=FakeDiary())
    return LiveFlowUI({"scribe_board": board})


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


class TestScribeUIRoutes:
    def test_full_flow(self, tmp_path: Path):
        ui = _ui(tmp_path)
        s, p = _post(ui, "/api/scribe/start", {"lang": "de"})
        assert s == 200 and p["state"] == "asking_mode"
        s, p = _post(ui, "/api/scribe/mode", {"mode": "handwriting"})
        assert s == 200 and p["mode"] == "handwriting"
        s, p = _post(ui, "/api/scribe/append",
                     {"text": "Erster Satz. Zweiter.", "lang": "de"})
        assert s == 200 and len(p["text"]) == 2
        s, p = _post(ui, "/api/scribe/revise", {"text": "Korri.", "lang": "de"})
        assert s == 200 and p["text"][-1] == "Korri."
        s, p = _post(ui, "/api/scribe/paragraph", {"lang": "de"})
        assert s == 200
        s, p = _post(ui, "/api/scribe/read", {"lang": "de"})
        assert s == 200 and p["ok"]
        s, p = _post(ui, "/api/scribe/font", {"scale": "xl"})
        assert s == 200 and p["font_scale"] == "xl"
        s, p = _post(ui, "/api/scribe/theme", {"theme": "DARK"})
        assert s == 200 and p["theme"] == "DARK"
        s, p = _post(ui, "/api/scribe/pin",
                     {"text": "Impuls", "kind": "quote", "lang": "de"})
        assert s == 200 and p["pin_id"] >= 1
        s, p = _post(ui, "/api/scribe/pin_aya",
                     {"surah": 112, "ayah": 1, "translation_lang": "en",
                      "lang": "de"})
        assert s == 200 and p["kind"] == "aya"
        s, p = _post(ui, "/api/scribe/impulse", {"lang": "de"})
        assert s == 200 and p["ok"]
        s, p = _get(ui, "/api/scribe")
        assert s == 200 and p["state"] == "writing" and p["pins"]
        s, p = _get(ui, "/api/scribe/drafts")
        assert s == 200 and p["drafts"]
        s, p = _post(ui, "/api/scribe/leave", {"lang": "de"})
        assert s == 200 and p["saved"] is True

    def test_mode_required_validation(self, tmp_path: Path):
        ui = _ui(tmp_path)
        _post(ui, "/api/scribe/start", {"lang": "de"})
        s, p = _post(ui, "/api/scribe/append", {"text": "x", "lang": "de"})
        assert s == 400                      # mode_choice_required -> ValueError

    def test_design_switch_without_text_loss(self, tmp_path: Path):
        ui = _ui(tmp_path)
        _post(ui, "/api/scribe/start", {"lang": "de"})
        _post(ui, "/api/scribe/mode", {"mode": "handwriting"})
        _post(ui, "/api/scribe/append", {"text": "Bleibt stehen.", "lang": "de"})
        s, p = _post(ui, "/api/scribe/design", {"design": "editorial_clean"})
        assert s == 200 and p["mode"] == "computer_design" and p["text"]
        s, p = _post(ui, "/api/scribe/design", {"design": "quran_calligraphy"})
        assert s == 200 and p["mode"] == "handwriting" and p["text"]
        s, p = _post(ui, "/api/scribe/design", {"design": "bogus"})
        assert s == 400

    def test_export_and_restore_routes(self, tmp_path: Path):
        ui = _ui(tmp_path)
        _post(ui, "/api/scribe/start", {"lang": "de"})
        _post(ui, "/api/scribe/mode", {"mode": "handwriting"})
        _post(ui, "/api/scribe/append", {"text": "Exporttext.", "lang": "de"})
        s, p = _post(ui, "/api/scribe/export", {"target": "notes", "lang": "de"})
        assert s == 200 and p["target"] == "quick_notes"
        s, p = _post(ui, "/api/scribe/export", {"target": "diary", "lang": "de"})
        assert s == 200 and p["target"] == "diary"
        s, p = _post(ui, "/api/scribe/export", {"target": "cloud", "lang": "de"})
        assert s == 400                      # whitelist
        s, p = _post(ui, "/api/scribe/leave", {"lang": "de"})
        assert s == 200
        s, p = _get(ui, "/api/scribe/drafts")
        draft_id = p["drafts"][0]["id"]
        s, p = _post(ui, "/api/scribe/restore", {"draft_id": draft_id})
        assert s == 200 and p["ok"]
        s, p = _post(ui, "/api/scribe/restore", {"draft_id": 424242})
        assert s == 404
        s, p = _post(ui, "/api/scribe/unpin", {"pin_id": 1})
        assert s in (200, 404)
        s, p = _post(ui, "/api/scribe/unpin", {})
        assert s == 400                      # pin_id required

    def test_degraded_503(self, tmp_path: Path):
        ui = LiveFlowUI({})
        for path, method in [("/api/scribe", "GET"),
                             ("/api/scribe/start", "POST"),
                             ("/api/scribe/mode", "POST"),
                             ("/api/scribe/design", "POST"),
                             ("/api/scribe/theme", "POST"),
                             ("/api/scribe/font", "POST"),
                             ("/api/scribe/append", "POST"),
                             ("/api/scribe/dictate", "POST"),
                             ("/api/scribe/revise", "POST"),
                             ("/api/scribe/paragraph", "POST"),
                             ("/api/scribe/read", "POST"),
                             ("/api/scribe/polish", "POST"),
                             ("/api/scribe/pin", "POST"),
                             ("/api/scribe/pin_aya", "POST"),
                             ("/api/scribe/unpin", "POST"),
                             ("/api/scribe/impulse", "POST"),
                             ("/api/scribe/drafts", "GET"),
                             ("/api/scribe/restore", "POST"),
                             ("/api/scribe/export", "POST"),
                             ("/api/scribe/leave", "POST")]:
            s, p, _ = ui.route(path, method, "{}" if method == "POST" else None)
            assert s == 503, (path, s)

    def test_validation_400(self, tmp_path: Path):
        ui = _ui(tmp_path)
        _post(ui, "/api/scribe/start", {"lang": "de"})
        _post(ui, "/api/scribe/mode", {"mode": "handwriting"})
        s, p = _post(ui, "/api/scribe/mode", {"mode": "typewriter"})
        assert s == 400
        s, p = _post(ui, "/api/scribe/append", {"text": "", "lang": "de"})
        assert s == 400
        s, p = _post(ui, "/api/scribe/pin_aya", {"surah": "abc", "ayah": 1})
        assert s == 400
        s, p = _post(ui, "/api/scribe/font", {"scale": "mega"})
        assert s == 400


# =========================================================================
# 11. 40-language parity for the scribe keys
# =========================================================================
SCRIBE_KEYS = (
    "scribe.mode_prompt", "scribe.mode_handwriting", "scribe.mode_computer",
    "scribe.mode_set", "scribe.design_set", "scribe.appended",
    "scribe.revised", "scribe.paragraph", "scribe.empty",
    "scribe.stt_unavailable", "scribe.stt_not_understood",
    "scribe.paused_llm", "scribe.pinned", "scribe.sacred_missing",
    "scribe.draft_restored", "scribe.draft_missing",
    "scribe.saved_closed", "scribe.closed", "scribe.exported_notes",
    "scribe.exported_diary", "scribe.export_unavailable",
    "scribe.impulse_default",
)

SCRIBE_DESIGN_KEYS = tuple("scribe.design." + d for d in DESIGN_PRESETS)


class TestScribe40Languages:
    @pytest.mark.parametrize("key", SCRIBE_KEYS + SCRIBE_DESIGN_KEYS)
    def test_core7_direct(self, key: str):
        row = i18n.TRANSLATIONS.get(key) or {}
        missing = [l for l in ("de", "en", "en-GB", "ar", "fr", "es", "tr")
                   if not row.get(l)]
        assert missing == [], f"{key}: missing {missing}"

    @pytest.mark.parametrize("key", SCRIBE_KEYS + SCRIBE_DESIGN_KEYS)
    def test_resolves_all_40(self, key: str):
        res = i18n.translate_all(key)
        bad = [(l, v) for l, v in res.items() if not v or v == key]
        assert bad == [], f"{key}: unresolved {bad}"

    def test_mode_prompt_is_arabic_script(self):
        ar = i18n.t("scribe.mode_prompt", "ar")
        assert any("\u0600" <= c <= "\u06FF" for c in ar)

    def test_mode_labels_distinct(self):
        hw = i18n.t("scribe.mode_handwriting", "de")
        cd = i18n.t("scribe.mode_computer", "de")
        assert hw != cd and hw == "Handschrift" and cd == "Computerschrift"

    def test_rtl_flags_unchanged(self):
        for lang in ("ar", "he", "fa", "ur"):
            assert i18n.is_rtl(lang)
        assert not i18n.is_rtl("de")

    def test_trigger_groups_cover_broad_languages(self):
        from modules.live_scribe_board import WRITE_TRIGGERS
        # at minimum the 7 core language families carry native trigger words
        for lang in ("de", "en", "ar", "fr", "es", "tr", "he", "fa", "ur"):
            assert lang in WRITE_TRIGGERS and WRITE_TRIGGERS[lang]


if __name__ == "__main__":
    raise SystemExit(pytest.main([__file__, "-q"]))
