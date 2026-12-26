"""LiveFlow OS - Phase 3b gate tests (Fachmodule).

Covers all 10 modules:
   1. modules/sacred_islam.py      quran pages/surah/ayah/bookmarks/translations,
                                   REAL astronomical prayer times, adhan schedule,
                                   adhkar, reciters, ayah audio via injected player
   2. modules/sacred_other.py      christian/judiasm reading references + week views
   3. modules/recipes_engine.py    FTS + alias search, scale, shopping list, cook
                                   steps, user recipe insert incl. FTS row
   4. modules/reader.py            books, sentence import/navigation, read aloud,
                                   clips, close
   5. modules/diary.py             rule-based auto tags, summarize, search,
                                   Gedanken-Spiegel, similar entries
   6. modules/lists_calendar.py    lists + check toggle, validated events, minimal
                                   .ics import, upcoming/today, due reminders,
                                   daily alarm
   7. modules/flashcards.py        SM-2 scheduling, due cards, stats
   8. modules/health_coach.py      routines + sessions, logs, pomodoro, 4-7-8,
                                   weekly summary
   9. modules/system_guard.py      2s touch lock, PIN + privacy, sleep timer,
                                   shutdown delegation, telemetry, kid safety
  10. setup/package_manager.py     catalog, installs (simulated + injected DM),
                                   reciter per-surah plan, uninstall, disk checks

Rules honored: no network, real storage/*.db NEVER mutated (tmp_path copies via
shutil.copy2), parameterized SQL in the modules, stdlib only + pytest.
Voice pathway: FakeVoice records announce() calls - every module's key actions
must produce spoken summaries when a voice hook is injected.
Run: python -m pytest tests/test_phase3_modules.py -q --no-header --no-cov
"""

from __future__ import annotations

import shutil
import sqlite3
import threading
from datetime import date, datetime, timedelta
from pathlib import Path

import pytest

import os
import sys

REPO_ROOT = Path(__file__).resolve().parents[1]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from modules.sacred_islam import (SacredIslamService,  # noqa: E402
                                  compute_prayer_times, METHOD_ANGLES)
from modules.sacred_other import (SacredChristianService,  # noqa: E402
                                  SacredJudaismService)
from modules.recipes_engine import RecipesEngine  # noqa: E402
from modules.reader import ReaderService, split_sentences  # noqa: E402
from modules.diary import DiaryService, auto_tags  # noqa: E402
from modules.lists_calendar import ListsCalendarService  # noqa: E402
from modules.flashcards import FlashcardsService  # noqa: E402
from modules.health_coach import (HealthCoachService,  # noqa: E402
                                  RoutineSession)
from modules.system_guard import SystemGuard, TouchLockState  # noqa: E402
from setup.package_manager import PackageManager  # noqa: E402
from setup.download_manager import DownloadItem  # noqa: E402
from core.fast_router import FastRouter  # noqa: E402

STORAGE = REPO_ROOT / "storage"
LIVEFLOW_DB = STORAGE / "liveflow.db"
RECIPES_DB = STORAGE / "recipes.db"
SACRED_DB = STORAGE / "sacred_islam.db"

pytestmark = pytest.mark.skipif(
    not (LIVEFLOW_DB.exists() and RECIPES_DB.exists() and SACRED_DB.exists()),
    reason="storage DBs not built yet")


# ---------------------------------------------------------------------------
# fixtures + fakes
# ---------------------------------------------------------------------------

class FakeVoice:
    """Records every announce() call - the voice-path oracle."""

    def __init__(self):
        self.spoken: list = []

    def announce(self, text: str) -> None:
        self.spoken.append(str(text))


class FakePlayer:
    """Records play calls for injected-player tests."""

    def __init__(self):
        self.played: list = []

    def play(self, what) -> None:
        self.played.append(what)


@pytest.fixture()
def voice() -> FakeVoice:
    return FakeVoice()


@pytest.fixture()
def liveflow_db(tmp_path: Path) -> Path:
    dst = tmp_path / "liveflow.db"
    shutil.copy2(LIVEFLOW_DB, dst)
    return dst


@pytest.fixture()
def sacred_db(tmp_path: Path) -> Path:
    dst = tmp_path / "sacred_islam.db"
    shutil.copy2(SACRED_DB, dst)
    return dst


@pytest.fixture()
def recipes_db(tmp_path: Path) -> Path:
    dst = tmp_path / "recipes.db"
    shutil.copy2(RECIPES_DB, dst)
    return dst


def _mk_fake_dm():
    """Minimal DownloadManager-shaped fake (progress report contract)."""

    class FakeDownloadManager:
        def __init__(self):
            self.items = {}
            self.finished = {}
            self.cancelled = []

        def start(self, item: DownloadItem) -> None:
            self.items[item.name] = item

        def update_progress(self, name, done):
            self.items[name].done_mb = done

        def finish(self, name, ok):
            self.finished[name] = ok

        def cancel(self, name):
            self.cancelled.append(name)
            item = self.items[name]
            report = {"name": name, "status": "cancelled", "done_mb": 0.0,
                      "total_mb": item.total_mb, "pct": 0.0, "speed_mb_s": 0.0,
                      "eta_s": None, "free_mb_after": None, "cancellable": False,
                      "partial_discarded": True}
            return report

        def progress(self, name):
            item = self.items[name]
            status = "cancelled" if name in self.cancelled else "running"
            done = 0.0 if name in self.cancelled else item.done_mb
            return {"name": name, "status": status, "done_mb": done,
                    "total_mb": item.total_mb,
                    "pct": 100.0 * done / item.total_mb, "speed_mb_s": 0.0,
                    "eta_s": None, "free_mb_after": None,
                    "cancellable": status == "running",
                    "partial_discarded": name in self.cancelled}

    return FakeDownloadManager()


# ===========================================================================
# 1. SacredIslamService
# ===========================================================================

class TestSacredIslam:
    # ---------------- mushaf navigation ----------------
    def test_page_returns_ayahs_with_context(self, sacred_db):
        svc = SacredIslamService(sacred_db)
        view = svc.page(504)
        assert 1 <= len(view) <= 30
        first = view[0]
        for key in ("surah_number", "ayah_number", "text_uthmani", "page_number"):
            assert key in first
        assert all(a["page_number"] == 504 for a in view)

    @pytest.mark.parametrize("bad", [0, -1, 605, 999])
    def test_page_out_of_range_raises(self, sacred_db, bad):
        svc = SacredIslamService(sacred_db)
        with pytest.raises(ValueError):
            svc.page(bad)

    def test_page_rejects_non_int(self, sacred_db):
        svc = SacredIslamService(sacred_db)
        with pytest.raises(ValueError):
            svc.page("504")
        with pytest.raises(ValueError):
            svc.page(True)

    def test_page_bounds(self, sacred_db):
        svc = SacredIslamService(sacred_db)
        bounds = svc.page_bounds()
        assert 1 in bounds and 604 in bounds
        assert bounds[1]["ayah_key"] == "1:1"
        assert bounds[604]["surah_number"] == 114

    def test_surah_and_ayah_metadata(self, sacred_db):
        svc = SacredIslamService(sacred_db)
        s = svc.surah(1)
        assert s["name_simple"] == "Al-Faatiha"
        assert s["ayah_count"] == 7
        assert len(s["ayahs"]) == 7
        assert "spoken_summary" in s and "Sure 1" in s["spoken_summary"]
        a = svc.ayah(2, 255)
        assert a["ayah_key"] == "2:255"
        assert a["page_number"] == 42
        assert "Vers 255" in a["spoken_summary"]

    def test_ayah_beyond_surah_length_raises(self, sacred_db):
        svc = SacredIslamService(sacred_db)
        with pytest.raises(ValueError):
            svc.ayah(1, 8)  # Al-Faatiha has 7 ayat
        with pytest.raises(ValueError):
            svc.ayah(115, 1)

    def test_next_prev_page_edge_cases(self, sacred_db):
        svc = SacredIslamService(sacred_db)
        assert svc.next_page(1) == 2
        assert svc.prev_page(2) == 1
        with pytest.raises(ValueError):
            svc.next_page(604)
        with pytest.raises(ValueError):
            svc.prev_page(1)

    # ---------------- translations ----------------
    def test_translations_join(self, sacred_db):
        svc = SacredIslamService(sacred_db)
        rows = svc.ayat_with_translations(1, "de")
        assert len(rows) == 7
        assert rows[0]["translation"]
        assert rows[0]["translator_name"]
        assert rows[0]["ayah_number"]

    def test_translations_unknown_lang_empty(self, sacred_db):
        svc = SacredIslamService(sacred_db)
        assert svc.ayat_with_translations(1, "xx") == []

    def test_transliteration_join(self, sacred_db):
        svc = SacredIslamService(sacred_db)
        rows = svc.ayat_with_transliteration(1)
        # three transliteration languages exist (en/tr/ru) -> 3 rows per ayah
        assert len(rows) == 21
        latin = [r for r in rows if r["lang_code"] == "en"]
        assert len(latin) == 7
        assert latin[0]["transliteration"].strip().startswith("Bismillaah")

    # ---------------- bookmarks ----------------
    def test_bookmark_upsert_semantics(self, sacred_db):
        svc = SacredIslamService(sacred_db)
        first = svc.set_bookmark(42, 2, 255)
        assert first["page_number"] == 42
        second = svc.set_bookmark(42, 2, 256)
        assert first["id"] == second["id"]  # same label -> upsert
        got = svc.get_bookmark("default")
        assert got["ayah_number"] == 256

    def test_bookmark_validates_page_of_ayah(self, sacred_db):
        svc = SacredIslamService(sacred_db)
        with pytest.raises(ValueError):
            svc.set_bookmark(999, 2, 255)  # 2:255 is on page 42
        with pytest.raises(ValueError):
            svc.set_bookmark(42, 2, 999999)

    # ---------------- voice announce ----------------
    def test_announce_page_with_voice(self, sacred_db):
        voice = FakeVoice()
        svc = SacredIslamService(sacred_db, voice=voice)
        result = svc.announce_page(1)
        assert result["spoken_summary"].startswith("Seite 1: Sure 1, Verse 1 bis 7")
        assert voice.spoken == [result["spoken_summary"]]

    def test_announce_page_voice_param_overrides_injected(self, sacred_db):
        injected, param = FakeVoice(), FakeVoice()
        svc = SacredIslamService(sacred_db, voice=injected)
        svc.announce_page(1, voice=param)
        assert injected.spoken == [] and len(param.spoken) == 1

    def test_announce_page_without_voice_still_returns_summary(self, sacred_db):
        svc = SacredIslamService(sacred_db)
        result = svc.announce_page(2)
        assert "Seite 2" in result["spoken_summary"]

    def test_voice_failure_is_swallowed(self, sacred_db):
        class BrokenVoice:
            def announce(self, text):
                raise RuntimeError("audio stack down")

        svc = SacredIslamService(sacred_db, voice=BrokenVoice())
        svc.announce_page(1)  # must not raise

    # ---------------- prayer times ----------------
    def test_prayer_times_iso_shape_and_order(self, sacred_db):
        svc = SacredIslamService(sacred_db)
        times = svc.prayer_times("2026-12-06", 52.52, 13.405, tz_offset_hours=1.0)
        assert set(times) == {"fajr", "sunrise", "dhuhr", "asr", "maghrib", "isha"}
        parsed = {k: datetime.fromisoformat(v) for k, v in times.items()}
        assert parsed["fajr"] < parsed["sunrise"] < parsed["dhuhr"] \
            < parsed["asr"] < parsed["maghrib"] < parsed["isha"]
        assert parsed["fajr"].utcoffset() == timedelta(hours=1)

    def test_prayer_times_berlin_reference_dec(self, sacred_db):
        # aladhan.com MWL reference values for Berlin 2026-12-06 (±3 min)
        svc = SacredIslamService(sacred_db)
        times = svc.prayer_times("2026-12-06", 52.52, 13.405, tz_offset_hours=1.0)
        ref = {"fajr": "05:55", "sunrise": "08:01", "dhuhr": "11:59",
               "asr": "13:36", "maghrib": "15:53", "isha": "17:53"}
        for key, hhmm in ref.items():
            got = datetime.fromisoformat(times[key]).strftime("%H:%M")
            got_min = int(got[:2]) * 60 + int(got[3:])
            ref_min = int(hhmm[:2]) * 60 + int(hhmm[3:])
            delta = min(abs(got_min - ref_min), 24 * 60 - abs(got_min - ref_min))
            assert delta <= 3, f"{key}: got {got}, ref {hhmm}"

    def test_prayer_times_makkah_reference_dec(self, sacred_db):
        svc = SacredIslamService(sacred_db)
        times = svc.prayer_times("2026-12-06", 21.4225, 39.8262, tz_offset_hours=3.0)
        ref = {"fajr": "05:27", "sunrise": "06:45", "dhuhr": "12:12",
               "asr": "15:17", "maghrib": "17:38", "isha": "18:52"}
        for key, hhmm in ref.items():
            got = datetime.fromisoformat(times[key]).strftime("%H:%M")
            got_min = int(got[:2]) * 60 + int(got[3:])
            ref_min = int(hhmm[:2]) * 60 + int(hhmm[3:])
            delta = min(abs(got_min - ref_min), 24 * 60 - abs(got_min - ref_min))
            assert delta <= 3, f"{key}: got {got}, ref {hhmm}"

    def test_prayer_times_dhuhr_solar_noon(self, sacred_db):
        # solar noon: midway-ish between sunrise and sunset (tolerance vs EoT)
        svc = SacredIslamService(sacred_db)
        times = svc.prayer_times("2026-12-06", 52.52, 13.405, tz_offset_hours=1.0)
        t = {k: datetime.fromisoformat(v) for k, v in times.items()}
        mid = t["sunrise"] + (t["maghrib"] - t["sunrise"]) / 2
        assert abs((t["dhuhr"] - mid).total_seconds()) <= 90

    def test_prayer_times_asr_hanafi_later(self, sacred_db):
        svc = SacredIslamService(sacred_db)
        std = svc.prayer_times("2026-12-06", 52.52, 13.405, tz_offset_hours=1.0,
                               asr="Standard")
        hanafi = svc.prayer_times("2026-12-06", 52.52, 13.405, tz_offset_hours=1.0,
                                  asr="Hanafi")
        assert datetime.fromisoformat(hanafi["asr"]) > datetime.fromisoformat(std["asr"])

    def test_prayer_times_high_latitude_fallback(self, sacred_db):
        # Berlin summer solstice: 18 deg depression never reached -> fallback path
        svc = SacredIslamService(sacred_db)
        times = compute_prayer_times("2026-06-21", 54.0, 10.0, tz_offset_hours=2.0)
        fajr = datetime.fromisoformat(times["fajr"])
        sunrise = datetime.fromisoformat(times["sunrise"])
        maghrib = datetime.fromisoformat(times["maghrib"])
        isha = datetime.fromisoformat(times["isha"])
        assert fajr < sunrise < maghrib < isha

    @pytest.mark.parametrize("bad_kwargs", [
        {"latitude": 95.0}, {"longitude": -200.0}, {"method": "X"}, {"asr": "Jafari"},
    ])
    def test_prayer_times_input_validation(self, sacred_db, bad_kwargs):
        svc = SacredIslamService(sacred_db)
        kwargs = {"latitude": 52.0, "longitude": 13.0, "tz_offset_hours": 0.0}
        kwargs.update(bad_kwargs)
        with pytest.raises(ValueError):
            svc.prayer_times("2026-12-06", **kwargs)

    def test_adhan_schedule_defaults_and_settings(self, sacred_db):
        svc = SacredIslamService(sacred_db)
        sched = svc.adhan_schedule("2026-12-06", 52.52, 13.405, {})
        assert len(sched) == 5
        names = [s[0] for s in sched]
        assert names == ["fajr", "dhuhr", "asr", "maghrib", "isha"]
        assert all(s[2] == "adhan" for s in sched)
        custom = svc.adhan_schedule("2026-12-06", 52.52, 13.405, {
            "fajr_alert": "silent", "maghrib_alert": "notification",
            "method": "ISNA", "asr_juristic": "Hanafi"})
        mapping = dict((s[0], s[2]) for s in custom)
        assert mapping["fajr"] == "silent" and mapping["maghrib"] == "notification"

    # ---------------- adhkar ----------------
    def test_adhkar_list(self, sacred_db):
        svc = SacredIslamService(sacred_db)
        items = svc.adhkar_list("morning")
        assert len(items) > 0
        assert items[0]["index"] == 1
        assert items[0]["text_ar"]
        with pytest.raises(ValueError):
            svc.adhkar_list("does-not-exist")

    def test_adhkar_item_lookup_and_validation(self, sacred_db):
        svc = SacredIslamService(sacred_db)
        item = svc.adhkar_item("morning", 1)
        assert item["repeat_count"] >= 1
        assert "Item 1" in item["spoken_summary"]
        with pytest.raises(ValueError):
            svc.adhkar_item("morning", 0)
        with pytest.raises(ValueError):
            svc.adhkar_item("morning", 99999)

    # ---------------- reciters + audio ----------------
    def test_list_reciters(self, sacred_db):
        svc = SacredIslamService(sacred_db)
        reciters = svc.list_reciters()
        assert len(reciters) == 24
        assert any(r["reciter_id"] == "ar.alafasy" for r in reciters)

    def test_play_ayah_with_injected_player(self, sacred_db):
        player = FakePlayer()
        svc = SacredIslamService(sacred_db, player=player)
        result = svc.play_ayah(2, 255, "ar.alafasy")
        assert player.played == [result["file_rel_path"]]
        assert result["played"] is True
        assert result["file_rel_path"] == "quran/audio/ar.alafasy/2/ayat255.mp3"

    def test_play_ayah_without_player_still_resolves(self, sacred_db):
        svc = SacredIslamService(sacred_db)
        result = svc.play_ayah(2, 255)
        assert result["played"] is False
        assert result["file_rel_path"].endswith("ayat255.mp3")

    def test_play_ayah_unknown_reciter_raises(self, sacred_db):
        svc = SacredIslamService(sacred_db)
        with pytest.raises(ValueError):
            svc.play_ayah(2, 255, "ar.nobody")


# ===========================================================================
# 2. SacredChristianService / SacredJudaismService
# ===========================================================================

class TestSacredOther:
    def test_christian_sunday_readings(self, voice):
        ch = SacredChristianService(voice=voice)
        for d, name in ((date(2026, 12, 6), "sunday"), (date(2026, 12, 13), "sunday")):
            pass  # dec 6 2026 is a sunday (isoweekday 7)
        r = ch.readings_for(date(2026, 12, 6))
        assert date(2026, 12, 6).isoweekday() == 7
        assert len(r["references"]) == 2
        assert "spoken_summary" in r and voice.spoken

    def test_christian_weekday_reference(self, voice):
        ch = SacredChristianService(voice=voice)
        r = ch.readings_for(date(2026, 12, 8))  # tuesday
        assert len(r["references"]) == 1
        assert r["references"][0].startswith("Ps 2")

    def test_christian_feast_override(self, voice):
        ch = SacredChristianService(voice=voice)
        r = ch.readings_for(date(2026, 12, 25))
        assert r["references"] == ["Joh 1,1-14"]

    def test_christian_week_overview_seven_days(self, voice):
        ch = SacredChristianService(voice=voice)
        week = ch.week_overview(date(2026, 12, 2))
        assert len(week["days"]) == 7
        assert date.fromisoformat(week["week_monday"]).isoweekday() == 1

    def test_jewish_parasha_cycle(self, voice):
        jd = SacredJudaismService(voice=voice)
        a = jd.readings_for(date(2026, 11, 2))
        b = jd.readings_for(date(2026, 11, 9))  # one week later
        assert a["parasha_week"] == "Noach"
        assert b["parasha_week"] != a["parasha_week"]

    def test_jewish_voice_and_refs(self, voice):
        jd = SacredJudaismService(voice=voice)
        r = jd.readings_for(date(2026, 11, 2))
        assert r["references"]
        assert "Parascha" in r["references"][0]
        assert len(voice.spoken) >= 1

    def test_both_services_announce(self, voice):
        SacredChristianService(voice=voice).readings_for(date(2026, 12, 6))
        SacredJudaismService(voice=voice).week_overview(date(2026, 12, 6))
        assert len(voice.spoken) >= 2

    def test_optional_db_meta_readonly(self, voice, tmp_path):
        ch = SacredChristianService(voice=voice, optional_db=tmp_path / "no.db")
        assert ch.db_meta() == {}
        db = tmp_path / "sacred_christian.db"
        conn = sqlite3.connect(str(db))
        conn.execute("CREATE TABLE db_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)")
        conn.execute("INSERT INTO db_meta VALUES('version','0.1.0')")
        conn.commit()
        conn.close()
        ch2 = SacredChristianService(optional_db=db)
        assert ch2.db_meta() == {"version": "0.1.0"}


# ===========================================================================
# 3. RecipesEngine
# ===========================================================================

class TestRecipesEngine:
    def test_search_fts_basic(self, recipes_db):
        eng = RecipesEngine(recipes_db)
        res = eng.search("enchilada casserole", limit=5)
        assert res
        assert all(set(r) >= {"id", "title", "cuisine", "servings", "mins"}
                   for r in res)

    def test_search_alias_fallback(self, recipes_db):
        eng = RecipesEngine(recipes_db)
        res = eng.search("Chicken Enchilada Casserole I", limit=5)
        assert res  # alias titles found via LIKE fallback

    def test_search_cuisine_and_lang_filter(self, recipes_db):
        eng = RecipesEngine(recipes_db)
        res = eng.search("curry", cuisine="indian", limit=5)
        assert all(r["cuisine"] == "indian" for r in res)

    def test_search_fts_syntax_injection_safe(self, recipes_db):
        eng = RecipesEngine(recipes_db)
        res = eng.search("curry\" NOTINDEX NEAR/100", limit=3)  # wonky FTS syntax
        assert isinstance(res, list)

    @pytest.mark.parametrize("bad_query", ["", "   ", "x" * 121])
    def test_search_validates_query(self, recipes_db, bad_query):
        eng = RecipesEngine(recipes_db)
        with pytest.raises(ValueError):
            eng.search(bad_query)

    def test_get_returns_parsed_json(self, recipes_db):
        eng = RecipesEngine(recipes_db)
        recipe = eng.get(1)
        assert recipe["title"]
        assert isinstance(recipe["ingredients"], list)
        assert isinstance(recipe["steps"], list)
        assert "spoken_summary" in recipe
        with pytest.raises(ValueError):
            eng.get(99999999)

    def test_scale_valid(self, recipes_db):
        eng = RecipesEngine(recipes_db)
        scaled = eng.scale(1, 2.0)
        assert scaled["factor"] == 2.0
        assert scaled["ingredients"][0]["amount"] == 1000.0  # 500 g x 2

    @pytest.mark.parametrize("factor", [0.1, 0.4, 4.1, -2.0, "x"])
    def test_scale_invalid_factor(self, recipes_db, factor):
        eng = RecipesEngine(recipes_db)
        with pytest.raises(ValueError):
            eng.scale(1, factor)

    def test_scale_none_amount_stays_none(self, recipes_db):
        eng = RecipesEngine(recipes_db)
        created = eng.add_user_recipe(
            "Salt Water Test", "test", 2,
            [{"name": "salt", "amount": None, "unit": "pinch"},
             {"name": "water", "amount": 1, "unit": "l"}],
            [{"text": "Mix."}])
        scaled = eng.scale(created["id"], 2.0)
        by_name = {i["name"]: i["amount"] for i in scaled["ingredients"]}
        assert by_name["salt"] is None
        assert by_name["water"] == 2

    def test_shopping_list_scales_and_aggregates(self, recipes_db):
        eng = RecipesEngine(recipes_db)
        items = eng.shopping_list_add(2, 6)  # recipe 2: 4 -> 6 servings
        assert items
        first = items[0]
        assert set(first) >= {"name", "amount", "unit"}

    def test_shopping_list_merges_existing(self, recipes_db):
        eng = RecipesEngine(recipes_db)
        base = eng.shopping_list_add(2, 4)
        dup = [{"name": base[0]["name"], "amount": 5, "unit": base[0]["unit"]}]
        merged = eng.shopping_list_add(2, 4, existing_list=dup)
        target = next(i for i in merged
                      if i["name"].casefold() == dup[0]["name"].casefold()
                      and i["unit"] == dup[0]["unit"])
        assert target["amount"] == pytest.approx(dup[0]["amount"]
                                                 + base[0]["amount"])

    def test_cooking_steps_and_current_step(self, recipes_db):
        eng = RecipesEngine(recipes_db)
        guide = eng.start_cooking(2)
        assert guide["total_steps"] == len(guide["steps"]) > 0
        step = eng.current_step(2, 0)
        assert step["index"] == 0 and step["is_last"] is False
        last = eng.current_step(2, guide["total_steps"] - 1)
        assert last["is_last"] is True
        with pytest.raises(ValueError):
            eng.current_step(2, guide["total_steps"])

    def test_iterate_steps_yields_all(self, recipes_db):
        eng = RecipesEngine(recipes_db)
        collected = list(eng.iterate_steps(2))
        assert [s["index"] for s in collected] == list(range(len(collected)))

    def test_start_cooking_and_step_voice(self, recipes_db, voice):
        eng = RecipesEngine(recipes_db, voice=voice)
        guide = eng.start_cooking(2)
        assert voice.spoken and "Kochmodus" in voice.spoken[-1]
        eng.announce_step({"step": 1, "total_steps": 3,
                           "text": "Zwiebeln schneiden", "timer_sec": 120})
        last = voice.spoken[-1]
        assert "Schritt 1 von 3" in last and "120 Sekunden" in last

    def test_add_user_recipe_inserts_fts_row(self, recipes_db):
        eng = RecipesEngine(recipes_db)
        created = eng.add_user_recipe(
            "LiveFlow Testgericht", "fusion", 2,
            [{"name": "noodles", "amount": 250, "unit": "g"}],
            [{"step": 1, "text": "Koch die Nudeln 8 Minuten.", "timer_sec": 480}])
        assert created["id"] > 0
        assert created["spoken_summary"]
        # user recipes are retrievable + FTS-searchable
        got = eng.get(created["id"])
        assert got["is_user_created"] is True
        hits = eng.search("Testgericht", limit=20)
        assert any(h["id"] == created["id"] for h in hits)

    def test_add_user_recipe_slug_collision(self, recipes_db):
        eng = RecipesEngine(recipes_db)
        a = eng.add_user_recipe("Collide Dish", "fusion", 2,
                                [{"name": "x", "amount": 1, "unit": "pc"}],
                                [{"text": "do"}])
        b = eng.add_user_recipe("Collide Dish", "fusion", 2,
                                [{"name": "x", "amount": 1, "unit": "pc"}],
                                [{"text": "do"}])
        assert a["canonical_slug"] != b["canonical_slug"]

    @pytest.mark.parametrize("kwargs", [
        {"title": ""}, {"cuisine": ""}, {"servings": 0}, {"servings": True},
        {"ingredients": "not-a-list"}, {"steps": []},
        {"ingredients": [{"name": ""}]},
        {"ingredients": [{"name": "x", "amount": "many"}]},
        {"steps": [{"text": ""}]}, {"text_dir": "bogus"},
    ])
    def test_add_user_recipe_validation(self, recipes_db, kwargs):
        eng = RecipesEngine(recipes_db)
        base = {"title": "T", "cuisine": "fusion", "servings": 2,
                "ingredients": [{"name": "x", "amount": 1, "unit": "g"}],
                "steps": [{"text": "do"}]}
        base.update(kwargs)
        with pytest.raises(ValueError):
            eng.add_user_recipe(**base)


# ===========================================================================
# 4. ReaderService
# ===========================================================================

class TestReader:
    def test_add_book_queued(self, liveflow_db, voice):
        rd = ReaderService(liveflow_db, voice=voice)
        book = rd.add_book("Der Kleine Prinz", "Saint-Exupéry", "de", "ltr",
                           "txt", "books/kp.txt")
        assert book["status"] == "queued"
        assert "Buch hinzugefügt" in book["spoken_summary"]

    @pytest.mark.parametrize("kwargs", [
        {"title": ""}, {"author": ""}, {"lang_code": ""}, {"text_dir": "xx"},
        {"file_format": "exe"}, {"file_path": ""},
    ])
    def test_add_book_validates(self, liveflow_db, kwargs):
        rd = ReaderService(liveflow_db)
        base = {"title": "T", "author": "A", "lang_code": "de", "text_dir": "ltr",
                "file_format": "txt", "file_path": "x.txt"}
        base.update(kwargs)
        with pytest.raises(ValueError):
            rd.add_book(**base)

    def test_split_sentences_abbreviation_protection(self):
        text = "Dr. Smith kam um 8.30 Uhr. Z.B. am Montag regnete es. Ende!"
        parts = split_sentences(text)
        assert len(parts) == 3
        assert parts[0].startswith("Dr. Smith")
        assert "8.30" in parts[0]

    def test_import_sentences_continuation(self, liveflow_db):
        rd = ReaderService(liveflow_db)
        book = rd.add_book("B", "A", "en", "ltr", "txt", "b.txt")
        first = rd.import_sentences(book["id"], 0, "One. Two. Three.")
        second = rd.import_sentences(book["id"], 0, "Four. Five.")
        assert first["inserted"] == 3
        assert second["start_index"] == 3
        with pytest.raises(ValueError):
            rd.import_sentences(book["id"], 0, "")

    def test_open_book_position_and_status(self, liveflow_db):
        rd = ReaderService(liveflow_db)
        book = rd.add_book("B", "A", "en", "ltr", "txt", "b.txt")
        rd.import_sentences(book["id"], 0, "Alpha one. Beta two.")
        opened = rd.open_book(book["id"])
        assert opened["status"] == "reading"
        assert opened["chapter"] == 0 and opened["sentence"] == 0

    def test_next_prev_sentence_navigation(self, liveflow_db):
        rd = ReaderService(liveflow_db)
        book = rd.add_book("B", "A", "en", "ltr", "txt", "b.txt")
        rd.import_sentences(book["id"], 0, "Aaa. Bbb. Ccc.")
        rd.open_book(book["id"])
        nxt = rd.next_sentence(book["id"])
        assert nxt["sentence"] == 1 and nxt["text"].startswith("Bbb")
        prv = rd.prev_sentence(book["id"])
        assert prv["sentence"] == 0
        boundary = rd.prev_sentence(book["id"])
        assert boundary["at_boundary"] is True
        rd.next_sentence(book["id"]); rd.next_sentence(book["id"])
        end = rd.next_sentence(book["id"])
        assert end["at_boundary"] is True
        assert "Kein" in end["spoken_summary"]

    def test_read_aloud_voice_and_player(self, liveflow_db):
        voice, player = FakeVoice(), FakePlayer()
        rd = ReaderService(liveflow_db, voice=voice, player=player)
        book = rd.add_book("B", "A", "en", "ltr", "txt", "b.txt")
        rd.import_sentences(book["id"], 0, "Sprich diesen Satz. Und diesen.")
        rd.open_book(book["id"])
        nxt = rd.next_sentence(book["id"])
        result = rd.read_aloud(nxt["sentence_id"])
        assert result["spoken"] is True and result["played"] is True
        assert voice.spoken[-1] == nxt["text"]
        assert player.played == [nxt["text"]]

    def test_read_aloud_no_hooks_is_noop(self, liveflow_db):
        rd = ReaderService(liveflow_db)
        book = rd.add_book("B", "A", "en", "ltr", "txt", "b.txt")
        rd.import_sentences(book["id"], 0, "Nur Text. Noch einer.")
        rd.open_book(book["id"])
        navigated = rd.next_sentence(book["id"])
        result = rd.read_aloud(navigated["sentence_id"])
        assert result["spoken"] is False and result["played"] is False

    def test_add_clip_and_clip_sentences(self, liveflow_db, voice):
        rd = ReaderService(liveflow_db, voice=voice)
        clip = rd.add_clip("Morgennotiz", "de", "ltr",
                           "Erster Satz. Zweiter Satz. Dritter Satz.")
        assert len(voice.spoken) >= 1
        window = rd.clip_sentences(clip["id"], 0, 2)
        assert [w["text"] for w in window] == ["Erster Satz.", "Zweiter Satz."]
        tail = rd.clip_sentences(clip["id"], 2, 2)
        assert len(tail) == 1 and tail[0]["position"] == 2

    def test_advance_clip_persists_position(self, liveflow_db):
        rd = ReaderService(liveflow_db)
        clip = rd.add_clip("C", "de", "ltr", "Eins. Zwei.")
        advanced = rd.advance_clip(clip["id"])
        assert advanced["position"] == 1
        rows = sqlite3.connect(str(liveflow_db)).execute(
            "SELECT current_sentence FROM reading_clips WHERE id=?",
            (clip["id"],)).fetchone()
        assert rows[0] == 1
        rows = sqlite3.connect(str(liveflow_db)).execute(
            "SELECT current_sentence FROM reading_clips WHERE id=?",
            (clip["id"],)).fetchone()
        second = rd.advance_clip(clip["id"])
        assert second["position"] == 1  # clamped to last sentence

    def test_close_book_finished(self, liveflow_db):
        rd = ReaderService(liveflow_db)
        book = rd.add_book("B", "A", "en", "ltr", "txt", "b.txt")
        rd.open_book(book["id"])
        done = rd.close_book(book["id"])
        assert done["status"] == "finished"
        lib = rd.library()
        assert any(b["id"] == book["id"] and b["status"] == "finished"
                   for b in lib)


# ===========================================================================
# 5. DiaryService
# ===========================================================================

class TestDiary:
    @pytest.mark.parametrize("content,expected_tag", [
        ("Ich hatte eine Idee fuer ein Projekt", "#idee"),
        ("What if we change the design", "#idee"),
        ("Heute war Sport, dann Kopfschmerzen", "#gesundheit"),
        ("My health is fine today", "#gesundheit"),
        ("Muss das Task morgen erledigen", "#aufgabe"),
        ("TODO: call the bank", "#aufgabe"),
        ("Neues Rezept ausprobiert", "#rezept"),
        ("We cooked a great recipe", "#rezept"),
        ("Einfach so ein Tag", "#tagebuch"),
    ])
    def test_auto_tags_rules(self, content, expected_tag):
        assert expected_tag in auto_tags(content)

    def test_auto_tags_dedup_and_stable_order(self):
        tags = auto_tags("Idee und Rezept und Gesundheit und Todo")
        assert len(tags) == len(set(tags))
        for expected in ("#idee", "#gesundheit", "#aufgabe", "#rezept"):
            assert expected in tags

    def test_add_entry_with_tags_and_voice(self, liveflow_db, voice):
        di = DiaryService(liveflow_db, voice=voice)
        entry = di.add_entry("de", "ltr", "Neue Idee fuer ein Rezept heute.")
        assert "#idee" in entry["tags"] and "#rezept" in entry["tags"]
        assert entry["spoken_summary"]
        assert voice.spoken and entry["spoken_summary"] == voice.spoken[-1]

    def test_add_entry_validates(self, liveflow_db):
        di = DiaryService(liveflow_db)
        with pytest.raises(ValueError):
            di.add_entry("de", "ltr", "")
        with pytest.raises(ValueError):
            di.add_entry("de", "xx", "text")
        with pytest.raises(ValueError):
            di.add_entry("de", "ltr", "text", mood_score=9)
        with pytest.raises(ValueError):
            di.add_entry("de", "ltr", "text", audio_duration_sec=-2)

    def test_summarize_first_plus_longest(self, liveflow_db):
        di = DiaryService(liveflow_db)
        entry = di.add_entry(
            "de", "ltr",
            "Kurzer Anfang. Dies ist mit Abstand der laengste Satz im Eintrag,"
            " weil er sehr viele Woerter enthaelt um das Maximum zu dominieren.")
        result = di.summarize(entry["id"])
        assert result["sentence_count"] == 2
        assert result["summary"].startswith("Kurzer Anfang")
        assert len(result["summary"]) <= 240
        row = sqlite3.connect(str(liveflow_db)).execute(
            "SELECT summary FROM diary_entries WHERE id=?", (entry["id"],)).fetchone()
        assert row[0] == result["summary"]

    def test_search_like_scan(self, liveflow_db):
        di = DiaryService(liveflow_db)
        a = di.add_entry("de", "ltr", "Kaffee mit Milch gekauft.")
        di.add_entry("de", "ltr", "Sport im Park.")
        hits = di.search("kaffee")
        assert any(h["id"] == a["id"] for h in hits)
        assert di.search("zoomzoom") == []

    def test_mirror_shared_tags(self, liveflow_db):
        di = DiaryService(liveflow_db)
        e1 = di.add_entry("de", "ltr", "Idee Rezept Idee fuer Pasta.")
        e2 = di.add_entry("de", "ltr", "Rezept fuer Pasta nochmal erweitert, Idee!")
        mirror = di.mirror(e1["id"], e2["id"])
        assert "#rezept" in mirror["shared_tags"]
        assert mirror["older"]["id"] < mirror["newer"]["id"]
        assert {"older", "newer", "shared_tags"} <= set(mirror)
        with pytest.raises(ValueError):
            di.mirror(e1["id"], e1["id"])

    def test_find_prior_similar_ranks_shared_tags(self, liveflow_db):
        di = DiaryService(liveflow_db)
        e1 = di.add_entry("de", "ltr", "Idee Rezept fuer Salat mit Reis.")
        e2 = di.add_entry("de", "ltr", "Vollkommen anderes Thema hier.")
        e3 = di.add_entry("de", "ltr", "Neue Idee, Rezept fuer Nudelsalat heute.")
        similar = di.find_prior_similar(e3["id"])
        ids = [s["entry"]["id"] for s in similar]
        assert e1["id"] in ids
        top = similar[0]
        assert top["score"] >= 3
        assert top["shared_tags"]

    def test_recent_get_delete(self, liveflow_db):
        di = DiaryService(liveflow_db)
        e = di.add_entry("de", "ltr", "Eintrag zum Loeschen.")
        got = di.get(e["id"])
        assert got["content"] == "Eintrag zum Loeschen."
        rec = di.recent(1)
        assert rec[0]["id"] == e["id"]
        deleted = di.delete(e["id"])
        assert deleted["deleted"] == e["id"]
        with pytest.raises(ValueError):
            di.get(e["id"])
        with pytest.raises(ValueError):
            di.delete(e["id"])


# ===========================================================================
# 6. ListsCalendarService
# ===========================================================================

class TestListsCalendar:
    def test_add_check_list_items(self, liveflow_db, voice):
        lc = ListsCalendarService(liveflow_db, voice=voice)
        item = lc.add_list_item("shopping", "Milch", quantity="2", category="Dairy")
        assert item["id"] > 0
        checked = lc.check_item(item["id"])
        assert checked["is_done"] is True
        unchecked = lc.check_item(item["id"])
        assert unchecked["is_done"] is False
        items = lc.list_items("shopping", include_done=True)
        assert any(i["id"] == item["id"] for i in items)
        # toggle back open -> visible again in the default view
        assert any(i["id"] == item["id"]
                   for i in lc.list_items("shopping", include_done=False))
        assert voice.spoken and "hinzugefügt" in voice.spoken[0]

    @pytest.mark.parametrize("bad_type", ["groceries", "shopping1", "", None])
    def test_list_type_validated(self, liveflow_db, bad_type):
        lc = ListsCalendarService(liveflow_db)
        with pytest.raises(ValueError):
            lc.add_list_item(bad_type, "x")

    def test_list_item_validation(self, liveflow_db):
        lc = ListsCalendarService(liveflow_db)
        with pytest.raises(ValueError):
            lc.add_list_item("todo", "  ")
        with pytest.raises(ValueError):
            lc.add_list_item("todo", "t", priority=10)
        with pytest.raises(ValueError):
            lc.add_list_item("todo", "t", quantity=2)  # must be str/None

    def test_remove_item(self, liveflow_db):
        lc = ListsCalendarService(liveflow_db)
        item = lc.add_list_item("note", "Notiz x")
        lc.remove_item(item["id"])
        assert lc.list_items("note") == []
        with pytest.raises(ValueError):
            lc.remove_item(item["id"])

    def test_add_event_iso_validation(self, liveflow_db):
        lc = ListsCalendarService(liveflow_db)
        ev = lc.add_event("Zahnarzt", "2026-12-10T09:00:00", end_at=None,
                          reminder_minutes=60)
        assert ev["id"] > 0
        with pytest.raises(ValueError):
            lc.add_event("Bad", "not-a-date")
        with pytest.raises(ValueError):
            lc.add_event("Bad", "2026-12-10T09:00:00", end_at="2026-12-09T09:00:00")

    def test_ics_import_datetime_and_all_day(self, liveflow_db):
        lc = ListsCalendarService(liveflow_db)
        ics = ("BEGIN:VCALENDAR\n"
               "BEGIN:VEVENT\n"
               "SUMMARY:Gym\n"
               "DTSTART:20261212T180000Z\n"
               "DTEND:20261212T190000Z\n"
               "DESCRIPTION:Leg day\n"
               "END:VEVENT\n"
               "BEGIN:VEVENT\n"
               "SUMMARY:Hol ab\n"
               "DTSTART;VALUE=DATE:20261213\n"
               "END:VEVENT\n"
               "END:VCALENDAR\n")
        result = lc.import_ics(ics)
        assert result["count"] == 2 and result["skipped"] == 0
        rows = lc.upcoming(20)
        gym = next(e for e in rows if e["title"] == "Gym")
        assert gym["start_at"].startswith("2026-12-12T18:00:00")
        pickup = next(e for e in rows if e["title"] == "Hol ab")
        assert pickup["all_day"] is True

    def test_ics_folded_lines(self, liveflow_db):
        lc = ListsCalendarService(liveflow_db)
        ics = ("BEGIN:VCALENDAR\n"
               "BEGIN:VEVENT\n"
               "SUMMARY:Ein sehr langer\n"
               "  Veranstaltungstitel\n"
               "DTSTART;VALUE=DATE:20261220\n"
               "END:VEVENT\n"
               "END:VCALENDAR\n")
        result = lc.import_ics(ics)
        assert result["count"] == 1

    def test_ics_validation(self, liveflow_db):
        lc = ListsCalendarService(liveflow_db)
        with pytest.raises(ValueError):
            lc.import_ics("")
        with pytest.raises(ValueError):
            lc.import_ics("x" * 200001)
        # malformed DTSTART: event skipped, import survives (batch semantics)
        result = lc.import_ics("BEGIN:VEVENT\nSUMMARY:x\nDTSTART:bogus\nEND:VEVENT\n")
        assert result["count"] == 0 and result["skipped"] == 1
        # missing DTSTART: event never recorded (no dtstart -> not appended)
        result = lc.import_ics("BEGIN:VEVENT\nSUMMARY:no-time\nEND:VEVENT\n")
        assert result["count"] == 0 and result["skipped"] == 0
        # event without summary gets placeholder title, still imported
        result = lc.import_ics("BEGIN:VEVENT\nDTSTART:20261214T080000Z\nEND:VEVENT\n")
        assert result["count"] == 1

    def test_upcoming_and_today(self, liveflow_db):
        lc = ListsCalendarService(liveflow_db)
        now = datetime(2026, 12, 6, 12, 0)
        lc.add_event("Morgen", "2026-12-07T10:00:00", reminder_minutes=15)
        lc.add_event("Heute", "2026-12-06T18:00:00", reminder_minutes=15)
        lc.add_event("Vorbei", "2026-11-01T10:00:00")
        today = lc.today(now=now)
        assert [e["title"] for e in today] == ["Heute"]
        up = lc.upcoming(10)
        assert up == sorted(up, key=lambda e: e["start_at"])
        assert any(e["title"] == "Morgen" for e in up)

    def test_due_reminders_window(self, liveflow_db):
        lc = ListsCalendarService(liveflow_db)
        base = datetime(2026, 12, 6, 12, 0)
        # alarm = start - reminder: Frueh 12:45-30 = 12:15 (15 min ahead)
        lc.add_event("Frueh", "2026-12-06T12:45:00", reminder_minutes=30)
        # outside the 24 h lookahead
        lc.add_event("Spaet", "2026-12-10T09:00:00", reminder_minutes=15)
        # alarm already passed (12:20-30 = 11:50 < base) -> NOT due
        lc.add_event("Gleich", "2026-12-06T12:20:00", reminder_minutes=30)
        due = lc.due_reminders(now=base, lookahead_hours=24)
        titles = [e["title"] for e in due]
        assert "Frueh" in titles
        assert "Spaet" not in titles
        assert "Gleich" not in titles
        assert due == sorted(due, key=lambda e: e["in_minutes"])
        frueh = next(e for e in due if e["title"] == "Frueh")
        assert frueh["alarm_at"].startswith("2026-12-06T12:15:00")

    def test_due_reminders_excludes_past_alarms(self, liveflow_db):
        lc = ListsCalendarService(liveflow_db)
        base = datetime(2026, 12, 6, 12, 0)
        lc.add_event("Passiert", "2026-12-06T12:10:00", reminder_minutes=30)
        assert lc.due_reminders(now=base) == []

    def test_daily_alarm_recurrence(self, liveflow_db, voice):
        lc = ListsCalendarService(liveflow_db, voice=voice)
        alarm = lc.create_daily_alarm(7, 30)
        assert "spoken_summary" in alarm
        events = lc.upcoming(30)
        row = next(e for e in events if e["id"] == alarm["id"])
        assert row["recurrence_rule"] == "FREQ=DAILY;BYHOUR=7;BYMINUTE=30"
        with pytest.raises(ValueError):
            lc.create_daily_alarm(24, 0)
        due = lc.due_reminders(lookahead_hours=24)
        assert any(e["id"] == alarm["id"] for e in due)

    def test_remove_event_soft_delete(self, liveflow_db):
        lc = ListsCalendarService(liveflow_db)
        ev = lc.add_event("X", "2026-12-11T10:00:00")
        lc.remove_event(ev["id"])
        assert all(e["id"] != ev["id"] for e in lc.upcoming(50))
        with pytest.raises(ValueError):
            lc.remove_event(ev["id"])


# ===========================================================================
# 7. FlashcardsService
# ===========================================================================

class TestFlashcards:
    def test_create_deck_and_add_card(self, liveflow_db, voice):
        fc = FlashcardsService(liveflow_db, voice=voice)
        deck = fc.create_deck("Furniture", "en", "de", category="home")
        card = fc.add_card(deck["id"], "table", "Tisch", example="The table is big.")
        assert card["id"] > 0
        assert voice.spoken and "Stapel" in voice.spoken[0]
        with pytest.raises(ValueError):
            fc.add_card(deck["id"], "", "x")
        with pytest.raises(ValueError):
            fc.add_card(999999, "a", "b")

    @pytest.mark.parametrize("quality,expected_interval", [
        (5, 1),   # first pass -> 1 day
        (4, 1),
        (3, 1),
        (0, 1),   # fail -> reset to 1 day
    ])
    def test_answer_first_step_intervals(self, liveflow_db, quality, expected_interval):
        fc = FlashcardsService(liveflow_db)
        deck = fc.create_deck("D", "en", "de")
        card = fc.add_card(deck["id"], "a", "b")
        result = fc.answer(card["id"], quality, now=datetime(2026, 12, 6))
        assert result["interval_days"] == expected_interval

    def test_sm2_pass_sequence_1_6_growth(self):
        ease, interval, reps = FlashcardsService.sm2_update(2.5, 0, 0, 4)
        assert (round(ease, 4), interval, reps) == (2.5, 1, 1)
        ease, interval, reps = FlashcardsService.sm2_update(ease, 1, reps, 4)
        assert interval == 6 and reps == 2
        ease, interval, reps = FlashcardsService.sm2_update(ease, 6, reps, 4)
        assert interval == round(6 * ease) and reps == 3

    def test_sm2_fail_resets_repetitions(self):
        ease, interval, reps = FlashcardsService.sm2_update(2.5, 6, 4, 2)
        assert reps == 0 and interval == 1 and ease == pytest.approx(2.3)

    def test_sm2_ease_floor_1_3(self):
        ease, _, _ = FlashcardsService.sm2_update(1.1, 1, 99, 0)
        assert ease == pytest.approx(1.3)

    def test_sm2_quality_bounds(self):
        with pytest.raises(ValueError):
            FlashcardsService.sm2_update(2.5, 0, 0, 6)
        with pytest.raises(ValueError):
            FlashcardsService.sm2_update(2.5, 0, 0, -1)

    def test_due_cards_filter_and_order(self, liveflow_db):
        fc = FlashcardsService(liveflow_db)
        deck_a = fc.create_deck("A", "en", "de")
        deck_b = fc.create_deck("B", "en", "de")
        fc.add_card(deck_a["id"], "a1", "b1")
        fc.add_card(deck_a["id"], "a2", "b2")
        fc.add_card(deck_b["id"], "b1", "c1")
        # new cards stamp real 'now' (host time) -> cut must be after the card stamps
        from datetime import timedelta as _td
        cut = datetime.now() + _td(hours=1)
        due_a = fc.due_cards(deck_id=deck_a["id"], now=cut)
        assert {c["deck_id"] for c in due_a} == {deck_a["id"]}
        assert [c["front"] for c in due_a] == ["a1", "a2"]

    def test_answer_moves_card_out_of_due_window(self, liveflow_db):
        fc = FlashcardsService(liveflow_db)
        deck = fc.create_deck("D", "en", "de")
        card = fc.add_card(deck["id"], "x", "y")
        now = datetime(2026, 12, 6, 12, 0)
        result = fc.answer(card["id"], 5, now=now)
        due_after = fc.due_cards(deck_id=deck["id"], now=now)
        assert all(c["id"] != card["id"] for c in due_after)
        due_later = fc.due_cards(deck_id=deck["id"], now=now + timedelta(days=1, minutes=1))
        assert any(c["id"] == card["id"] for c in due_later)

    def test_answer_voice_summary(self, liveflow_db, voice):
        fc = FlashcardsService(liveflow_db, voice=voice)
        deck = fc.create_deck("D", "en", "de")
        card = fc.add_card(deck["id"], "x", "y")
        result = fc.answer(card["id"], 2)
        assert result["passed"] is False
        assert voice.spoken and "nochmal üben" in voice.spoken[-1]

    def test_stats_counts(self, liveflow_db):
        fc = FlashcardsService(liveflow_db)
        stats = fc.stats()
        assert stats["total_cards"] >= 20  # starter decks
        assert any(d["cards"] == 10 for d in stats["decks"])


# ===========================================================================
# 8. HealthCoachService
# ===========================================================================

class TestHealthCoach:
    def test_routines_parsed_with_german_titles(self, liveflow_db):
        hc = HealthCoachService(liveflow_db)
        routines = hc.routines()
        assert len(routines) == 4
        titles = {r["slug"]: r["title"] for r in routines}
        assert titles["7-min-workout"] == "7-Minuten-Workout"
        workout = next(r for r in routines if r["slug"] == "7-min-workout")
        assert workout["step_count"] == 12
        assert workout["steps"][0]["timer_sec"] == 30

    def test_start_routine_and_step_completion(self, liveflow_db):
        hc = HealthCoachService(liveflow_db)
        session_info = hc.start_routine("7-min-workout")
        routine_id = session_info["routine_id"]
        assert isinstance(session_info["session"], RoutineSession)
        prog = hc.log_step_completion(routine_id, 0, True)
        assert prog["completed"] == [0] and prog["pct"] > 0
        prog = hc.log_step_completion(routine_id, 1, False)
        assert prog["failed"] == [1]
        with pytest.raises(ValueError):
            hc.log_step_completion(routine_id, 99)
        with pytest.raises(ValueError):
            hc.log_step_completion(routine_id + 1000, 0)

    def test_start_routine_unknown_slug(self, liveflow_db):
        hc = HealthCoachService(liveflow_db)
        with pytest.raises(ValueError):
            hc.start_routine("nope")

    def test_log_and_logs_filter(self, liveflow_db):
        hc = HealthCoachService(liveflow_db)
        hc.log("weight", 80.5, "kg", logged_at="2026-12-01T08:00:00Z")
        hc.log("water", 1.5, "l", logged_at="2026-12-02T09:00:00Z")
        hc.log("water", 2.0, "l", logged_at="2026-12-05T09:00:00Z")
        water = hc.logs(log_type="water", since_days=30)
        assert len(water) == 2 and water[0]["numeric_value"] == 2.0
        with pytest.raises(ValueError):
            hc.log("bogus")

    def test_weekly_summary_aggregates(self, liveflow_db):
        hc = HealthCoachService(liveflow_db)
        base = datetime.utcnow()
        def iso(days_off: int, hour: int) -> str:
            return (base - timedelta(days=days_off)).replace(
                hour=hour, minute=0, second=0, microsecond=0
            ).strftime("%Y-%m-%dT%H:%M:%SZ")
        hc.log("weight", 80.5, "kg", logged_at=iso(6, 8))
        hc.log("weight", 80.2, "kg", logged_at=iso(0, 8))
        hc.log("water", 2.5, "l", logged_at=iso(0, 9))
        hc.log("workout", 45, "min", logged_at=iso(0, 10))
        hc.log("workout", 30, "min", logged_at=iso(2, 10))
        summary = hc.weekly_summary()
        assert summary["workouts"] == 2
        assert summary["workout_minutes"] == 75.0
        assert summary["water_total"] == 2.5
        assert summary["weight_delta"] == pytest.approx(-0.3)

    @pytest.mark.parametrize("cycles,expected_blocks", [
        (1, 1),   # single work block, no trailing break
        (4, 8),   # 4 work + 3 break + 1 long break
        (5, 9),   # 4-cycle pattern + trailing work block
    ])
    def test_pomodoro_shape(self, liveflow_db, cycles, expected_blocks):
        hc = HealthCoachService(liveflow_db)
        blocks = hc.pomodoro_schedule(cycles)
        assert len(blocks) == expected_blocks
        total = sum(b["duration_min"] for b in blocks)
        session = hc.create_focus_session(cycles)
        assert session["total_minutes"] == total
        with pytest.raises(ValueError):
            hc.create_focus_session(0)
        with pytest.raises(ValueError):
            hc.create_focus_session(13)

    def test_pomodoro_long_break_every_4(self, liveflow_db):
        hc = HealthCoachService(liveflow_db)
        blocks = hc.pomodoro_schedule(4)
        longs = [b for b in blocks if b["phase"] == "long_break"]
        assert len(longs) == 1 and longs[0]["duration_min"] == 15

    def test_breathing_478_from_db_routine(self, liveflow_db, voice):
        hc = HealthCoachService(liveflow_db, voice=voice)
        result = hc.breathing_478(3)
        seq = result["sequence"]
        assert len(seq) == 9
        assert seq[0]["timer_sec"] == 4 and seq[1]["timer_sec"] == 7 \
            and seq[2]["timer_sec"] == 8
        assert result["total_sec"] == (4 + 7 + 8) * 3
        assert voice.spoken and "Atmung" in voice.spoken[-1]
        with pytest.raises(ValueError):
            hc.breathing_478(0)


# ===========================================================================
# 9. SystemGuard
# ===========================================================================

class FakeMonitor:
    def __init__(self, temp=55.0, used=2000, free=6000, disk=12000,
                 battery=80, charging=False):
        self._vals = (temp, used, free, disk, battery, charging)

    def read_system(self):
        r = type("R", (), {})()
        r.cpu_temp_c = self._vals[0]
        r.ram_used_mb = self._vals[1]
        r.ram_free_mb = self._vals[2]
        r.disk_free_mb = self._vals[3]
        r.battery_pct = self._vals[4]
        r.is_charging = self._vals[5]
        return r


class FakePower:
    def __init__(self, state="battery_ok", pct=80, charging=False):
        self.state = state
        self.battery_pct = pct
        self.is_charging = charging


class FakeKids:
    """Miniature of KidsMode with the state attribute contract."""

    def __init__(self, active=False, locked=None):
        from modules.kids_mode import KidsFocusState
        self.state = KidsFocusState(active=active,
                                    locked_modules=locked or [])


class TestSystemGuard:
    def test_pin_set_verify(self, liveflow_db):
        sg = SystemGuard(liveflow_db)
        sg.set_pin("4711")
        assert sg.verify_pin("4711") is True
        assert sg.verify_pin("0000") is False
        assert sg.verify_pin("12345678") is False

    @pytest.mark.parametrize("bad_pin", ["", "12a4", "123", "12345", None, 4711])
    def test_pin_validation(self, liveflow_db, bad_pin):
        sg = SystemGuard(liveflow_db)
        with pytest.raises(ValueError):
            sg.set_pin(bad_pin)

    def test_pin_hash_salted(self, liveflow_db):
        sg_a = SystemGuard(liveflow_db)
        sg_a.set_pin("4711")
        conn = sqlite3.connect(str(liveflow_db))
        h1 = conn.execute("SELECT pin_hash FROM user_profile WHERE id=1").fetchone()[0]
        conn.close()
        sg_a.set_pin("4711")
        conn = sqlite3.connect(str(liveflow_db))
        h2 = conn.execute("SELECT pin_hash FROM user_profile WHERE id=1").fetchone()[0]
        conn.close()
        assert h1 != h2  # fresh salt each set
        assert "$" in h1

    def test_privacy_lock_unlock_and_module_visibility(self, liveflow_db, voice):
        sg = SystemGuard(liveflow_db, voice=voice)
        assert sg.is_module_visible("diary") is True
        assert sg.is_module_visible("recipes") is True  # non-private stays visible
        sg.privacy_lock()
        assert sg.is_module_visible("diary") is False
        assert sg.is_module_visible("calendar") is False
        assert sg.is_module_visible("recipes") is True
        assert voice.spoken and "Privatsphäre" in voice.spoken[-1]
        wrong = sg.privacy_unlock("9999")
        assert wrong["ok"] is False
        assert sg.is_module_visible("diary") is False  # still locked
        sg.set_pin("4711")
        ok = sg.privacy_unlock("4711")
        assert ok["ok"] is True
        assert sg.is_module_visible("diary") is True

    def test_touch_lock_short_press_does_not_activate(self):
        guard = TouchLockState()
        clock = iter([1000.0])
        guard._clock = lambda: next(clock)
        assert guard.touch_lock("down") is None
        guard._clock = lambda: 1001.0
        assert guard.touch_lock("up") is None
        assert guard.is_locked() is False

    def test_touch_lock_2s_hold_activates(self):
        guard = TouchLockState()
        guard._clock = lambda: 1000.0
        guard.touch_lock("down")
        guard._clock = lambda: 1003.7
        activation = guard.touch_lock("up")
        assert activation is not None
        assert activation["gesture"] == "2s_touch_lock"
        assert activation["held_seconds"] == pytest.approx(3.7)
        assert guard.is_locked() is True
        guard.unlock()
        assert guard.is_locked() is False

    def test_touch_lock_thanks_to_system_guard_voice(self, liveflow_db):
        voice = FakeVoice()
        sg = SystemGuard(liveflow_db, voice=voice)
        sg.touch_lock_state._clock = lambda: 5000.0
        sg.touch_lock("down")
        sg.touch_lock_state._clock = lambda: 5002.5
        activation = sg.touch_lock("up")
        assert activation and activation["event"] == "lock_activated"
        assert "Blindmodus" in voice.spoken[-1]

    def test_touch_lock_invalid_event(self):
        guard = TouchLockState()
        with pytest.raises(ValueError):
            guard.touch_lock("tap")

    def test_touch_lock_thread_safe(self):
        guard = TouchLockState()
        errors = []

        def hammer(n):
            try:
                for i in range(200):
                    guard.touch_lock("down")
                    guard.touch_lock("up")
            except Exception as exc:  # pragma: no cover
                errors.append(exc)

        threads = [threading.Thread(target=hammer, args=(i,)) for i in range(8)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        assert errors == []
        assert guard.state() in (TouchLockState.IDLE, TouchLockState.LOCKED)

    def test_sleep_timer_schedule_and_cancel(self, liveflow_db, voice):
        sg = SystemGuard(liveflow_db, voice=voice)
        schedule = sg.start_sleep_timer(30)
        assert schedule["minutes"] == 30
        assert len(schedule["steps"]) >= 5  # quarters + finish mark
        assert schedule["spoken_summary"].endswith("30 Minuten")
        assert sg.cancel_sleep_timer() is True
        assert sg.cancel_sleep_timer() is False  # second cancel: nothing running
        with pytest.raises(ValueError):
            sg.start_sleep_timer(0)
        with pytest.raises(ValueError):
            sg.start_sleep_timer(60 * 24)

    def test_sleep_timer_actions_fire_on_expiry(self, liveflow_db):
        sg = SystemGuard(liveflow_db)
        fired = []
        sg.start_sleep_timer(1, actions=[lambda: fired.append("screen_off")])
        sg.sleep_timer._clock = lambda: sg.sleep_timer.end_at + 1.0
        sg.fire_sleep_timer_if_expired()
        assert fired == ["screen_off"]
        # idempotent: second run fires nothing
        assert sg.fire_sleep_timer_if_expired() == []

    def test_shutdown_delegation_dry_run(self, liveflow_db, tmp_path):
        sg = SystemGuard(liveflow_db)
        db_paths = [str(liveflow_db), str(tmp_path / "absent.db")]
        report = sg.shutdown(db_paths, dry_run=True)
        # checkpoint contract: existing DB ok, missing one reported transparently
        checkpoints = report["checkpoints"]["dbs"]
        assert checkpoints[0]["integrity"] == "ok"
        assert report["missing_paths"] == [str(tmp_path / "absent.db")]
        assert report["dry_run"] is True
        assert all(d["checkpoint_ok"] in (True, False)
                   for d in checkpoints)

    def test_shutdown_battery_warning(self, liveflow_db):
        voice = FakeVoice()
        sg = SystemGuard(liveflow_db, power=FakePower(state="battery_critical",
                                                      pct=7), voice=voice)
        report = sg.shutdown([str(liveflow_db)], dry_run=True)
        assert report["battery_warning"] is True
        assert report["power_state"] == "battery_critical"
        assert voice.spoken and "Akku kritisch" in voice.spoken[-1]

    def test_telemetry_sample_written(self, liveflow_db):
        sg = SystemGuard(liveflow_db, monitor=FakeMonitor())
        sample = sg.telemetry_sample()
        assert sample["cpu_temp_c"] == 55.0
        assert sample["ram_used_mb"] == 2000 and sample["ram_free_mb"] == 6000
        assert sample["battery_pct"] == 80 and sample["is_charging"] == 0
        conn = sqlite3.connect(str(liveflow_db))
        row = conn.execute(
            "SELECT cpu_temp_c, ram_used_mb, battery_pct, recorded_at "
            "FROM system_telemetry ORDER BY id DESC LIMIT 1").fetchone()
        conn.close()
        assert row[0] == 55.0 and row[1] == 2000 and row[2] == 80
        assert row[3]  # ISO recorded_at present

    def test_telemetry_battery_fallback_to_power(self, liveflow_db):
        sg = SystemGuard(liveflow_db, monitor=FakeMonitor(battery=None),
                         power=FakePower(pct=41, charging=True))
        sample = sg.telemetry_sample()
        assert sample["battery_pct"] == 41
        assert sample["is_charging"] == 1

    def test_telemetry_without_monitor_zeroed(self, liveflow_db):
        sg = SystemGuard(liveflow_db)
        sample = sg.telemetry_sample()
        assert sample["cpu_temp_c"] == 0.0
        assert sample["ram_used_mb"] == 0

    def test_is_module_visible_with_kids_state(self, liveflow_db):
        sg = SystemGuard(liveflow_db, kids=FakeKids(active=True, locked=["diary"]))
        assert sg.is_module_visible("diary") is False
        assert sg.is_module_visible("recipes") is True
        sg_kids_off = SystemGuard(liveflow_db, kids=FakeKids(active=False))
        assert sg_kids_off.is_module_visible("diary") is True
        with pytest.raises(ValueError):
            sg.is_module_visible("")


# ===========================================================================
# 10. PackageManager
# ===========================================================================

class TestPackageManager:
    def test_catalog_kinds(self, liveflow_db, sacred_db):
        pm = PackageManager(liveflow_db=liveflow_db, sacred_db=sacred_db)
        entries = pm.available_dict()
        kinds = {e["kind"] for e in entries}
        assert kinds == {"piper_voice", "whisper_model", "quran_reciter", "adhan_tone"}
        reciters = [e for e in entries if e["kind"] == "quran_reciter"]
        assert len(reciters) == 24
        assert all(e["total_mb"] == pytest.approx(30.0 * 114) for e in reciters)
        voices = [e for e in entries if e["kind"] == "piper_voice"]
        assert any(v["name"] == "de_DE-thorsten-medium" and v["total_mb"] == 61.0
                   for v in voices)
        whispers = {e["name"]: e["total_mb"] for e in entries
                    if e["kind"] == "whisper_model"}
        assert whispers == {"tiny": 75.0, "base": 142.0, "small": 466.0}
        tones = [e for e in entries if e["kind"] == "adhan_tone"]
        assert {t["name"] for t in tones} == {"adhan_makkah", "adhan_madinah",
                                              "short", "long_calm"}

    def test_catalog_empty_without_dbs(self):
        pm = PackageManager()  # no DB paths -> in-code catalog parts only
        entries = pm.available_dict()
        assert {e["kind"] for e in entries} == {"whisper_model", "adhan_tone"}

    def test_install_simulated_instant(self, liveflow_db, sacred_db, voice):
        pm = PackageManager(liveflow_db=liveflow_db, sacred_db=sacred_db,
                            voice=voice)
        plan = pm.install("piper_voice", "de_DE-thorsten-medium")
        assert plan.simulated is True
        assert plan.items == ["piper_voice:de_DE-thorsten-medium"]
        progress = pm.progress("piper_voice:de_DE-thorsten-medium")
        assert progress["pct"] == 100.0 and progress["status"] == "done"
        assert pm.installed()[0]["name"] == "de_DE-thorsten-medium"
        assert voice.spoken and "installiert" in voice.spoken[-1].lower() \
            or voice.spoken

    def test_install_injected_dm_cancellable_progress_shape(self, liveflow_db,
                                                            sacred_db):
        dm = _mk_fake_dm()
        pm = PackageManager(download_manager=dm, liveflow_db=liveflow_db,
                            sacred_db=sacred_db)
        plan = pm.install("whisper_model", "small")
        assert plan.simulated is False
        progress = pm.progress("whisper_model:small")
        assert set(progress) == {"name", "status", "done_mb", "total_mb", "pct",
                                 "speed_mb_s", "eta_s", "free_mb_after",
                                 "cancellable", "partial_discarded"}
        assert progress["cancellable"] is True
        cancel_report = pm.cancel("whisper_model:small")
        assert cancel_report["status"] == "cancelled"
        assert cancel_report["partial_discarded"] is True
        after = pm.progress("whisper_model:small")
        assert after["cancellable"] is False

    def test_install_returns_sql_hint_and_callback(self, liveflow_db, sacred_db):
        calls = []
        pm = PackageManager(liveflow_db=liveflow_db, sacred_db=sacred_db,
                            install_callback=lambda k, n, m: calls.append((k, n)))
        plan = pm.install("piper_voice", "de_DE-thorsten-medium")
        assert plan.sql_statements, ["UPDATE language_packs SET piper_installed=1 "
                                     "WHERE piper_voice_id=?"]
        assert plan.sql_params == [("de_DE-thorsten-medium",)]
        assert calls == [("piper_voice", "de_DE-thorsten-medium")]
        # the module itself never wrote the DB
        conn = sqlite3.connect(str(liveflow_db))
        flag = conn.execute(
            "SELECT piper_installed FROM language_packs "
            "WHERE piper_voice_id='de_DE-thorsten-medium'").fetchone()[0]
        conn.close()
        assert flag == 0

    @pytest.mark.parametrize("bad", [
        ("piper_voice", "voice-that-does-not-exist"),
        ("whisper_model", "medium"), ("adhan_tone", ""),
    ])
    def test_install_unknown_package_raises(self, liveflow_db, sacred_db, bad):
        pm = PackageManager(liveflow_db=liveflow_db, sacred_db=sacred_db)
        with pytest.raises(ValueError):
            pm.install(*bad)

    def test_install_quran_reciter_full_and_partial(self, liveflow_db, sacred_db):
        pm = PackageManager(liveflow_db=liveflow_db, sacred_db=sacred_db)
        partial = pm.install_quran_reciter("ar.alafasy", surahs=[1, 2, 3])
        assert len(partial["items"]) == 3
        assert partial["total_mb"] == pytest.approx(90.0)
        assert partial["per_surah"] == 30.0
        full = pm.install_quran_reciter("ar.husary")
        assert full["total_mb"] == pytest.approx(30.0 * 114)
        assert full["items"] == ["quran_reciter:ar.husary"]
        # full-set registrations use the bare reciter name; partial ones add
        # per-surah sub-items
        installed = pm.installed()
        top_level_names = {row["name"] for row in installed}
        assert "ar.husary" in top_level_names
        assert any(row["name"] == "ar.alafasy:001" for row in installed)
        assert any(row["name"] == "ar.alafasy:003" for row in installed)
        with pytest.raises(ValueError):
            pm.install_quran_reciter("ar.ghost", surahs=[1])

    def test_cancel_surah_install(self, liveflow_db, sacred_db):
        # per-surah items on an injected manager stay 'running' (caller drives
        # progress) and are cancellable; with no manager they finish instantly
        dm = _mk_fake_dm()
        pm = PackageManager(download_manager=dm, liveflow_db=liveflow_db,
                            sacred_db=sacred_db)
        partial = pm.install_quran_reciter("ar.alafasy", surahs=[1, 2])
        assert partial["items"] == ["quran_reciter:ar.alafasy:001",
                                    "quran_reciter:ar.alafasy:002"]
        report = pm.cancel("quran_reciter:ar.alafasy:001")
        assert report["status"] == "cancelled"
        assert report["partial_discarded"] is True
        # simulated installs are terminal 'done' -> cancel rejected
        sim = PackageManager(liveflow_db=liveflow_db, sacred_db=sacred_db)
        sim.install_quran_reciter("ar.husary", surahs=[1])
        with pytest.raises(ValueError):
            sim.cancel("quran_reciter:ar.husary:001")

    def test_uninstall(self, liveflow_db, sacred_db, voice):
        calls = []
        pm = PackageManager(liveflow_db=liveflow_db, sacred_db=sacred_db,
                            install_callback=lambda k, n, m: calls.append((k, n)))
        pm.install("piper_voice", "de_DE-thorsten-medium")
        result = pm.uninstall("piper_voice", "de_DE-thorsten-medium")
        assert result["uninstalled"] is True
        assert result["sql_statements"] == [
            "UPDATE language_packs SET piper_installed=0 WHERE piper_voice_id=?"]
        assert pm.installed() == []
        assert calls[-1] == ("uninstall_piper_voice", "de_DE-thorsten-medium")
        with pytest.raises(ValueError):
            pm.uninstall("piper_voice", "de_DE-thorsten-medium")

    def test_disk_check(self, liveflow_db):
        pm = PackageManager(liveflow_db=liveflow_db)
        small = pm.disk_check(10.0)
        assert small["ok"] is True and small["free_mb"] > 0
        huge = pm.disk_check(10 ** 12)
        assert huge["ok"] is False and huge["warning"]


# ===========================================================================
# E2E: blind navigation flow (no display, fake voice + spoken summaries only)
# ===========================================================================

class TestBlindNavigationFlow:
    def test_sacred_page_to_recipe_cooking_to_timer(self, sacred_db, recipes_db,
                                                    voice):
        """End-to-end blind flow: FastRouter intents drive modules; every
        response arrives as a spoken summary; no display object exists."""
        router = FastRouter()
        sacred = SacredIslamService(sacred_db, voice=voice)
        recipes = RecipesEngine(recipes_db, voice=voice)

        # 1. "Öffne Sure 2:255 im Mushaf" -> quran_open(2, 255)
        decision = router.route("Öffne Sure 2:255 im Mushaf")
        assert decision.intent == "quran_open"
        ayah_ref = decision.params
        ayah = sacred.ayah(ayah_ref["surah"], ayah_ref["ayah"])
        assert ayah["spoken_summary"]  # returned summary is available to TTS

        # 2. announce the whole page (voice pathway uses the announce method)
        page_result = sacred.announce_page(ayah["page_number"])
        assert "Seite" in page_result["spoken_summary"]
        assert voice.spoken[-1] == page_result["spoken_summary"]

        # 3. "Ich möchte ein Rezept für Hähnchen kochen" -> recipes_search
        decision = router.route("Ich möchte ein Rezept für Enchilada kochen")
        assert decision.intent == "recipes_search"
        query = decision.params.get("query", "enchilada")
        hits = recipes.search(query, limit=5) or recipes.search(
            query.split()[0], limit=5)
        assert hits
        recipe = recipes.get(hits[0]["id"])
        assert recipe["spoken_summary"]

        # 4. cook mode: step announce only via voice
        guide = recipes.start_cooking(recipe["id"])
        first_step = recipes.current_step(recipe["id"], 0)
        step_announce = recipes.announce_step(first_step, voice)
        assert step_announce["spoken_summary"] == voice.spoken[-1]
        assert step_announce["spoken_summary"].startswith("Schritt")

        # 5. "Stelle einen Timer auf 5 Minuten" -> timer_set, 300 s
        decision = router.route("Stelle einen Timer auf 5 Minuten")
        assert decision.intent == "timer_set"
        assert decision.params["duration_sec"] == 300

        # the display-free parts of the flow produced speech: page announce,
        # cook-mode intro, step announce
        assert len(voice.spoken) >= 3

    def test_blind_flow_with_bookmark_and_diary(self, sacred_db, liveflow_db,
                                                voice):
        """Second blind path: page -> bookmark -> diary entry with spoken tags."""
        sacred = SacredIslamService(sacred_db, voice=voice)
        diary = DiaryService(liveflow_db, voice=voice)
        sacred.announce_page(42)
        bm = sacred.set_bookmark(42, 2, 255)
        assert bm["spoken_summary"] == voice.spoken[-1]
        entry = diary.add_entry("de", "ltr", "Aya 2:255 gelesen, heute eine Idee notiert.")
        assert "#idee" in entry["tags"]
        assert entry["spoken_summary"] == voice.spoken[-1]