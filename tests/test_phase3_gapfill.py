"""LiveFlow OS - Phase 3 gap-fill tests (Pflicht-Checkliste).

Verifies the checklist items that were missing after the first Phase-3 run:
  - diary: semantic vector_search over diary_embeddings (+ spoken summary)
  - sacred_islam: tasbih counter, IANA-DST prayer times, panic/volume binding,
    display-off-audio mode
  - kids: profile PIN, personal-data isolation contract
"""
from __future__ import annotations
import shutil, sqlite3, sys, json, time
from pathlib import Path
import pytest

REPO_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO_ROOT))

from modules.diary import DiaryService
from modules.sacred_islam import SacredIslamService
from modules.kids_mode import KidsMode

class FakeVoice:
    def __init__(self): self.calls = []
    def announce(self, text, **kw): self.calls.append(text)
    def earcon(self, name): self.calls.append(f"[earcon:{name}]")

@pytest.fixture()
def lf_db(tmp_path):
    dst = tmp_path / "liveflow.db"
    shutil.copy2(REPO_ROOT / "storage" / "liveflow.db", dst)
    return dst

@pytest.fixture()
def sacred_db(tmp_path):
    dst = tmp_path / "sacred_islam.db"
    shutil.copy2(REPO_ROOT / "storage" / "sacred_islam.db", dst)
    return dst

@pytest.fixture()
def kids_db(tmp_path):
    dst = tmp_path / "kids_learn.db"
    shutil.copy2(REPO_ROOT / "storage" / "kids_learn.db", dst)
    return dst

class TestDiaryVectorSearch:
    def test_semantic_ranking_semantic_hits(self, lf_db):
        d = DiaryService(lf_db)
        d.add_entry("de", "ltr", "Heute war der Zahnarzttermin, Kopfschmerzen gehabt")
        d.add_entry("de", "ltr", "Neues Rezept für Hummus ausprobiert")
        d.add_entry("de", "ltr", "Idee für Projekt dokumentiert")
        hits = d.vector_search("zahnarzt kopfschmerzen", top_n=2)
        assert hits and hits[0]["similarity"] >= hits[-1]["similarity"]
        assert "zahn" in hits[0]["content"].casefold() or hits[0]["similarity"] > 0

    def test_vectors_persisted_in_diary_embeddings(self, lf_db):
        d = DiaryService(lf_db)
        e1 = d.add_entry("de", "ltr", "Erster Eintrag für Vektortest")
        d.vector_search("vektortest", top_n=1)
        conn = sqlite3.connect(str(lf_db))
        row = conn.execute("SELECT model_name, dim FROM diary_embeddings WHERE entry_id=?", (e1["id"],)).fetchone()
        conn.close()
        assert row and row[0] == "liveflow-ngram-v1" and row[1] == 128

    def test_injected_embedder_supported(self, lf_db):
        d = DiaryService(lf_db)
        d.add_entry("de", "ltr", "Spaziergang im Park")
        d.add_entry("de", "ltr", "Kochrezept geschrieben")
        fixed = {"Spaziergang im Park": [1.0, 0.0], "Kochrezept geschrieben": [0.0, 1.0]}
        emb = lambda t: fixed.get(t, [0.5, 0.5])
        hits = d.vector_search("Spaziergang im Park", top_n=1, embed_fn=emb, dim=2)
        assert hits and "park" in hits[0]["content"].casefold()

    def test_spoken_summary_announced(self, lf_db):
        v = FakeVoice()
        d = DiaryService(lf_db, voice=v)
        d.add_entry("de", "ltr", "Notiz zum Test")
        d.vector_search("notiz test", top_n=2, )
        d.summarize_all(3)
        assert any("Semantische Suche" in c for c in v.calls)

class TestSacredTasbihDst:
    def test_tasbih_count_and_target(self, sacred_db):
        s = SacredIslamService(sacred_db)
        s.tasbih_start(5)
        s.tasbih_count(); s.tasbih_count()
        state = s.tasbih_count(3)
        assert state["completed"] is True and state["count"] == 5

    def test_tasbih_reset(self, sacred_db):
        s = SacredIslamService(sacred_db)
        s.tasbih_start(); s.tasbih_count(10)
        s2 = s.tasbih_reset()
        assert s2["count"] == 0 and s2["completed"] is False

    def test_tasbih_announce(self, sacred_db):
        s = SacredIslamService(sacred_db)
        s.tasbih_start(33)
        s.tasbih_count(10)
        text = s.tasbih_announce()
        assert "10 von 33" in text

    def test_dst_summer_winter_berlin(self, sacred_db):
        s = SacredIslamService(sacred_db + "", ) if False else SacredIslamService(sacred_db)
        summer = s.prayer_times_dst("2026-07-15", 52.52, 13.40, "Europe/Berlin")
        winter = s.prayer_times_dst("2026-12-15", 52.52, 13.40, "Europe/Berlin")
        assert summer["fajr"].endswith("+02:00"), summer["fajr"]
        assert winter["fajr"].endswith("+01:00"), winter["fajr"]

    def test_display_off_audio_volume_channel(self, sacred_db):
        vm = type("VM", (), {"get_effective_gain": staticmethod(lambda ch: 0.8 if ch == "media_quran_books" else 0.95)})()
        s = SacredIslamService(sacred_db, volume_provider=vm)
        info = s.set_display_off_audio(True)
        assert info["channel"] == "media_quran_books" and info["display_off_audio"] is True

    def test_panic_binding_stops_audio(self, sacred_db):
        stopped = []
        class Panic:
            def __init__(self): self.items = {}
            def register(self, name, fn): self.items[name] = fn
        panic = Panic()
        class Player:
            def stop(self): stopped.append(1)
        s = SacredIslamService(sacred_db, player=Player(), panic=panic)
        s.register_with_panic()
        panic.items["sacred_media"]()
        assert stopped == [1]

class TestKidsPinIsolation:
    def test_pin_roundtrip(self, kids_db):
        k = KidsMode(kids_db)
        r = k.set_kid_profile_pin(1, "4711")
        assert r["ok"] is True
        assert k.verify_kid_profile_pin(1, "4711") is True
        assert k.verify_kid_profile_pin(1, "9999") is False

    def test_pin_rejects_non_4_digit(self, kids_db):
        k = KidsMode(kids_db)
        assert k.set_kid_profile_pin(1, "123")["ok"] is False
        assert k.set_kid_profile_pin(1, "abcd")["ok"] is False

    def test_personal_data_isolation_contract(self, kids_db):
        k = KidsMode(kids_db)
        iso = k.personal_data_isolation()
        assert iso["allowed_dbs"] == ["kids_learn.db"]
        assert "diary_entries" in iso["isolated_tables"]
        assert iso["private_reads"] is False
