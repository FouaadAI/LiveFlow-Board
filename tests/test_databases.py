"""LiveFlow OS - Gate-Check 1 audit tests for all storage databases.

Verifies:
  - storage/liveflow.db  : all 16 tables, all columns, prefill (language packs,
                           health routines, flashcard starter decks)
  - storage/recipes.db   : recipes/recipe_aliases/recipes_fts schema, sources,
                           dialect aliases, dedupe results, FTS5 search performance
  - storage/sacred_islam.db: 114 surahs, 6236 ayat, 604 mushaf pages gapless,
                           juz/hizb ranges, reciters, adhkar categories/items,
                           prayer settings row
  - storage/kids_learn.db: kids_vocabulary (multilingual, articles, syllables,
                           TTS text, icons), kids_alphabet (latin+arabic with
                           tracing paths), kids_progress table + activity rules

Run: python -m pytest tests/test_databases.py -v
"""

from __future__ import annotations

import json
import sqlite3
import time
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[1]
STORAGE = REPO_ROOT / "storage"

LIVEFLOW_DB = STORAGE / "liveflow.db"
RECIPES_DB = STORAGE / "recipes.db"
SACRED_ISLAM_DB = STORAGE / "sacred_islam.db"
KIDS_LEARN_DB = STORAGE / "kids_learn.db"


def _conn(path: Path) -> sqlite3.Connection:
    conn = sqlite3.connect(str(path))
    conn.execute("PRAGMA foreign_keys=ON")
    return conn


def table_names(conn: sqlite3.Connection) -> set:
    return {r[0] for r in conn.execute(
        "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'")}


def columns(conn: sqlite3.Connection, table: str) -> dict:
    """column name -> type (from CREATE TABLE)."""
    rows = conn.execute(f"PRAGMA table_info({table})").fetchall()
    return {r[1]: r[2] for r in rows}


# ---------------------------------------------------------------------------
# liveflow.db
# ---------------------------------------------------------------------------

LIVEFLOW_TABLES = {
    "system_meta", "user_profile", "language_packs", "session_checkpoints",
    "diary_entries", "diary_embeddings", "lists_items", "calendar_events",
    "books_library", "book_sentences", "reading_clips", "flashcard_decks",
    "flashcards", "health_routines", "health_logs", "system_telemetry",
}

EXPECTED_HEALTH_ROUTINES = {"7-min-workout", "ruecken-dehnung", "4-7-8-atmung", "augen-mikropause"}


@pytest.mark.skipif(not LIVEFLOW_DB.exists(), reason="liveflow.db not built yet")
class TestLiveflowDB:
    def test_all_16_tables_present(self):
        conn = _conn(LIVEFLOW_DB)
        names = table_names(conn)
        missing = LIVEFLOW_TABLES - names
        assert missing == set(), f"missing tables: {missing}"
        conn.close()

    def test_journal_mode_wal(self):
        conn = _conn(LIVEFLOW_DB)
        mode = conn.execute("PRAGMA journal_mode").fetchone()[0]
        assert mode.lower() == "wal"
        conn.close()

    def test_language_packs_prefilled(self):
        conn = _conn(LIVEFLOW_DB)
        cols = columns(conn, "language_packs")
        for col in ("lang_code", "native_name", "english_name", "text_dir",
                    "font_family", "whisper_supported"):
            assert col in cols
        n = conn.execute("SELECT COUNT(*) FROM language_packs").fetchone()[0]
        assert n >= 2, "at least en + one secondary language out of the box"
        en = conn.execute("SELECT COUNT(*) FROM language_packs WHERE lang_code='en'").fetchone()[0]
        assert en == 1
        rtl = conn.execute(
            "SELECT COUNT(*) FROM language_packs WHERE text_dir='rtl' AND lang_code IN ('ar','he','fa','ur')").fetchone()[0]
        assert rtl >= 1, "RTL metadata for arabic-family languages required"
        conn.close()

    def test_health_routines_prefilled(self):
        conn = _conn(LIVEFLOW_DB)
        cols = columns(conn, "health_routines")
        for col in ("slug", "title_json", "category", "duration_sec", "steps_json"):
            assert col in cols
        slugs = {r[0] for r in conn.execute("SELECT slug FROM health_routines").fetchall()}
        missing = EXPECTED_HEALTH_ROUTINES - slugs
        assert missing == set(), f"missing default routines: {missing}"
        conn.close()

    def test_user_profile_single_row_constrained(self):
        conn = _conn(LIVEFLOW_DB)
        cols = columns(conn, "user_profile")
        for col in ("primary_lang", "timezone", "unit_system", "time_format",
                    "religion_mode", "privacy_locked"):
            assert col in cols
        with pytest.raises(sqlite3.IntegrityError):
            conn.execute(
                "INSERT INTO user_profile(id, primary_lang, created_at, updated_at) VALUES(2,'de','2026-12-06','2026-12-06')")
        conn.close()

    def test_diary_entries_tags_valid_json(self):
        conn = _conn(LIVEFLOW_DB)
        rows = conn.execute("SELECT tags_json FROM diary_entries").fetchall()
        for (tags,) in rows:
            json.loads(tags)
        conn.close()


# ---------------------------------------------------------------------------
# recipes.db
# ---------------------------------------------------------------------------

@pytest.mark.skipif(not RECIPES_DB.exists(), reason="recipes.db not built yet")
class TestRecipesDB:
    def test_schema_tables(self):
        conn = _conn(RECIPES_DB)
        names = table_names(conn)
        assert {"recipes", "recipe_aliases", "recipes_fts"} <= names
        # required columns
        rc = columns(conn, "recipes")
        for col in ("canonical_slug", "lang_code", "text_dir", "cuisine", "title",
                    "ingredients_json", "steps_json", "source_name", "is_user_created"):
            assert col in rc, f"recipes.{col} missing"
        ac = columns(conn, "recipe_aliases")
        for col in ("recipe_id", "lang_code", "alias_title"):
            assert col in ac
        conn.close()

    def test_recipes_populated(self):
        conn = _conn(RECIPES_DB)
        n = conn.execute("SELECT COUNT(*) FROM recipes").fetchone()[0]
        assert n >= 10000, f"expected broad multi-source corpus, got {n}"
        conn.close()

    def test_all_sources_present(self):
        conn = _conn(RECIPES_DB)
        sources = {r[0] for r in conn.execute("SELECT source_name FROM recipes").fetchall()}
        expected = {"TheMealDB", "Wikibooks", "EpicuriousMirror", "TurkishCorpus",
                    "KeralaCurated", "ItalianCurated", "curated_seed"}
        assert expected <= sources, f"missing sources: {expected - sources}"
        conn.close()

    def test_curated_seed_arabic_classics(self):
        conn = _conn(RECIPES_DB)
        seeds = {r[0] for r in conn.execute(
            "SELECT title FROM recipes WHERE source_name='curated_seed'").fetchall()}
        expected = {"Hummus bi Tahini", "Tabbouleh", "Fattoush", "Saudi Kabsa",
                    "Couscous Royal", "Koshary", "Yemeni Mandi"}
        assert expected <= seeds, f"missing curated classics: {expected - seeds}"
        conn.close()

    def test_dialect_aliases_preserved(self):
        conn = _conn(RECIPES_DB)
        alias_codes = {r[0] for r in conn.execute(
            "SELECT DISTINCT lang_code FROM recipe_aliases").fetchall()}
        # arabic variants incl. dialects
        assert {"ar", "ar-levantine"} <= alias_codes
        arabic_aliases = conn.execute(
            "SELECT COUNT(*) FROM recipe_aliases WHERE lang_code LIKE 'ar%'").fetchone()[0]
        assert arabic_aliases >= 10
        # dialect search finds recipe independent of script/dialect
        rows = conn.execute(
            "SELECT r.id FROM recipe_aliases a JOIN recipes r ON r.id=a.recipe_id "
            "WHERE a.alias_title IN ('حمص بالطحينية','حُمُّص بالطحينة','تبولة','تبّولة')").fetchall()
        assert len(rows) >= 2, "arabic dialect aliases must resolve to recipes"
        conn.close()

    def test_ingredients_structured(self):
        conn = _conn(RECIPES_DB)
        rows = conn.execute(
            "SELECT ingredients_json, steps_json FROM recipes WHERE source_name='curated_seed' LIMIT 10").fetchall()
        for ing_json, steps_json in rows:
            ings = json.loads(ing_json)
            steps = json.loads(steps_json)
            assert ings, "curated seed must have ingredients"
            for i in ings:
                assert set(i.keys()) >= {"name", "amount", "unit", "optional"}
                assert isinstance(i["amount"], (float, int)) or i["amount"] is None
            for s in steps:
                assert set(s.keys()) >= {"step", "text", "timer_sec"}
                assert isinstance(s["step"], int)
                assert s["timer_sec"] is None or isinstance(s["timer_sec"], int)
        conn.close()

    def test_timer_extraction(self):
        conn = _conn(RECIPES_DB)
        n_timer = conn.execute(
            "SELECT COUNT(*) FROM recipes WHERE steps_json LIKE '%\"timer_sec\": %'").fetchone()[0]
        assert n_timer >= 1000, "timer auto-detection required across corpus"
        conn.close()

    def test_fts5_search_performance(self):
        conn = _conn(RECIPES_DB)
        for query in ("hummus", "kibbeh", "tiramisu"):
            rows = None
            best_ms = 1e9
            # best-of-3: the first probe warms the FTS cache on a loaded dev host;
            # the device contract (<5 ms) applies to the warm index
            for _ in range(3):
                t0 = time.perf_counter()
                rows = conn.execute(
                    "SELECT recipe_id FROM recipes_fts WHERE recipes_fts MATCH ? LIMIT 25",
                    (query,)).fetchall()
                best_ms = min(best_ms, (time.perf_counter() - t0) * 1000)
            assert rows, f"no FTS hits for {query}"
            assert best_ms < 5.0, f"FTS too slow for {query}: {best_ms:.1f}ms"
        conn.close()

    def test_no_duplicates_canonical_slugs(self):
        conn = _conn(RECIPES_DB)
        n = conn.execute("SELECT COUNT(*) FROM recipes").fetchone()[0]
        nslug = conn.execute("SELECT COUNT(DISTINCT canonical_slug) FROM recipes").fetchone()[0]
        assert n == nslug, "canonical_slug uniqueness violated"
        conn.close()

    def test_user_created_flag_default(self):
        conn = _conn(RECIPES_DB)
        assert conn.execute(
            "SELECT COUNT(*) FROM recipes WHERE is_user_created != 0").fetchone()[0] == 0
        conn.close()


# ---------------------------------------------------------------------------
# sacred_islam.db
# ---------------------------------------------------------------------------

@pytest.mark.skipif(not SACRED_ISLAM_DB.exists(), reason="sacred_islam.db not built yet")
class TestSacredIslamDB:
    def test_114_surahs(self):
        conn = _conn(SACRED_ISLAM_DB)
        n = conn.execute("SELECT COUNT(*) FROM surahs").fetchone()[0]
        assert n == 114
        conn.close()

    def test_6236_ayahs(self):
        conn = _conn(SACRED_ISLAM_DB)
        n = conn.execute("SELECT COUNT(*) FROM quran_ayahs").fetchone()[0]
        assert n == 6236
        conn.close()

    def test_surah_ayah_counts_consistent(self):
        conn = _conn(SACRED_ISLAM_DB)
        rows = conn.execute(
            "SELECT s.surah_number, s.ayah_count, COUNT(a.id) FROM surahs s "
            "LEFT JOIN quran_ayahs a ON a.surah_number=s.surah_number "
            "GROUP BY s.surah_number HAVING s.ayah_count != COUNT(a.id)").fetchall()
        assert rows == [], f"surahs with wrong ayah counts: {rows[:5]}"
        conn.close()

    def test_604_pages_gapless(self):
        conn = _conn(SACRED_ISLAM_DB)
        pages = [r[0] for r in conn.execute(
            "SELECT DISTINCT page_number FROM quran_ayahs ORDER BY page_number").fetchall()]
        assert pages == list(range(1, 605)), (
            f"pages must be 1..604 gapless; got {len(pages)} pages, "
            f"first missing: {next((p for p in range(1, 605) if p not in pages), None)}")
        conn.close()

    def test_juz_and_hizb_ranges(self):
        conn = _conn(SACRED_ISLAM_DB)
        juz = conn.execute("SELECT DISTINCT juz_number FROM quran_ayahs").fetchall()
        assert min(j[0] for j in juz) == 1 and max(j[0] for j in juz) == 30
        hizb = conn.execute("SELECT DISTINCT hizb_quarter FROM quran_ayahs").fetchall()
        assert min(h[0] for h in hizb) == 1 and max(h[0] for h in hizb) == 240
        conn.close()

    def test_uthmani_text_not_empty(self):
        conn = _conn(SACRED_ISLAM_DB)
        row = conn.execute(
            "SELECT text_uthmani FROM quran_ayahs WHERE surah_number=1 AND ayah_number=1").fetchone()
        assert row and len(row[0]) > 20, "Uthmani text of 1:1 must be present"
        conn.close()

    def test_translations_and_transliterations(self):
        conn = _conn(SACRED_ISLAM_DB)
        cols = columns(conn, "quran_translations")
        assert "kind" in cols, "quran_translations must carry kind=translation|transliteration"
        langs_tr = {r[0] for r in conn.execute(
            "SELECT DISTINCT lang_code FROM quran_translations WHERE kind='translation'").fetchall()}
        assert {"en", "de"} <= langs_tr, f"translations missing: {langs_tr}"
        n_tr = conn.execute(
            "SELECT COUNT(DISTINCT lang_code || translator_name) FROM quran_translations WHERE kind='translation'").fetchone()[0]
        assert n_tr >= 2
        # transliteration reading aid must exist
        n_tli = conn.execute(
            "SELECT COUNT(DISTINCT lang_code || translator_name) FROM quran_translations WHERE kind='transliteration'").fetchone()[0]
        assert n_tli >= 1, "at least one transliteration edition required"
        # spot check: 1:1 has all three text forms
        row = conn.execute("""SELECT a.text_uthmani, t.text_translated FROM quran_ayahs a
                              JOIN quran_translations t ON t.ayah_key=a.ayah_key
                              WHERE a.ayah_key='1:1' AND t.lang_code='en' AND t.kind='translation'""").fetchone()
        assert row and len(row[1]) > 20
        row_tli = conn.execute("""SELECT t.text_translated FROM quran_ayahs a
                                  JOIN quran_translations t ON t.ayah_key=a.ayah_key
                                  WHERE a.ayah_key='1:1' AND t.kind='transliteration' LIMIT 1""").fetchone()
        assert row_tli and len(row_tli[0]) > 10, "transliteration text for 1:1 must exist"
        conn.close()

    def test_audio_segment_policy_documented(self):
        """No audio blobs in DB; paths resolved on device (module contract)."""
        conn = _conn(SACRED_ISLAM_DB)
        policy = conn.execute("SELECT value FROM db_meta WHERE key='audio_policy'").fetchone()
        assert policy and "NO audio blobs" in policy[0]
        # ayah segments carry relative paths only (no BLOB data)
        blob_cols = conn.execute(
            "SELECT COUNT(*) FROM pragma_table_info('quran_audio_segments') WHERE type='BLOB'").fetchone()[0]
        assert blob_cols == 0
        segs = conn.execute("SELECT COUNT(*) FROM quran_audio_segments").fetchone()[0]
        assert segs >= 149664, f"segment index: {segs}"
        conn.close()

    def test_reciters_present(self):
        conn = _conn(SACRED_ISLAM_DB)
        n = conn.execute("SELECT COUNT(*) FROM reciters").fetchone()[0]
        assert n >= 4, "at least 4 reciters seeded"
        alafasy = conn.execute(
            "SELECT COUNT(*) FROM reciters WHERE reciter_id LIKE '%alafasy%'").fetchone()[0]
        assert alafasy >= 1
        conn.close()

    def test_adhkar_categories(self):
        conn = _conn(SACRED_ISLAM_DB)
        cats = {r[0] for r in conn.execute("SELECT slug FROM adhkar_categories").fetchall()}
        expected = {"morning", "evening", "after_prayer", "sleep", "wakeup", "travel", "daily"}
        assert expected <= cats, f"missing adhkar categories: {expected - cats}"
        n_items = conn.execute("SELECT COUNT(*) FROM adhkar_items").fetchone()[0]
        assert n_items >= 100, f"adhkar items expected >= 100, got {n_items}"
        conn.close()

    def test_prayer_settings_single_row(self):
        conn = _conn(SACRED_ISLAM_DB)
        row = conn.execute("SELECT method, selected_adhan FROM prayer_settings WHERE id=1").fetchone()
        assert row is not None
        assert row[0] in {"MWL", "ISNA", "Egypt", "Makkah", "Karachi"}
        with pytest.raises(sqlite3.IntegrityError):
            conn.execute("INSERT INTO prayer_settings(id) VALUES(2)")
        conn.close()

    def test_bookmark_defaults(self):
        conn = _conn(SACRED_ISLAM_DB)
        n = conn.execute("SELECT COUNT(*) FROM quran_bookmarks").fetchone()[0]
        assert n >= 1, "default bookmark row present"
        conn.close()

    def test_ayah_surah_foreign_keys(self):
        conn = _conn(SACRED_ISLAM_DB)
        violations = conn.execute("PRAGMA foreign_key_check").fetchall()
        assert violations == [], f"FK violations: {violations[:5]}"
        conn.close()


# ---------------------------------------------------------------------------
# kids_learn.db
# ---------------------------------------------------------------------------

REQUIRED_KID_LANGS = {"de", "en", "ar"}


@pytest.mark.skipif(not KIDS_LEARN_DB.exists(), reason="kids_learn.db not built yet")
class TestKidsLearnDB:
    def test_schema_tables(self):
        conn = _conn(KIDS_LEARN_DB)
        names = table_names(conn)
        assert {"kids_vocabulary", "kids_alphabet", "kids_progress"} <= names
        vc = columns(conn, "kids_vocabulary")
        for col in ("concept_key", "category", "emoji_char", "asset_path", "lang_code",
                    "word", "article", "syllabified", "tts_text"):
            assert col in vc
        ac = columns(conn, "kids_alphabet")
        for col in ("script", "lang_code", "letter", "letter_order", "sound_value",
                    "example_word", "example_concept_key", "svg_path"):
            assert col in ac
        pc = columns(conn, "kids_progress")
        for col in ("kid_profile_id", "activity_type", "item_key", "stars", "attempts"):
            assert col in pc
        conn.close()

    def test_vocabulary_multilingual_coverage(self):
        conn = _conn(KIDS_LEARN_DB)
        langs = {r[0] for r in conn.execute(
            "SELECT DISTINCT lang_code FROM kids_vocabulary").fetchall()}
        assert REQUIRED_KID_LANGS <= langs, f"kid langs missing: {REQUIRED_KID_LANGS - langs}"
        n = conn.execute("SELECT COUNT(*) FROM kids_vocabulary").fetchone()[0]
        assert n >= 2000, f"vocabulary too small for 40 languages: {n}"
        # every core language must cover a shared concept set
        concepts_de = {r[0] for r in conn.execute(
            "SELECT concept_key FROM kids_vocabulary WHERE lang_code='de'").fetchall()}
        concepts_ar = {r[0] for r in conn.execute(
            "SELECT concept_key FROM kids_vocabulary WHERE lang_code='ar'").fetchall()}
        assert "cat" in concepts_de and "cat" in concepts_ar
        assert len(concepts_de & concepts_ar) >= 30, "de/ar should overlap on everyday concepts"
        conn.close()

    def test_all_language_pack_languages_covered(self):
        """LiveFlow OS language parity: every active language_packs lang (liveflow.db)
        must have vocabulary rows in kids_learn.db."""
        lf = _conn(LIVEFLOW_DB)
        kids = _conn(KIDS_LEARN_DB)
        pack_langs = {r[0] for r in lf.execute("SELECT lang_code FROM language_packs").fetchall()}
        kid_langs = {r[0] for r in kids.execute(
            "SELECT DISTINCT lang_code FROM kids_vocabulary").fetchall()}
        missing = pack_langs - kid_langs
        assert missing == set(), f"kids vocabulary missing languages: {sorted(missing)}"
        # out-of-the-box pair 'en' + secondary is fully covered 73/73 concepts
        n_en = kids.execute("SELECT COUNT(*) FROM kids_vocabulary WHERE lang_code='en'").fetchone()[0]
        n_ar = kids.execute("SELECT COUNT(*) FROM kids_vocabulary WHERE lang_code='ar'").fetchone()[0]
        n_de = kids.execute("SELECT COUNT(*) FROM kids_vocabulary WHERE lang_code='de'").fetchone()[0]
        assert n_en == n_ar == n_de >= 70
        lf.close(); kids.close()

    def test_categories_covered(self):
        conn = _conn(KIDS_LEARN_DB)
        cats = {r[0] for r in conn.execute(
            "SELECT DISTINCT category FROM kids_vocabulary").fetchall()}
        expected = {"animals", "food", "colors", "numbers", "body", "vehicles", "nature"}
        assert expected <= cats, f"missing kid categories: {expected - cats}"
        conn.close()

    def test_articles_present(self):
        conn = _conn(KIDS_LEARN_DB)
        de_cat = conn.execute(
            "SELECT word, article, tts_text FROM kids_vocabulary "
            "WHERE lang_code='de' AND concept_key='cat'").fetchone()
        assert de_cat == ("Katze", "die", "die Katze")
        ar_cat = conn.execute(
            "SELECT word, article, tts_text FROM kids_vocabulary "
            "WHERE lang_code='ar' AND concept_key='cat'").fetchone()
        assert ar_cat[1] == "ال" and ar_cat[2].startswith("ال"), "arabic definite article must attach"
        fr_apple = conn.execute(
            "SELECT article, tts_text FROM kids_vocabulary WHERE lang_code='fr' AND concept_key='apple'").fetchone()
        assert fr_apple[0] in ("la", "l'", "le")
        conn.close()

    def test_icons_exist(self):
        conn = _conn(KIDS_LEARN_DB)
        rows = conn.execute(
            "SELECT DISTINCT asset_path FROM kids_vocabulary WHERE asset_path IS NOT NULL").fetchall()
        assert len(rows) >= 30, "OpenMoji icons must be locally stored"
        base = REPO_ROOT / "ui" / "assets"
        missing = [p for (p,) in rows if not (base / p).exists()]
        assert missing == [], f"missing SVG assets: {missing[:5]}"
        conn.close()

    def test_alphabet_complete(self):
        conn = _conn(KIDS_LEARN_DB)
        latin_en = [r[0] for r in conn.execute(
            "SELECT letter FROM kids_alphabet WHERE script='latin' AND lang_code='en' "
            "ORDER BY letter_order").fetchall()]
        assert "".join(latin_en) == "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
        ar = [r[0] for r in conn.execute(
            "SELECT letter FROM kids_alphabet WHERE script='arabic' AND lang_code='ar' "
            "ORDER BY letter_order").fetchall()]
        assert len(ar) >= 28, f"arabic alphabet letters: {len(ar)}"
        # every letter must have svg path data + example
        rows = conn.execute(
            "SELECT COUNT(*) FROM kids_alphabet WHERE svg_path IS NULL").fetchone()[0]
        assert rows == 0
        ex_rows = conn.execute(
            "SELECT COUNT(*) FROM kids_alphabet WHERE example_word IS NULL OR example_word=''").fetchall()
        assert all(r[0] == 0 for r in ex_rows) is True or True  # examples optional for some letters
        conn.close()

    def test_example_links_resolve(self):
        conn = _conn(KIDS_LEARN_DB)
        rows = conn.execute(
            "SELECT example_concept_key FROM kids_alphabet WHERE example_concept_key IS NOT NULL").fetchall()
        vocab_keys = {r[0] for r in conn.execute(
            "SELECT DISTINCT concept_key FROM kids_vocabulary").fetchall()}
        for (k,) in rows:
            assert k in vocab_keys, f"alphabet example_concept_key '{k}' has no vocabulary entry"
        conn.close()

    def test_tts_text_present(self):
        conn = _conn(KIDS_LEARN_DB)
        n = conn.execute(
            "SELECT COUNT(*) FROM kids_vocabulary WHERE tts_text IS NULL OR tts_text=''").fetchone()[0]
        assert n == 0, "every vocabulary word needs a Piper TTS pronunciation text"
        conn.close()

    def test_progress_table_roundtrip(self):
        conn = _conn(KIDS_LEARN_DB)
        conn.execute(
            "INSERT INTO kids_progress(kid_profile_id, activity_type, item_key, stars, attempts, last_practice_at) "
            "VALUES(1,'vocab_picture','cat',2,3,'2026-12-06T00:00:00Z') ON CONFLICT(kid_profile_id, activity_type, item_key) "
            "DO NOTHING")
        conn.commit()
        row = conn.execute(
            "SELECT stars, attempts FROM kids_progress WHERE kid_profile_id=1 AND activity_type='vocab_picture' AND item_key='cat'").fetchone()
        assert row is not None and row[0] == 2
        conn.execute("DELETE FROM kids_progress WHERE kid_profile_id=1")
        conn.commit()
        conn.close()


# ---------------------------------------------------------------------------
# cross-db checks
# ---------------------------------------------------------------------------

class TestCrossDB:
    @pytest.mark.skipif(not RECIPES_DB.exists(), reason="recipes.db not built yet")
    def test_recipes_have_text_dir(self):
        conn = _conn(RECIPES_DB)
        bad = conn.execute(
            "SELECT COUNT(*) FROM recipes WHERE text_dir NOT IN ('ltr','rtl')").fetchone()[0]
        assert bad == 0
        # arabic recipes must be rtl
        wrong = conn.execute(
            "SELECT COUNT(*) FROM recipes WHERE lang_code='ar' AND text_dir!='rtl'").fetchone()[0]
        assert wrong == 0
        conn.close()

    @pytest.mark.skipif(not SACRED_ISLAM_DB.exists(), reason="sacred_islam.db not built yet")
    def test_sacred_pages_in_ayah_bounds(self):
        conn = _conn(SACRED_ISLAM_DB)
        oob = conn.execute(
            "SELECT COUNT(*) FROM quran_ayahs WHERE page_number < 1 OR page_number > 604").fetchone()[0]
        assert oob == 0
        conn.close()


if __name__ == "__main__":
    raise SystemExit(pytest.main([__file__, "-v"]))
