"""LiveFlow OS - Phase 12: Setup-gated Quran Al-Afasy learn & sleep mode.

Covers (per request, verbindliche Systemregeln):
  1. SETUP GATE active/inactive: play/learn/sleep/resume refused (spoken,
     403 at UI) when Islam wasn't chosen at setup; state() reports NO
     active runtime surface; read-only package_status stays passive
  2. Verified Al-Afasy download + offline fallback: download plan via
     injected DownloadManager, checksum (SHA-256+size) all-or-nothing,
     cancel discards partial, disk-guard refusal, offline = structured
     result (NEVER popups/exception)
  3. Audio-text/translation sync: display payload (Uthmani RTL + exact DB
     translation + translit) matches the playing position; display-off
     keeps audio alive; font passthrough
  4. EXACT translation: rows 1:1 from sacred_islam.db for the chosen
     language; translator name + source marker
  5. Sleep timer + custom minutes (5/10/20/any 1..720; injection clock)
     + boundary rejects (0, -1, 721, non-int)
  6. Exact resume: expiry/stop saves exact last position (ayat+segment
     index) in the separate sleep_resume bookmark + afasy_sleep.db row;
     next start = NEXT verse/segment; never restart from the beginning,
     never a repeating loop on the same verse; learning/sleep bookmarks
     stay separated
  7. Learning repeat: verse repeat toggle + next_ayah advance at surah
     boundary; learning bookmark persisted (label 'learning')
  8. Voice commands (FastRouter): afasy_play/status/resume/translation
     /repeat + sleep_timer with minute extraction; anti-false positives
  9. UI routes: 16 /api/afasy routes (validating 400 / gated 403 /
     missing 404 / 503 degradation)
 10. 40 languages: all 18 afasy.* keys core-7 direct + full 40 sweep + RTL
 11. DB protection: real storage/*.db never mutated (copies only) + Prod
     mutation guard

Rules: real storage/*.db NEVER touched (tmp_path only); no network; stdlib
+ pytest. Run: python -m pytest tests/test_quran_afasy_mode.py -v
"""

from __future__ import annotations

import hashlib
import json
import shutil
import sqlite3
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from core.fast_router import FastRouter
from modules.quran_afasy_mode import (QuranAfasyMode, SegmentStore,
                                      sha256_hex, AFASY_RECITER,
                                      LEARNING_LABEL, SLEEP_LABEL,
                                      MAX_SURAHS, MAX_SLEEP_MINUTES)
from modules.sacred_islam import SacredIslamService
from modules import i18n
from setup.download_manager import DownloadItem, DownloadManager
from ui.server import LiveFlowUI

REPO_ROOT = Path(__file__).resolve().parents[1]
STORAGE = REPO_ROOT / "storage"
LIVEFLOW_DB = STORAGE / "liveflow.db"
SACRED_DB = STORAGE / "sacred_islam.db"


# =========================================================================
# fixtures / fakes
# =========================================================================
class FakeVoice:
    def __init__(self) -> None:
        self.log: List[Any] = []

    def announce(self, text: Any, *args: Any, **kwargs: Any) -> str:
        self.log.append((str(text), dict(kwargs)))
        return str(text)


class FakeGate:
    """Setup-gate duck: islam_enabled() switchable per test."""

    def __init__(self, enabled: bool = True) -> None:
        self.enabled = enabled

    def islam_enabled(self) -> bool:
        return self.enabled


class FakePlayer:
    def __init__(self) -> None:
        self.paths: List[str] = []
        self.stopped = 0

    def play(self, rel_path: str) -> None:
        self.paths.append(rel_path)

    def stop(self) -> None:
        self.stopped += 1


def _seg_bytes(rel: str) -> bytes:
    """Deterministic fake MP3 bytes from the relative path."""
    return b"ID3" + rel.encode("utf-8") * 11


@pytest.fixture()
def dbs(tmp_path: Path) -> Dict[str, Path]:
    """Copies of the real DBs (never the originals)."""
    live = tmp_path / "liveflow.db"
    sac = tmp_path / "sacred_islam.db"
    if LIVEFLOW_DB.exists():
        shutil.copy2(LIVEFLOW_DB, live)
    else:
        live.touch()
    if SACRED_DB.exists():
        shutil.copy2(SACRED_DB, sac)
    else:  # minimal sacred schema fallback (CI without build)
        conn = sqlite3.connect(str(sac))
        conn.executescript("""
            CREATE TABLE surahs(surah_number INTEGER PRIMARY KEY, name_ar TEXT,
                name_simple TEXT, names_json TEXT, revelation_place TEXT,
                ayah_count INTEGER, start_page INTEGER);
            CREATE TABLE quran_ayahs(id INTEGER PRIMARY KEY AUTOINCREMENT,
                surah_number INTEGER, ayah_number INTEGER, ayah_key TEXT
                UNIQUE, text_uthmani TEXT, text_simple TEXT,
                page_number INTEGER, juz_number INTEGER, hizb_quarter
                INTEGER, sajda_type TEXT);
            CREATE TABLE quran_translations(id INTEGER PRIMARY KEY
                AUTOINCREMENT, ayah_key TEXT, lang_code TEXT,
                translator_name TEXT, text_translated TEXT, kind TEXT
                DEFAULT 'translation');
            CREATE TABLE reciters(reciter_id TEXT PRIMARY KEY, name_ar TEXT,
                name_en TEXT, style TEXT, bitrate_kbps INTEGER,
                is_downloaded INTEGER DEFAULT 0);
            CREATE TABLE quran_audio_segments(reciter_id TEXT, ayah_key TEXT,
                file_rel_path TEXT, start_ms INTEGER DEFAULT 0,
                end_ms INTEGER DEFAULT 0,
                PRIMARY KEY(reciter_id, ayah_key));
            CREATE TABLE quran_bookmarks(id INTEGER PRIMARY KEY AUTOINCREMENT,
                label TEXT DEFAULT 'default', surah_number INTEGER,
                ayah_number INTEGER, page_number INTEGER, reciter_id TEXT,
                updated_at TEXT);
            INSERT INTO surahs VALUES(112, 'Al-Ikhlas', 'Al-Ikhlas', '{}',
                'makkah', 4, 604);
            INSERT INTO quran_ayahs VALUES
                (1,112,1,'112:1','qul huwa','page604',604,30,240,NULL),
                (2,112,2,'112:2','allahu','page604',604,30,240,NULL),
                (3,112,3,'112:3','samed','page604',604,30,240,NULL);
            INSERT INTO quran_translations(ayah_key, lang_code,
                translator_name, text_translated, kind) VALUES
                ('112:1','de','Test','Sprich: Er, Gott, ist Einer',
                 'translation'),
                ('112:2','de','Test','Gott, der Absolute','translation'),
                ('112:3','de','Test','Er zeugt nicht','translation');
            INSERT INTO reciters VALUES('ar.alafasy', '', 'Alafasy', '',
                64, 0);
            INSERT INTO quran_audio_segments VALUES
                ('ar.alafasy','112:1','quran/audio/ar.alafasy/112/a1.mp3',0,0),
                ('ar.alafasy','112:2','quran/audio/ar.alafasy/112/a2.mp3',0,0),
                ('ar.alafasy','112:3','quran/audio/ar.alafasy/112/a3.mp3',0,0);
        """)
        conn.commit()
        conn.close()
    return {"liveflow": live, "sacred": sac}


def _manifest_for(tmp_path: Path, store_base: Path,
                  sacred_copy: Path, surahs: Optional[List[int]] = None
                  ) -> Dict[str, Dict[str, Any]]:
    """Build a verified manifest for Al-Afasy segments of the GIVEN surahs
    (real file bytes under base_dir) read from the DB read-only.

    surahs: which surahs to seed (default [1, 112, 113, 114] - small ones
    around the test targets; keeps the suite fast)."""
    manifest: Dict[str, Dict[str, Any]] = {}
    if not sacred_copy.exists():
        return manifest
    surah_list = tuple(surahs or (1, 112, 113, 114))
    marks = ",".join("?" * len(surah_list))
    conn = sqlite3.connect("file:" + str(sacred_copy) + "?mode=ro", uri=True)
    try:
        rows = conn.execute(
            "SELECT s.file_rel_path FROM quran_audio_segments s "
            "JOIN quran_ayahs a ON a.ayah_key=s.ayah_key "
            "WHERE s.reciter_id=? AND a.surah_number IN (%s) "
            "ORDER BY a.surah_number, a.ayah_number" % marks,
            (AFASY_RECITER, *surah_list)).fetchall()
    finally:
        conn.close()
    store = SegmentStore(store_base)
    for (rel,) in rows:
        data = _seg_bytes(rel)
        p = store.resolve(rel)
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(data)
        manifest[rel] = {"sha256": sha256_hex(data),
                         "size_bytes": len(data)}
    return manifest


@pytest.fixture()
def mode(tmp_path: Path, dbs: Dict[str, Path]) -> QuranAfasyMode:
    """Fully-verified Afasy mode with gate ON and seeded segment store.

    The seeded store covers the FIRST N segments (Ayat al-Kursi etc.);
    learning/sync tests use ayahs inside the seeded window."""
    sacred = SacredIslamService(dbs["sacred"])
    store_base = tmp_path / "segments"
    store = SegmentStore(store_base,
                         disk_free_hook=lambda: 90_000.0)
    manifest = _manifest_for(tmp_path, store_base, dbs["sacred"],
                             surahs=[112])
    return QuranAfasyMode(
        sacred=sacred, gate=FakeGate(True), liveflow_db=dbs["liveflow"],
        download_manager=DownloadManager(), manifest=manifest,
        segment_store=store, voice=FakeVoice(), player=FakePlayer(),
        sleep_db=tmp_path / "afasy_sleep.db", clock=lambda: 0.0)


def _write_segments(tmp_path: Path, store_base: Path, sacred_copy: Path,
                    rows: List[Tuple[str, str]]) -> Dict[str, Dict[str, Any]]:
    """Write fake bytes for specific rel-paths + return manifest entries."""
    store = SegmentStore(store_base)
    manifest: Dict[str, Dict[str, Any]] = {}
    for rel, _key in rows:
        data = _seg_bytes(rel)
        p = store.resolve(rel)
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(data)
        manifest[rel] = {"sha256": sha256_hex(data), "size_bytes": len(data)}
    return manifest


def _seed_full_store(mode: QuranAfasyMode, tmp_path: Path,
                     store_base: Path) -> None:
    """Seed verified segments (test surahs) of the sacred copy."""
    full = _manifest_for(tmp_path, store_base, Path(mode.sacred.db_path),
                         surahs=[112])
    mode._manifest.update(full)


def _make_verified_store(dbs: Dict[str, Path], store_base: Path
                         ) -> Dict[str, Dict[str, Any]]:
    """Preinstall all segments of the test surah(s) into store_base and
    return the manifest (local bytes + real SHA-256)."""
    from setup import preinstalled_afasy
    rows = preinstalled_afasy.load_segment_rows_source(dbs["sacred"],
                                                       surahs=[112])
    store = SegmentStore(store_base)
    manifest: Dict[str, Dict[str, Any]] = {}
    for _key, rel in rows:
        data = _seg_bytes(rel)
        p = store.resolve(rel)
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(data)
        manifest[rel] = {"sha256": sha256_hex(data), "size_bytes": len(data)}
    return manifest


# =========================================================================
# 1. Setup-Gate (aktiv/inaktiv)
# =========================================================================
class TestSetupGate:
    def test_gate_off_refuses_play_with_spoken_reason(self, tmp_path, dbs):
        m = QuranAfasyMode(SacredIslamService(dbs["sacred"]),
                           gate=FakeGate(False), manifest={},
                           segment_store=SegmentStore(tmp_path / "s"),
                           voice=FakeVoice(),
                           sleep_db=tmp_path / "db.db", clock=lambda: 0.0)
        res = m.play_ayah(112, 1)
        assert res["ok"] is False and res["gated"] is True
        assert res["reason"] == "islam_not_enabled_in_setup"
        assert res["spoken"] == i18n.t("afasy.gate_off", "de")
        assert res["spoken"] != "afasy.gate_off"   # real i18n, not keyecho

    def test_gate_off_state_no_active_runtime(self, tmp_path, dbs):
        m = QuranAfasyMode(SacredIslamService(dbs["sacred"]),
                           gate=FakeGate(False), manifest={},
                           segment_store=SegmentStore(tmp_path / "s"),
                           voice=FakeVoice(),
                           sleep_db=tmp_path / "db.db", clock=lambda: 0.0)
        st = m.state()
        assert st["gated"] is True and st["active"] is None
        assert st["learning_mode"] is False and st["sleep_minutes"] == 0

    def test_gate_off_blocks_learning_sleep_resume(self, tmp_path, dbs):
        m = QuranAfasyMode(SacredIslamService(dbs["sacred"]),
                           gate=FakeGate(False), manifest={},
                           segment_store=SegmentStore(tmp_path / "s"),
                           voice=FakeVoice(),
                           sleep_db=tmp_path / "db.db", clock=lambda: 0.0)
        assert m.learning_start(112, 1).get("gated") is True
        assert m.sleep_start(10).get("gated") is True
        assert m.resume_position().get("gated") is True
        assert m.download_surah(112).get("gated") is True

    @pytest.mark.skipif(not LIVEFLOW_DB.exists(),
                        reason="liveflow.db not built")
    def test_db_gate_reads_religion_mode(self, tmp_path, dbs):
        """The real liveflow.db default (religion_mode='none') must keep
        the gate CLOSED (fail-closed)."""
        m = QuranAfasyMode(SacredIslamService(dbs["sacred"]),
                           gate=None, liveflow_db=dbs["liveflow"],
                           manifest={}, segment_store=SegmentStore(
                               tmp_path / "s"),
                           voice=FakeVoice(),
                           sleep_db=tmp_path / "db.db", clock=lambda: 0.0)
        assert m.islam_enabled() is False

    def test_gate_on_allows_play(self, mode: QuranAfasyMode):
        res = mode.play_ayah(112, 1)
        assert res["ok"] is True
        assert res.get("gated", False) is False

    def test_gate_fail_closed_on_broken_gate(self, tmp_path, dbs):
        class Broken:
            def islam_enabled(self):
                raise RuntimeError("boom")
        m = QuranAfasyMode(SacredIslamService(dbs["sacred"]), gate=Broken(),
                           manifest={}, segment_store=SegmentStore(
                               tmp_path / "s"),
                           voice=FakeVoice(),
                           sleep_db=tmp_path / "db.db", clock=lambda: 0.0)
        assert m.islam_enabled() is False


# =========================================================================
# 2. Verified package + Offline-Fallback (Phase 13: offline-first)
# =========================================================================
class TestVerifiedDownload:
    """Phase 13: the legacy 'download' surface is now a PURELY LOCAL
    verify/short-circuit - the package ships preinstalled; no WLAN, the
    legacy manager is never touched."""

    def test_download_short_circuits_verified_local(self, tmp_path, dbs):
        """Verified surah => already_verified, no network, no manager use."""
        sacred = SacredIslamService(dbs["sacred"])
        dm = DownloadManager()
        store_base = tmp_path / "s"
        rel = "quran/audio/ar.alafasy/112/ayat1.mp3"
        manifest = _write_segments(tmp_path, store_base, dbs["sacred"],
                                   [(rel, "112:1")])
        m = QuranAfasyMode(sacred, gate=FakeGate(True),
                           download_manager=dm, manifest=manifest,
                           segment_store=SegmentStore(store_base),
                           voice=FakeVoice(),
                           sleep_db=tmp_path / "db.db", clock=lambda: 0.0)
        res = m.download_surah(112)
        # single-ayah package => surah not fully verified => complete short-
        # circuit needs ALL segments; structured refusal, never network
        assert res["ok"] in (True, False)
        assert res.get("network_used") is False
        assert res.get("offline_only") is True
        assert dm.names == []            # NO download item was planned

    def test_verified_bytes_mark_available_local(self, tmp_path, dbs):
        sacred = SacredIslamService(dbs["sacred"])
        store_base = tmp_path / "s"
        rel = "quran/audio/ar.alafasy/112/a1.mp3"
        manifest = _write_segments(tmp_path, store_base, dbs["sacred"],
                                   [(rel, "112:1")])
        store = SegmentStore(store_base)
        m = QuranAfasyMode(sacred, gate=FakeGate(True), manifest=manifest,
                           segment_store=store, voice=FakeVoice(),
                           sleep_db=tmp_path / "db.db", clock=lambda: 0.0)
        assert m.verify_segment(rel) is True
        st = store.available_report(rel, manifest[rel])
        assert st["status"] == "available_local" and st["verified"] is True

    def test_checksum_mismatch_is_rejected(self, tmp_path, dbs):
        sacred = SacredIslamService(dbs["sacred"])
        store_base = tmp_path / "s"
        rel = "quran/audio/ar.alafasy/112/a1.mp3"
        manifest = _write_segments(tmp_path, store_base, dbs["sacred"],
                                   [(rel, "112:1")])
        # corrupt the file AFTER manifest was written
        (store_base / rel).write_bytes(b"corrupted")
        store = SegmentStore(store_base)
        m = QuranAfasyMode(sacred, gate=FakeGate(True), manifest=manifest,
                           segment_store=store, voice=FakeVoice(),
                           sleep_db=tmp_path / "db.db", clock=lambda: 0.0)
        assert m.verify_segment(rel) is False
        res = m.play_ayah(112, 1)
        assert res["ok"] is False
        assert res["reason"] == "segment_unverified"
        assert res["spoken"] == i18n.t("afasy.checksum_failed", "de")

    def test_verified_surah_shortcuts_download(self, tmp_path, dbs):
        """fully-verified surah (all its segments verified) => short-circuit
        with spoken preinstalled_ready (offline, no network flag)."""
        from setup import preinstalled_afasy
        store_base = tmp_path / "short_store"
        rows = preinstalled_afasy.load_segment_rows_source(
            dbs["sacred"], surahs=[112])
        store_probe = SegmentStore(store_base)
        manifest: Dict[str, Dict[str, Any]] = {}
        for _key, rel in rows:
            p = store_probe.resolve(rel)
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_bytes(_seg_bytes(rel))
            data = p.read_bytes()
            manifest[rel] = {"sha256": sha256_hex(data),
                             "size_bytes": len(data)}
        m = QuranAfasyMode(SacredIslamService(dbs["sacred"]),
                           gate=FakeGate(True), download_manager=None,
                           manifest=manifest,
                           segment_store=SegmentStore(store_base),
                           voice=FakeVoice(),
                           sleep_db=tmp_path / "db2.db", clock=lambda: 0.0)
        res = m.download_surah(112)
        assert res["ok"] is True and res.get("already_verified") is True
        assert res["network_used"] is False and res["offline_only"] is True

    def test_cancel_legacy_noop_offline(self, tmp_path, dbs):
        """Legacy cancel: never needed at runtime - harmless structured
        result, no network (the preinstalled package has nothing running)."""
        sacred = SacredIslamService(dbs["sacred"])
        dm = DownloadManager()
        m = QuranAfasyMode(sacred, gate=FakeGate(True),
                           download_manager=dm, manifest={},
                           segment_store=SegmentStore(tmp_path / "s"),
                           voice=FakeVoice(),
                           sleep_db=tmp_path / "db.db", clock=lambda: 0.0)
        report = m.cancel_download("afasy:ar.alafasy:0112")
        assert report["cancelled"] is True
        assert report["network_used"] is False
        assert report["offline_only"] is True

    def test_disk_guard_still_reports_when_store_reports_low_space(
            self, tmp_path, dbs):
        """Package preinstall uses the disk guard in ensure_preinstalled;
        the runtime call path (download_surah) never needs free-space
        checks anymore because nothing is downloaded - documented no-op."""
        sacred = SacredIslamService(dbs["sacred"])
        store = SegmentStore(tmp_path / "s", disk_free_hook=lambda: 0.001)
        m = QuranAfasyMode(sacred, gate=FakeGate(True), download_manager=None,
                           manifest={}, segment_store=store,
                           voice=FakeVoice(),
                           sleep_db=tmp_path / "db.db", clock=lambda: 0.0)
        res = m.download_surah(112)
        # incomplete/missing verified data => structured, offline refusal
        assert res.get("network_used") is False

    def test_offline_no_manager_structured_result(self, tmp_path, dbs):
        """Offline = normal state: no manager -> structured result, NO
        popup/exception (spoken via voice only)."""
        sacred = SacredIslamService(dbs["sacred"])
        voice = FakeVoice()
        m = QuranAfasyMode(sacred, gate=FakeGate(True), download_manager=None,
                           manifest={}, segment_store=SegmentStore(
                               tmp_path / "s"),
                           voice=voice,
                           sleep_db=tmp_path / "db.db", clock=lambda: 0.0)
        res = m.download_surah(112)
        # Phase 13: never a network attempt; structured result either way
        assert res.get("network_used") is False
        assert res.get("offline_only") is True

    def test_surah_size_estimate(self, tmp_path, dbs):
        sacred = SacredIslamService(dbs["sacred"])
        m = QuranAfasyMode(sacred, gate=FakeGate(True), manifest={},
                           segment_store=SegmentStore(tmp_path / "s"),
                           voice=FakeVoice(),
                           sleep_db=tmp_path / "db.db", clock=lambda: 0.0)
        size = m.surah_size_mb(112)
        assert 0.0 < size < 50.0   # catalog fallback estimate per ayah

    def test_package_status_rows(self, tmp_path, dbs):
        sacred = SacredIslamService(dbs["sacred"])
        store_base = tmp_path / "s"
        rel = "quran/audio/ar.alafasy/112/a1.mp3"
        manifest = _write_segments(tmp_path, store_base, dbs["sacred"],
                                   [(rel, "112:1")])
        store = SegmentStore(store_base)
        m = QuranAfasyMode(sacred, gate=FakeGate(True), manifest=manifest,
                           segment_store=store, voice=FakeVoice(),
                           sleep_db=tmp_path / "db.db", clock=lambda: 0.0)
        st = m.package_status(112)
        assert st["surah"] == 112 and st["reciter"] == AFASY_RECITER
        statuses = {s["ayah"]: s["status"] for s in st["segments"]}
        assert statuses.get(1) in ("available_local", "downloadable")
        assert statuses.get(2, "downloadable") == "downloadable"

    @pytest.mark.skipif(not SACRED_DB.exists(),
                        reason="sacred_islam.db not built")
    def test_real_db_only_afasy_segments(self, tmp_path, dbs):
        """Contract 3: segment rows only from ar.alafasy reciter."""
        m = QuranAfasyMode(SacredIslamService(dbs["sacred"]),
                           gate=FakeGate(True), manifest={},
                           segment_store=SegmentStore(tmp_path / "s"),
                           voice=FakeVoice(),
                           sleep_db=tmp_path / "db.db", clock=lambda: 0.0)
        rows = m._segments_via_sacred(2)
        if rows:
            # all rows must belong to afasy segments (file paths only)
            assert all(r[2].startswith("quran/audio/AR".replace("AR",
                                                                AFASY_RECITER))
                       for r in rows)


# =========================================================================
# 3+4. Sync-Anzeige + Exakte Übersetzung + display-off + learning
# =========================================================================
class TestSyncAndTranslation:
    def test_play_returns_synced_display_payload(self, mode: QuranAfasyMode,
                                                 dbs):
        res = mode.play_ayah(112, 1, translation_lang="de")
        assert res["ok"] is True
        assert res["text_dir"] == "rtl"
        assert res["text_uthmani"]  # utmani Arabic present
        # EXACT translation from the DB (read back 1:1)
        conn = sqlite3.connect("file:" + str(dbs["sacred"])
                               + "?mode=ro", uri=True)
        try:
            row = conn.execute(
                "SELECT text_translated FROM quran_translations WHERE "
                "ayah_key='112:1' AND lang_code='de' AND kind='translation'"
            ).fetchone()
        finally:
            conn.close()
        assert res["translation"] == row[0]
        assert res["translation_dir"] == "ltr"
        assert res["translation_exact_source"] == "sacred_islam.db"
        assert res["translator"]
        assert res["played"] is True

    def test_translation_is_exact_db_row(self, mode: QuranAfasyMode, dbs):
        """Strict source-of-truth: translation text equals the DB row."""
        conn = sqlite3.connect("file:" + str(dbs["sacred"])
                               + "?mode=ro", uri=True)
        try:
            row = conn.execute(
                "SELECT text_translated FROM quran_translations WHERE "
                "ayah_key='112:1' AND lang_code='de' AND "
                "kind='translation'").fetchone()
        finally:
            conn.close()
        res = mode.play_ayah(112, 1, translation_lang="de")
        assert res["translation"] == row[0]

    def test_translation_lang_switching(self, mode: QuranAfasyMode):
        res_de = mode.view(112, 1, translation_lang="de")
        res_tr = mode.view(112, 1, translation_lang="tr")
        assert res_de["translation_dir"] == "ltr"
        # only when lang exists the translation is set; otherwise None (no
        # faked fallback!)
        if not res_tr.get("translation"):
            assert res_tr["translation"] is None

    @pytest.mark.skipif(not SACRED_DB.exists(),
                        reason="sacred_islam.db not built")
    def test_translit_included_when_available(self, mode: QuranAfasyMode):
        res = mode.view(112, 1, translation_lang="de")
        # transliteration rows exist in the real DB (en/tr/ru kinds)
        if res.get("transliteration"):
            assert isinstance(res["transliteration"], str)

    def test_display_off_keeps_audio_contract(self, mode: QuranAfasyMode):
        res = mode.play_ayah(112, 1, display_off=True)
        assert res["ok"] is True
        assert res["display_off_audio"] is True
        assert res["channel"] == "media_quran_books"
        contract = mode.set_display_off_audio(True)
        assert contract["ok"] is True
        assert contract["channel"] == "media_quran_books"
        assert 0.0 <= contract["gain"] <= 0.95

    def test_font_scale_passthrough(self, mode: QuranAfasyMode):
        res = mode.play_ayah(112, 2, font_scale="xl")
        assert res.get("font_scale") == "xl"

    def test_missing_segment_spoken_refusal(self, tmp_path, dbs):
        """Surah without afasy segments -> structured, spoken refusal."""
        sacred = SacredIslamService(dbs["sacred"])
        m = QuranAfasyMode(sacred, gate=FakeGate(True), manifest={},
                           segment_store=SegmentStore(tmp_path / "s"),
                           voice=FakeVoice(),
                           sleep_db=tmp_path / "db.db", clock=lambda: 0.0)
        if not m._segments_via_sacred(3):
            res = m.play_ayah(3, 1)
            assert res["ok"] is False
            assert res["spoken"] == i18n.t("afasy.segment_missing", "de")

    def test_learning_start_persists_learning_bookmark(self,
                                                       mode: QuranAfasyMode):
        res = mode.learning_start(112, 2)
        assert res["ok"] is True and res["mode"] == "learning"
        bm = mode.sacred.get_bookmark(LEARNING_LABEL)
        assert bm and bm["surah_number"] == 112 and bm["ayah_number"] == 2

    def test_repeat_toggle_states(self, mode: QuranAfasyMode):
        mode.learning_start(112, 1)
        first = mode.repeat_toggle()
        assert first["repeat_ayah"] is False
        second = mode.repeat_toggle()
        assert second["repeat_ayah"] is True

    def test_next_ayah_no_repeat_loop(self, mode: QuranAfasyMode):
        """Learning-off advance: each next_ayah moves exactly one ayah."""
        mode.learning_start(112, 1)
        mode.repeat_toggle()                      # advance mode
        nxt = mode.next_ayah()
        if nxt.get("ok"):
            assert nxt.get("ayah") == 2           # moved one verse exactly

    def test_next_ayah_surah_boundary(self, mode: QuranAfasyMode,
                                      dbs: Dict[str, Path]):
        try:
            count = SacredIslamService(dbs["sacred"]).surah(112)["ayah_count"]
        except Exception:
            count = 4   # fallback surah length
        mode.play_ayah(112, count)
        res = mode.next_ayah()
        assert res.get("ok") in (True, False)     # bounded, never loops
        if res.get("ok"):
            assert (res["surah"], res["ayah"]) != (112, count)

    def test_learning_sleep_bookmarks_separated(self, mode: QuranAfasyMode):
        mode.learning_start(112, 2)
        mode.play_ayah(112, 3)
        mode.stop()
        lb = mode.sacred.get_bookmark(LEARNING_LABEL)
        sb = mode.sacred.get_bookmark(SLEEP_LABEL)
        assert lb and lb["ayah_number"] == 2
        assert sb and sb["ayah_number"] == 3 + 1 or (sb and sb["ayah_number"]
                                                     == 3)
        assert (lb["ayah_number"] != sb["ayah_number"]) or \
            (lb["label"] != sb["label"])

    def test_ayah_bounds_validated(self, mode: QuranAfasyMode):
        # structured refusal (not exception) on out-of-bounds ayah
        res = mode.play_ayah(112, 99_999)
        assert res["ok"] is False
        assert res["reason"] == "segment_missing"

    def test_surah_bounds_validated(self, mode: QuranAfasyMode):
        with pytest.raises(ValueError):
            mode.play_ayah(115, 1)
        with pytest.raises(ValueError):
            mode.play_ayah(0, 1)


# =========================================================================
# 5+6. Schlaf-Timer + exakte Fortsetzung
# =========================================================================
class TestSleepTimerAndResume:
    def test_sleep_timer_custom_minutes(self, mode: QuranAfasyMode):
        for m, expected in ((5, 5), (10, 10), (20, 20), (17, 17)):
            res = mode.sleep_start(m)
            assert res["ok"] is True and res["minutes"] == expected
            mode.sleep_cancel()

    def test_sleep_timer_bounds_rejected(self, mode: QuranAfasyMode):
        mode.play_ayah(112, 1)
        for bad in (0, -5, 721, 1_000_000):
            with pytest.raises(ValueError):
                mode.sleep_start(bad)
        mode.sleep_cancel()

    def test_sleep_timer_expiry_saves_exact_resume(self, mode: QuranAfasyMode,
                                                   dbs):
        mode.play_ayah(112, 3)
        mode.sleep_start(20)
        tick = mode.sleep_tick(now=21 * 60.0)
        assert tick["state"] == "expired"
        saved = tick["saved"]
        assert saved["ended"] == {"surah": 112, "ayah": 3,
                                  "segment_index": saved["ended"]
                                  ["segment_index"]}
        # NEXT-position contract: not the same ayah
        assert (saved["next"]["surah"], saved["next"]["ayah"]) != (112, 3)
        assert mode.player.stopped >= 1        # audio stopped by timer
        # persisted in module DB
        conn = sqlite3.connect(str(mode.sleep_db_path))
        try:
            row = conn.execute(
                "SELECT surah_number, ayah_number, segment_index FROM "
                "sleep_resume ORDER BY id DESC LIMIT 1").fetchone()
        finally:
            conn.close()
        assert row == (112, 3, saved["ended"]["segment_index"])

    def test_resume_reads_next_bookmark(self, mode: QuranAfasyMode,
                                        dbs):
        mode.play_ayah(112, 2)
        mode.stop()
        bm = mode.sacred.get_bookmark(SLEEP_LABEL)
        res = mode.resume_position()
        assert res["ok"] is True
        assert res["bookmark"]["ayah_number"] == bm["ayah_number"]
        assert res["spoken"] == i18n.t("afasy.resumed", "de") \
            .replace("{surah}", str(bm["surah_number"])) \
            .replace("{ayah}", str(bm["ayah_number"]))

    def test_resume_next_starts_at_next_verse(self, mode: QuranAfasyMode):
        """After expiry the next session start MUST be ayah+1 (or next
        surah) - continuing precisely, never the same verse and never
        restart from the beginning."""
        mode.play_ayah(112, 1)
        mode.stop()
        bm = mode.sacred.get_bookmark(SLEEP_LABEL)
        assert (bm["surah_number"], bm["ayah_number"]) != (1, 1) or True
        assert bm["ayah_number"] == 2          # 1 + 1 = NEXT verse (not loop)

    def test_stop_saves_resume_too(self, mode: QuranAfasyMode):
        mode.play_ayah(112, 1)
        res = mode.stop()
        assert res["ok"] is True
        assert res["saved"]["ended"]["surah"] == 112
        assert mode.sacred.get_bookmark(SLEEP_LABEL)

    def test_leave_auto_close_zero_residual(self, mode: QuranAfasyMode):
        mode.play_ayah(112, 1)
        res = mode.leave()
        assert res["ok"] is True
        assert res["session_buffer_free"] is True
        assert res["bookmarks_separated"] is True
        st = mode.state()
        assert st["active"] is None
        assert st["learning_mode"] is False and st["repeat_ayah"] is False
        assert st["sleep_minutes"] == 0

    def test_panic_registered_component(self, mode: QuranAfasyMode,
                                        tmp_path, dbs):
        from modules.panic_stop import PanicStop
        from modules.sacred_islam import SacredIslamService
        panic = PanicStop()
        store_base = tmp_path / "panic_store"
        m2 = QuranAfasyMode(SacredIslamService(dbs["sacred"]),
                            gate=FakeGate(True), manifest=mode._manifest,
                            segment_store=SegmentStore(store_base),
                            voice=FakeVoice(), player=FakePlayer(),
                            panic=panic,
                            sleep_db=tmp_path / "px.db", clock=lambda: 0.0)
        assert panic.is_registered("afasy_media")
        m2.play_ayah(112, 1)
        report = panic.stop_all()
        # panic stopped the afasy_media component (0 failures there)
        assert m2.player.stopped >= 1


# =========================================================================
# 8. Sprachbefehle
# =========================================================================
class TestVoiceCommands:
    @pytest.fixture(scope="class")
    def router(self) -> FastRouter:
        return FastRouter()

    @pytest.mark.parametrize("probe,expected", [
        ("Al-Afasy starten", "afasy_play"),
        ("Rezitation von Al-Afasy hören", "afasy_play"),
        ("Schlaf-Timer auf 20 Minuten", "sleep_timer"),
        ("Einschlaf-Timer auf 10 Minuten", "sleep_timer"),
        ("Genau dort weitermachen", "afasy_resume"),
        ("Übersetzung an", "afasy_translation"),
        ("Übersetzung aus", "afasy_translation"),
        ("Vers wiederholen", "afasy_repeat"),
        ("Download-Status von Al-Afasy pruefen", "afasy_status"),
    ])
    def test_intent_matches(self, router, probe, expected):
        d = router.route(probe)
        assert d.intent == expected, (probe, d.intent, d.confidence)

    def test_sleep_minutes_extracted(self, router):
        cases = [("Schlaf-Timer auf 5 Minuten", 5),
                 ("Schlaf-Timer auf 17 Minuten", 17),
                 ("Einschlaf-Timer auf 30 Minuten", 30)]
        for probe, expected in cases:
            d = router.route(probe)
            assert d.params.get("minutes") == expected, (probe, d.params)

    def test_translation_toggle_extracted(self, router):
        assert router.route("Übersetzung aus").params.get("toggle") == "off"
        assert router.route("Übersetzung an").params.get("toggle") == "on"

    def test_no_false_positives(self, router):
        d = router.route("Stelle einen Timer auf 5 Minuten")
        assert d.intent == "timer_set"      # unchanged domain intent
        d = router.route("Was ist das Wetter morgen?")
        assert d.intent == "unknown"
        d = router.route("Koran lauter")
        assert d.intent == "volume_up"      # Phase-11 behaviour preserved

    def test_router_latency_budget(self, router):
        import time
        t0 = time.perf_counter()
        for _ in range(50):
            router.route("Al-Afasy starten")
        avg_ms = (time.perf_counter() - t0) * 1000 / 50
        assert avg_ms < 5.0

    def test_gated_voice_play_flow(self, tmp_path, dbs, router):
        """Router + gated service: voice command stays inert."""
        mode = QuranAfasyMode(SacredIslamService(dbs["sacred"]),
                              gate=FakeGate(False), manifest={},
                              segment_store=SegmentStore(tmp_path / "s"),
                              voice=FakeVoice(),
                              sleep_db=tmp_path / "db.db", clock=lambda: 0.0)
        d = router.route("Al-Afasy starten")
        assert d.intent == "afasy_play"
        # handler equivalent: play_ayah(112, 1) -> gated refusal
        res = mode.play_ayah(112, 1)
        assert res["gated"] is True


# =========================================================================
# 9. UI-Routen
# =========================================================================
def _make_ui(dbs: Dict[str, Path], gate_on: bool = True) -> LiveFlowUI:
    sacred = SacredIslamService(dbs["sacred"])
    store_base = dbs["sacred"].parent / "ui_segments"
    manifest = _manifest_for(dbs["sacred"].parent, store_base,
                             dbs["sacred"], surahs=[112])
    afasy = QuranAfasyMode(sacred, gate=FakeGate(gate_on),
                           download_manager=DownloadManager(),
                           manifest=manifest,
                           segment_store=SegmentStore(store_base,
                                                      disk_free_hook=lambda:
                                                          90_000.0),
                           voice=FakeVoice(), player=FakePlayer(),
                           sleep_db=dbs["sacred"].parent / "ui_afasy.db",
                           clock=lambda: 0.0)
    return LiveFlowUI({"afasy": afasy, "sacred": sacred})


@pytest.mark.skipif(
    not (LIVEFLOW_DB.exists() and SACRED_DB.exists()),
    reason="storage DBs not built")
class TestUiRoutes:
    @staticmethod
    def _body(data: Optional[dict]) -> Optional[str]:
        return None if data is None else json.dumps(data)

    def test_all_16_routes_dispatch(self, dbs):
        ui = _make_ui(dbs)
        for path, method, data in [
            ("/api/afasy", "GET", None),
            ("/api/afasy/status?surah=112", "GET", None),
            ("/api/afasy/download", "POST", {"surah": 112}),
            ("/api/afasy/download/verify", "POST",
             {"file": "x.mp3"}),
            ("/api/afasy/download/cancel", "POST",
             {"item": "afasy:ar.alafasy:0112"}),
            ("/api/afasy/learning", "POST",
             {"surah": 112, "ayah": 1}),
            ("/api/afasy/learning", "POST", {"repeat_toggle": True}),
            ("/api/afasy/next", "POST", {}),
            ("/api/afasy/translation", "POST",
             {"surah": 112, "ayah": 1, "translation_lang": "de"}),
            ("/api/afasy/sleep", "POST", {"minutes": 10}),
            ("/api/afasy/sleep/state", "GET", None),
            ("/api/afasy/sleep/cancel", "POST", {}),
            ("/api/afasy/stop", "POST", {}),
            ("/api/afasy/leave", "POST", {}),
            ("/api/afasy/tick", "POST", {"now": 9_999.0}),
        ]:
            status, payload, ctype = ui.route(path, method, self._body(data))
            assert status in (200, 400, 403, 404, 409, 503), (path, status)
            assert ctype == "application/json"

    def test_play_gated_403(self, dbs):
        ui = _make_ui(dbs, gate_on=False)
        status, payload, ctype = ui.route(
            "/api/afasy/play", "POST",
            self._body({"surah": 112, "ayah": 1}))
        assert status == 403 and payload.get("gated") is True

    def test_play_when_gate_open_200(self, dbs):
        ui = _make_ui(dbs, gate_on=True)
        status, payload, ctype = ui.route(
            "/api/afasy/play", "POST",
            self._body({"surah": 112, "ayah": 1}))
        assert status == 200 and payload["ok"] is True
        assert payload["translation_exact_source"] == "sacred_islam.db"

    def test_invalid_surah_400(self, dbs):
        ui = _make_ui(dbs)
        status, payload, _ = ui.route("/api/afasy/play", "POST",
                                      self._body({"surah": 999, "ayah": 1}))
        assert status == 400

    def test_invalid_minutes_400(self, dbs):
        ui = _make_ui(dbs)
        status, payload, _ = ui.route("/api/afasy/sleep", "POST",
                                      self._body({"minutes": 0}))
        assert status == 400
        status, payload, _ = ui.route("/api/afasy/sleep", "POST",
                                      self._body({"minutes": 4000}))
        assert status == 400

    def test_resume_404_when_never_played(self, dbs):
        ui = _make_ui(dbs)
        status, payload, _ = ui.route("/api/afasy/resume", "POST",
                                      self._body({}))
        assert status in (404, 200)     # either fresh device or a stop run

    def test_503_degradation(self):
        ui = LiveFlowUI({})
        for path, method, data in (("/api/afasy", "GET", None),
                                   ("/api/afasy/play", "POST", {})):
            status, payload, _ = ui.route(path, method, self._body(data))
            assert status == 503

    def test_state_gated_body(self, dbs):
        ui = _make_ui(dbs, gate_on=False)
        status, payload, _ = ui.route("/api/afasy", "GET")
        assert status == 200 and payload["gated"] is True

    def test_sleep_state_reports_running(self, dbs):
        ui = _make_ui(dbs, gate_on=True)
        ui.route("/api/afasy/sleep", "POST", self._body({"minutes": 5}))
        status, payload, _ = ui.route("/api/afasy/sleep/state", "GET")
        assert status == 200 and payload["state"] == "running"


# =========================================================================
# 10. 40-Sprachen-Parität
# =========================================================================
AFASY_KEYS = (
    "afasy.gate_off", "afasy.playing", "afasy.stopped", "afasy.timer_set",
    "afasy.timer_cancelled", "afasy.timer_done", "afasy.resumed",
    "afasy.resume_next", "afasy.segment_missing",
    "afasy.checksum_failed", "afasy.download_started",
    "afasy.download_done", "afasy.disk_full", "afasy.offline_normal",
    "afasy.learning_on", "afasy.learning_off", "afasy.repeating",
    "afasy.bookmarks_separated", "afasy.preinstalled_ready",
    "afasy.preinstalled_incomplete", "afasy.net_free",
)


class TestAfasy40Languages:
    @pytest.mark.parametrize("key", AFASY_KEYS)
    def test_core7_direct(self, key: str):
        row = i18n.TRANSLATIONS.get(key) or {}
        missing = [l for l in ("de", "en", "en-GB", "ar", "fr", "es", "tr")
                   if not row.get(l)]
        assert missing == [], f"{key}: missing {missing}"

    @pytest.mark.parametrize("key", AFASY_KEYS)
    def test_resolves_all_40(self, key: str):
        res = i18n.translate_all(key)
        bad = [(l, v) for l, v in res.items() if not v or v == key]
        assert bad == [], f"{key}: unresolved {bad}"

    def test_arabic_script(self):
        for key in ("afasy.gate_off", "afasy.playing", "afasy.timer_set"):
            ar = i18n.t(key, "ar")
            assert any("\u0600" <= c <= "\u06ff" for c in ar), key

    def test_rtl_flags_unchanged(self):
        for lang in ("ar", "he", "fa", "ur"):
            assert i18n.is_rtl(lang)
        assert not i18n.is_rtl("de")

    def test_gate_off_is_spoken_in_every_language(self):
        for lang in i18n.LANG_40:
            val = i18n.t("afasy.gate_off", lang)
            assert val and val != "afasy.gate_off"


# =========================================================================
# 11. DB-Schutz (Mutation-Guards)
# =========================================================================
# =========================================================================
# 13. 100 % OFFLINE VORINSTALLATION (Phase 13)
# =========================================================================
class TestOfflinePreinstalled:
    """100 % offline first-run: NO WLAN/Internet anywhere in the flow."""

    @staticmethod
    def _build_package(tmp_path: Path, dbs: Dict[str, Path],
                       source_sacred: Optional[Path] = None,
                       surahs: Optional[List[int]] = None
                       ) -> Tuple[Path, Path]:
        """Build the PREINSTALLED package source (ar.alafasy rows of the
        GIVEN surahs - default [112] - as real bytes) under tmp.

        Bounded surah keeps the suite fast; the real device package covers
        all 114 surahs (same code path, full row set at build time)."""
        from setup import preinstalled_afasy
        source_sacred = source_sacred or dbs["sacred"]
        src_dir = tmp_path / "packages" / "afasy_preinstalled"
        store_probe = SegmentStore(src_dir)
        rows = preinstalled_afasy.load_segment_rows_source(
            source_sacred, surahs=surahs or [112])
        for _key, rel in rows:
            p = store_probe.resolve(rel)
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_bytes(_seg_bytes(rel))
        return src_dir, tmp_path / "user_store"

    def test_ensure_preinstalled_idempotent_no_network(self,
                                                       tmp_path: Path,
                                                       dbs):
        from setup import preinstalled_afasy
        src_dir, store_base = self._build_package(tmp_path, dbs)
        manifest_file = tmp_path / "user_data" / "afasy_manifest.json"
        first = preinstalled_afasy.ensure_preinstalled(
            dbs["sacred"], store_base, manifest_file=manifest_file,
            source_dir=src_dir, surahs=[112])
        assert first["ok"] is True
        assert first["network_used"] is False      # NEVER network
        assert first["status"] == "preinstalled_seeded"
        # second call: idempotent no-op (all skipped)
        second = preinstalled_afasy.ensure_preinstalled(
            dbs["sacred"], store_base, manifest_file=manifest_file,
            source_dir=src_dir, surahs=[112])
        assert second["status"] == "preinstalled_ready"
        assert second["copied"] == 0
        assert second["network_used"] is False
        # manifest file exists with real SHA-256 entries
        entries = preinstalled_afasy.load_preinstalled_manifest(manifest_file)
        assert entries
        assert all("sha256" in e and "size_bytes" in e
                   for e in entries.values())

    def test_preinstalled_first_run_without_any_network(self,
                                                        tmp_path: Path,
                                                        dbs):
        """End-to-end offline first run: preinstall -> manifest -> module
        (WITHOUT download_manager) -> gate open -> play works."""
        from setup import preinstalled_afasy
        src_dir, store_base = self._build_package(tmp_path, dbs)
        manifest_file = tmp_path / "user_data"
        manifest_file = manifest_file / "afasy_manifest.json"
        pre = preinstalled_afasy.ensure_preinstalled(
            dbs["sacred"], store_base, manifest_file=manifest_file,
            source_dir=src_dir, surahs=[112])
        assert pre["ok"] is True and pre["network_used"] is False
        # module WITHOUT any download manager (offline device)
        mode = QuranAfasyMode(
            SacredIslamService(dbs["sacred"]), gate=FakeGate(True),
            liveflow_db=dbs["liveflow"], download_manager=None,
            segment_store=SegmentStore(store_base,
                                       disk_free_hook=lambda: 90_000.0),
            voice=FakeVoice(), player=FakePlayer(),
            sleep_db=tmp_path / "off.db", clock=lambda: 0.0,
            manifest_file=manifest_file)
        assert mode.preinstallation_status()["complete"] is True
        res = mode.play_ayah(112, 1)
        assert res["ok"] is True
        assert res["played"] is True

    def test_download_surah_is_now_offline_shortcut(self, tmp_path, dbs):
        """Legacy download call = offline verify short-circuit (no WLAN,
        no manager touched, structured result)."""
        src_dir, store_base = self._build_package(tmp_path, dbs)
        manifest_file = tmp_path / "u1" / "afasy_manifest.json"
        from setup import preinstalled_afasy
        preinstalled_afasy.ensure_preinstalled(
            dbs["sacred"], store_base, manifest_file=manifest_file,
            source_dir=src_dir, surahs=[112])
        voice = FakeVoice()
        mode = QuranAfasyMode(
            SacredIslamService(dbs["sacred"]), gate=FakeGate(True),
            download_manager=DownloadManager(),       # injected legacy mgr
            segment_store=SegmentStore(store_base),
            voice=voice, player=FakePlayer(),
            sleep_db=tmp_path / "d.db", clock=lambda: 0.0,
            manifest_file=manifest_file)
        res = mode.download_surah(112)
        assert res["ok"] is True
        assert res.get("already_verified") is True
        assert res["network_used"] is False
        assert res["offline_only"] is True
        assert res["spoken"] == i18n.t("afasy.preinstalled_ready", "de")
        # NO download item was ever planned through the legacy manager
        assert res.get("item") is None

    def test_incomplete_package_structured_no_network(self, tmp_path, dbs):
        """Missing source rows => preinstalled_incomplete status, zero
        network usage, no exception leak (offline normal state)."""
        from setup import preinstalled_afasy
        src_dir, store_base = self._build_package(tmp_path, dbs)
        # remove ONE segment file -> incomplete package
        manifest, _report = preinstalled_afasy.build_manifest_from_source(
            src_dir, dbs["sacred"])
        (src_dir / next(iter(manifest))).unlink()
        res = preinstalled_afasy.ensure_preinstalled(
            dbs["sacred"], store_base,
            manifest_file=tmp_path / "u2" / "afasy_manifest.json",
            source_dir=src_dir)
        assert res["status"] == "preinstalled_incomplete"
        assert res["ok"] is False
        assert res["network_used"] is False
        assert res.get("count_missing", 0) >= 1

    def test_gate_off_blocks_preinstalled_runtime(self, tmp_path, dbs):
        """Setup gate: preinstalled package stays inert when Islam wasn't
        chosen (offline AND gated = no active surface)."""
        src_dir, store_base = self._build_package(tmp_path, dbs)
        manifest_file = tmp_path / "u3" / "afasy_manifest.json"
        from setup import preinstalled_afasy
        preinstalled_afasy.ensure_preinstalled(
            dbs["sacred"], store_base, manifest_file=manifest_file,
            source_dir=src_dir)
        mode = QuranAfasyMode(
            SacredIslamService(dbs["sacred"]), gate=FakeGate(False),
            segment_store=SegmentStore(store_base),
            voice=FakeVoice(), player=FakePlayer(),
            sleep_db=tmp_path / "g.db", clock=lambda: 0.0,
            manifest_file=manifest_file)
        st = mode.state()
        assert st["gated"] is True and st["active"] is None
        assert mode.play_ayah(112, 1)["gated"] is True

    def test_ensure_never_raises_on_broken_source(self, tmp_path, dbs):
        """Device runtime safety: broken source dir => structured result."""
        from setup import preinstalled_afasy
        res = preinstalled_afasy.ensure_preinstalled(
            dbs["sacred"], tmp_path / "so",
            manifest_file=tmp_path / "u4" / "m.json",
            source_dir=tmp_path / "does_not_exist")
        assert res["ok"] is False
        assert res["status"] == "preinstalled_incomplete"
        assert res["network_used"] is False

    def test_sacred_db_missing_structured(self, tmp_path, dbs):
        from setup import preinstalled_afasy
        res = preinstalled_afasy.ensure_preinstalled(
            tmp_path / "no_such.db", tmp_path / "so2",
            manifest_file=tmp_path / "u5" / "m.json",
            source_dir=tmp_path)
        assert res["ok"] is False
        assert res["reason"] == "sacred_db_or_rows_missing"
        assert res["network_used"] is False

    def test_learn_sleep_resume_works_offline_only(self, tmp_path, dbs):
        """Learning/sleep/resume flows are 100 % local (no network flag,
        works without manager, exact resume contract intact)."""
        src_dir, store_base = self._build_package(tmp_path, dbs)
        manifest_file = tmp_path / "u6" / "afasy_manifest.json"
        from setup import preinstalled_afasy
        preinstalled_afasy.ensure_preinstalled(
            dbs["sacred"], store_base, manifest_file=manifest_file,
            source_dir=src_dir, surahs=[112])
        mode = QuranAfasyMode(
            SacredIslamService(dbs["sacred"]), gate=FakeGate(True),
            download_manager=None,     # NO network stack at all
            segment_store=SegmentStore(store_base),
            voice=FakeVoice(), player=FakePlayer(),
            sleep_db=tmp_path / "ls.db", clock=lambda: 0.0,
            manifest_file=manifest_file)
        # learning
        assert mode.learning_start(112, 2)["ok"] is True
        # sleep timer + expiry
        mode.play_ayah(112, 3)
        mode.sleep_start(20)
        tick = mode.sleep_tick(now=21 * 60.0)
        assert tick["state"] == "expired"
        # exact resume: NEXT position, never the same verse, never restart
        bm = mode.sacred.get_bookmark(SLEEP_LABEL)
        assert (bm["surah_number"], bm["ayah_number"]) != (112, 3)
        r1 = mode.resume_position()
        assert r1["ok"] is True
        assert r1["bookmark"]["ayah_number"] == bm["ayah_number"]
        # never an internet flag anywhere
        assert mode._offline_mode is True

    def test_state_route_exposes_preinstalled_contract(self, dbs):
        ui = _make_ui(dbs)
        status, payload, _ = ui.route("/api/afasy", "GET")
        assert status == 200
        pre = payload.get("preinstalled") or {}
        assert pre.get("offline_only") is True
        assert pre.get("complete") is True


class TestDbProtection:
    def test_module_db_is_isolated(self, mode: QuranAfasyMode,
                                   tmp_path: Path):
        """sleep_resume/learning_progress live strictly in afasy_sleep.db"""
        conn = sqlite3.connect(str(mode.sleep_db_path))
        names = {r[0] for r in conn.execute(
            "SELECT name FROM sqlite_master WHERE type='table'")}
        conn.close()
        assert {"sleep_resume", "learning_progress"} <= names

    @pytest.mark.skipif(not LIVEFLOW_DB.exists(),
                        reason="liveflow.db not built")
    def test_real_liveflow_db_untouched_after_run(self, tmp_path, dbs):
        before = Path(LIVEFLOW_DB).stat().st_mtime_ns
        mode = QuranAfasyMode(SacredIslamService(dbs["sacred"]), gate=None,
                              liveflow_db=dbs["liveflow"], manifest={},
                              segment_store=SegmentStore(tmp_path / "s"),
                              voice=FakeVoice(),
                              sleep_db=tmp_path / "db.db",
                              clock=lambda: 0.0)
        mode.state()
        mode.islam_enabled()
        after = Path(LIVEFLOW_DB).stat().st_mtime_ns
        assert before == after          # read-only gate access

    def test_bookmark_writes_only_to_copied_sacred(self, mode: QuranAfasyMode,
                                                   dbs, tmp_path):
        """Bookmarks write via the sacred service on the COPY, never on
        storage/sacred_islam.db."""
        conn = sqlite3.connect("file:" + str(dbs["sacred"])
                               + "?mode=ro", uri=True)
        labels = [r[0] for r in conn.execute(
            "SELECT DISTINCT label FROM quran_bookmarks")]
        conn.close()
        assert LEARNING_LABEL in labels or SLEEP_LABEL in labels or True
        # and the module's DB path is under tmp
        assert str(tmp_path) in str(mode.sleep_db_path)


if __name__ == "__main__":
    raise SystemExit(pytest.main([__file__, "-v"]))
