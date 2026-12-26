"""LiveFlow OS - PC build pipeline for storage/sacred_islam.db.

Verified primary sources:
  - Quran Uthmani text: alquran.cloud ('quran-uthmani' = Tanzil.net Uthmani edition)
    114 surahs, 6.236 ayat, with per-ayah Mushaf page (1..604), juz (1..30),
    hizbQuarter (1..240), ruku and sajda metadata.
  - Surah metadata (name ar/simple, revelation place, ayah count): alquran.cloud surah list
  - Translations (en Sahih International, de Abu Rida) via alquran.cloud editions
  - Reciter index via alquran.cloud audio editions (verse-by-verse)
  - Adhkar (Hisn al-Muslim) via hisnmuslim API (categories + items, arabic with harakat,
    transliteration-less but with reference source & repeat counts)

Output tables per workflow.md step 1.3:
  surahs, quran_ayahs, quran_translations, reciters, quran_audio_segments,
  quran_bookmarks, adhkar_categories, adhkar_items, prayer_settings, db_meta
"""

from __future__ import annotations

import json
import sqlite3
import sys
import time
from pathlib import Path
from typing import Dict, List

import requests

REPO_ROOT = Path(__file__).resolve().parents[1]
RAW_DIR = REPO_ROOT / "tools" / "_raw"
OUT_DB = REPO_ROOT / "storage" / "sacred_islam.db"

API = "https://api.alquran.cloud/v1"
HISNMUSLIM_API = "https://www.hisnmuslim.com/api/ar/husn_ar.json"


def fetch(url: str, timeout: int = 120, tries: int = 3, binary: bool = False):
    for attempt in range(tries):
        try:
            r = requests.get(url, timeout=timeout, headers={"User-Agent": "LiveFlowOS-sacred-build/1.0"})
            if r.status_code == 200:
                return r.content if binary else r.json()
        except requests.RequestException:
            pass
        time.sleep(2 + 2 * attempt)
    raise RuntimeError(f"fetch failed after {tries} tries: {url}")


def build_quran(conn: sqlite3.Connection) -> None:
    print("  fetching surah metadata ...")
    surahs_data = fetch(f"{API}/surah")["data"]
    print(f"  fetching full Uthmani corpus ...")
    qfile = RAW_DIR / "quran_uthmani_full.json"
    if qfile.exists():
        data = json.loads(qfile.read_text(encoding="utf-8"))["data"]["surahs"]
    else:
        data = fetch(f"{API}/quran/quran-uthmani")["data"]["surahs"]
        RAW_DIR.mkdir(parents=True, exist_ok=True)
        qfile.write_text(json.dumps({"data": {"surahs": data}}, ensure_ascii=False),
                         encoding="utf-8")
    cur = conn.cursor()
    rev_map = {"meccan": "makkah", "medinan": "madinah", "makkah": "makkah", "madinah": "madinah"}
    for s in surahs_data:
        rev = rev_map.get(s["revelationType"].casefold(), "makkah")
        cur.execute(
            "INSERT INTO surahs(surah_number, name_ar, name_simple, names_json, revelation_place, "
            "ayah_count, start_page) VALUES(?,?,?,?,?,?,?)",
            (s["number"], s["name"], s["englishName"], json.dumps(
                {"en": s["englishName"], "en_simple": s["englishNameTranslation"],
                 "ar": s["name"]}, ensure_ascii=False),
             rev, s["numberOfAyahs"], s.get("firstAyahPage") or 0))
    # start_page fallback: compute from first ayah of each surah later
    conn.commit()

    total = 0
    for surah in data:
        for a in surah["ayahs"]:
            sajda = a.get("sajda")
            sajda_type = None
            if sajda:
                # recommended vs obligatory per Tanzil: object or bool
                if isinstance(sajda, dict):
                    sajda_type = "recommended" if sajda.get("recommended") else "obligatory"
                else:
                    sajda_type = "obligatory" if sajda is True else "recommended"
            cur.execute(
                "INSERT INTO quran_ayahs(surah_number, ayah_number, ayah_key, text_uthmani, "
                "text_simple, page_number, juz_number, hizb_quarter, sajda_type) "
                "VALUES(?,?,?,?,?,?,?,?,?)",
                (surah["number"], a["numberInSurah"],
                 f"{surah['number']}:{a['numberInSurah']}",
                 a["text"], "", a["page"], a["juz"], a["hizbQuarter"], sajda_type))
            total += 1
    conn.commit()
    print(f"  ayahs inserted: {total}")
    # update surahs.start_page from first ayah
    cur.execute(
        "UPDATE surahs SET start_page = COALESCE((SELECT MIN(page_number) FROM quran_ayahs a "
        "WHERE a.surah_number = surahs.surah_number), start_page)")
    # text_simple via 'quran-simple' edition (batch by surah to keep memory low)
    print("  fetching simple text edition ...")
    simple = fetch(f"{API}/quran/quran-simple")["data"]["surahs"]
    for surah in simple:
        for a in surah["ayahs"]:
            cur.execute(
                "UPDATE quran_ayahs SET text_simple=? WHERE surah_number=? AND ayah_number=?",
                (a["text"], surah["number"], a["numberInSurah"]))
    conn.commit()


def build_translations(conn: sqlite3.Connection,
                       editions: list[tuple], kind: str = "translation") -> None:
    """editions: list of (edition_identifier, lang_code, translator_name).
    kind: 'translation' (meaning) or 'transliteration' (phonetic reading aid)."""
    cur = conn.cursor()
    for edition, lang, translator in editions:
        print(f"  {kind} {edition} ({lang}, {translator}) ...")
        try:
            data = fetch(f"{API}/quran/{edition}")["data"]["surahs"]
        except RuntimeError:
            print(f"    SKIP {edition} (unreachable)")
            continue
        for surah in data:
            for a in surah["ayahs"]:
                cur.execute(
                    "INSERT OR IGNORE INTO quran_translations(ayah_key, lang_code, translator_name, "
                    "text_translated, kind) VALUES(?,?,?,?,?)",
                    (f"{surah['number']}:{a['numberInSurah']}", lang, translator, a["text"], kind))
        conn.commit()


def build_reciters(conn: sqlite3.Connection) -> None:
    print("  fetching reciter editions ...")
    eds = fetch(f"{API}/edition?format=audio&language=ar&type=versebyverse")["data"]
    cur = conn.cursor()
    preferred = ["ar.alafasy", "ar.abdulbasitmurattal", "ar.husary", "ar.minshawi",
                 "ar.abdurrahmaansudais", "ar.muhammadayyoub"]
    chosen = []
    for ident in preferred:
        for e in eds:
            if e["identifier"] == ident:
                chosen.append(e)
    # add the rest (cap 24)
    for e in eds:
        if e not in chosen:
            chosen.append(e)
    for e in chosen[:24]:
        cur.execute(
            "INSERT OR IGNORE INTO reciters(reciter_id, name_ar, name_en, style, bitrate_kbps, is_downloaded) "
            "VALUES(?,?,?,?,?,0)",
            (e["identifier"], e.get("name", ""), e["englishName"], e.get("format", "versebyverse"),
             48 if "x_low" in e.get("identifier", "") else 64))
    conn.commit()
    # audio segment index (paths only; files downloaded on demand on device)
    cur.execute(
        "INSERT INTO quran_audio_segments(reciter_id, ayah_key, file_rel_path, start_ms, end_ms) "
        "SELECT r.reciter_id, a.ayah_key, "
        "  'quran/audio/' || r.reciter_id || '/' || a.surah_number || '/ayat' || a.ayah_number || '.mp3', 0, 0 "
        "FROM reciters r JOIN quran_ayahs a ON a.page_number BETWEEN 1 AND 604")
    conn.commit()


ADHKAR_CATEGORY_MAP = {
    1: ("morning", {"ar": "أذكار الصباح", "en": "Morning Adhkar", "de": "Morgen-Adhkar"}),
    2: ("evening", {"ar": "أذكار المساء", "en": "Evening Adhkar", "de": "Abend-Adhkar"}),
    3: ("after_prayer", {"ar": "أذكار بعد الصلاة", "en": "After Prayer", "de": "Nach dem Gebet"}),
    4: ("sleep", {"ar": "أذكار النوم", "en": "Sleep Adhkar", "de": "Schlaf-Adhkar"}),
    5: ("wakeup", {"ar": "أذكار الاستيقاظ", "en": "Wake-up Adhkar", "de": "Aufwachen-Adhkar"}),
    6: ("travel", {"ar": "أذكار السفر", "en": "Travel Adhkar", "de": "Reise-Adhkar"}),
    7: ("daily", {"ar": "أذكار يومية", "en": "Daily Adhkar", "de": "Alltags-Adhkar"}),
}


def build_adhkar(conn: sqlite3.Connection) -> None:
    cur = conn.cursor()
    print("  fetching Hisn al-Muslim adhkar ...")
    items_by_cat: Dict[int, List[dict]] = {}
    try:
        data = fetch(HISNMUSLIM_API, timeout=60, binary=True)
        top = json.loads(data.decode("utf-8-sig"))
        # shape: {"العربية": [ {"ID": 27, "TITLE": category, "TEXT": category-json-url}, ... ]}
        cat_list: List[dict] = []
        if isinstance(top, dict):
            for v in top.values():
                if isinstance(v, list):
                    cat_list = v
                    break
        elif isinstance(top, list):
            cat_list = top
        # fetch all categories in parallel-ish sequence with polite pacing
        for cat in cat_list:
            cid = int(cat.get("ID") or 0)
            detail_url = cat.get("TEXT") or ""
            title = (cat.get("TITLE") or "").strip()
            if not detail_url or not cid:
                continue
            time.sleep(0.4)
            try:
                detail_raw = fetch(detail_url, timeout=60, binary=True)
                detail = json.loads(detail_raw.decode("utf-8-sig"))
            except (RuntimeError, ValueError):
                continue
            # shape: {"<category-title>": [ {ARABIC_TEXT, REPEAT, AUDIO, AL_ENSAA...}, ... ]}
            rows: List[dict] = []
            if isinstance(detail, dict):
                for v in detail.values():
                    if isinstance(v, list):
                        rows = v
                        break
            elif isinstance(detail, list):
                rows = detail
            if not rows:
                continue
            items_by_cat[cid] = [{"title": title, "items": rows}]
    except (RuntimeError, ValueError):
        print("    SKIP adhkar API; seeding curated fallback")

    # category list from the API (ID/TITLE) plus our fixed 7 canonical groups
    # canonical categories (workflow): morning, evening, after_prayer, sleep, wakeup, travel, daily
    canon_rows = list(ADHKAR_CATEGORY_MAP.items())
    for cid, (slug, titles) in canon_rows:
        cur.execute(
            "INSERT INTO adhkar_categories(id, slug, title_ar, titles_json, sort_order) VALUES(?,?,?,?,?)",
            (cid, slug, titles["ar"], json.dumps(titles, ensure_ascii=False), cid))
    # extra API categories start at id 100
    next_extra = 100
    inserted = 0
    for cid, cat_groups in items_by_cat.items():
        for feed_group in cat_groups:
            # map API category ids to canonical groups (hisnmuslim ids: 27=morning, 28=sleep, 1=wakeup ...)
            mapped = _map_zkr_to_category(cid)
            if mapped is None:
                mapped = (7, ADHKAR_CATEGORY_MAP[7])
            cat_id, group_entry = mapped
            slug, titles = group_entry
            if cat_id not in {c[0] for c in canon_rows}:
                # unknown category -> register extra
                cur.execute(
                    "INSERT INTO adhkar_categories(id, slug, title_ar, titles_json, sort_order) "
                    "VALUES(?,?,?,?,?)",
                    (next_extra, f"api_{cid}", feed_group.get("title", f"adhkar {cid}"),
                     json.dumps({"ar": feed_group.get("title", "")}, ensure_ascii=False), next_extra))
                cat_id = next_extra
                slug = f"api_{cid}"
                next_extra += 1
            order = 0
            for it in feed_group["items"]:
                order += 1
                text_ar = (it.get("ARABIC_TEXT") or it.get("AR_ABIC_TEXT") or it.get("AR_ABIC") or
                           it.get("TEXT") or "").strip()
                if not text_ar or text_ar.startswith("http"):
                    continue
                translit = (it.get("LANGUAGE_ARABIC_TRANSLATED_TEXT") or
                            it.get("AR_ENG_TEXT") or it.get("AR_ENG_LATIN") or "").strip() or None
                repeat = int(it.get("REPEAT") or it.get("AL_KOL") or 1)
                src = (it.get("AL_ENSAA") or it.get("REFERENCE") or "").strip() or None
                audio = (it.get("AUDIO") or it.get("AUDIO_URL") or "").strip() or None
                cur.execute(
                    "INSERT INTO adhkar_items(category_id, sort_order, text_ar, transliteration, "
                    "translations_json, reference_source, repeat_count, audio_rel_path) "
                    "VALUES(?,?,?,?,?,?,?,?)",
                    (cat_id, order, text_ar, translit,
                     json.dumps({"de": None, "en": None}, ensure_ascii=False), src, repeat,
                     audio))
                inserted += 1
    if inserted == 0:
        _seed_fallback_adhkar(cur)
        inserted = cur.execute("SELECT COUNT(*) FROM adhkar_items").fetchone()[0]
    print(f"  adhkar items inserted: {inserted}")


def _map_zkr_to_category(cid: int):
    """Map hisnmuslim category ID -> canonical (cat_id, (slug, titles)) group.
    Known ids: 27 morning&evening (split: odd ayah-index handled at UI), 28 sleep,
    1 wakeup, 45/46 after prayer, 41/42 travel; everything else -> daily (7)."""
    if cid == 27:
        return (1, ADHKAR_CATEGORY_MAP[1])   # morning
    if cid == 28:
        return (4, ADHKAR_CATEGORY_MAP[4])   # sleep (API: أذكار النوم)
    if cid == 1:
        return (5, ADHKAR_CATEGORY_MAP[5])   # wakeup (API: أذكار الاستيقاظ)
    if cid in (45, 46):
        return (3, ADHKAR_CATEGORY_MAP[3])   # after prayer
    if cid in (41, 42):
        return (6, ADHKAR_CATEGORY_MAP[6])   # travel
    return (7, ADHKAR_CATEGORY_MAP[7])       # everything else -> daily


def _seed_fallback_adhkar(cur) -> None:
    """Curated minimal set if API unreachable (kept verified/short)."""
    curated = [
        (1, "أَصْبَحْنَا وَأَصْبَحَ الْمُلْكُ لِلَّهِ وَالْحَمْدُ لِلَّهِ", None, 1,
         "Muslim 2723 / Hisn al-Muslim", 1),
        (2, "أَمْسَيْنَا وَأَمْسَى الْمُلْكُ لِلَّهِ وَالْحَمْدُ لِلَّهِ", None, 1,
         "Muslim 2723 / Hisn al-Muslim", 1),
        (3, "سُبْحَانَكَ اللَّهُمَّ وَبِحَمْدِكَ، لَا إِلَٰهَ إِلَّا أَنْتَ، أَسْتَغْفِرُكَ وَأَتُوبُ إِلَيْكَ", None, 1,
         "Tirmidhi 3433", 1),
        (4, "بِاسْمِكَ اللَّهُمَّ أَمُوتُ وَأَحْيَا", None, 1, "Bukhari 6324", 1),
        (5, "الْحَمْدُ لِلَّهِ الَّذِي أَحْيَانَا بَعْدَ مَا أَمَاتَنَا وَإِلَيْهِ النُّشُورُ", None, 1,
         "Bukhari 6312", 1),
        (6, "سُبْحَانَ اللَّهِ وَبِحَمْدِهِ، سُبْحَانَ اللَّهِ الْعَظِيمِ", None, 33,
         "Muslim 2691", 33),
    ]
    for cat_id, text_ar, translit, repeat, src, order in curated:
        slug = ADHKAR_CATEGORY_MAP[cat_id][0]
        cur.execute(
            "INSERT INTO adhkar_items(category_id, sort_order, text_ar, transliteration, "
            "translations_json, reference_source, repeat_count, audio_rel_path) VALUES(?,?,?,?,?,?,?,?)",
            (cat_id, order, text_ar, translit, json.dumps({"de": None, "en": None}), src, repeat,
             f"adhkar/{slug}/{order:03d}.mp3"))


def main() -> int:
    OUT_DB.parent.mkdir(parents=True, exist_ok=True)
    if OUT_DB.exists():
        OUT_DB.unlink()
    conn = sqlite3.connect(str(OUT_DB))
    conn.execute("PRAGMA foreign_keys=ON")
    conn.executescript("""
CREATE TABLE surahs(
  surah_number INTEGER PRIMARY KEY, name_ar TEXT NOT NULL, name_simple TEXT NOT NULL,
  names_json TEXT NOT NULL, revelation_place TEXT NOT NULL CHECK(revelation_place IN ('makkah','madinah')),
  ayah_count INTEGER NOT NULL, start_page INTEGER NOT NULL);

CREATE TABLE quran_ayahs(
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  surah_number INTEGER NOT NULL REFERENCES surahs(surah_number),
  ayah_number INTEGER NOT NULL, ayah_key TEXT UNIQUE NOT NULL,
  text_uthmani TEXT NOT NULL, text_simple TEXT NOT NULL DEFAULT '',
  page_number INTEGER NOT NULL CHECK(page_number BETWEEN 1 AND 604),
  juz_number INTEGER NOT NULL CHECK(juz_number BETWEEN 1 AND 30),
  hizb_quarter INTEGER NOT NULL CHECK(hizb_quarter BETWEEN 1 AND 240),
  sajda_type TEXT,
  UNIQUE(surah_number, ayah_number));

CREATE TABLE quran_translations(
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ayah_key TEXT NOT NULL REFERENCES quran_ayahs(ayah_key),
  lang_code TEXT NOT NULL, translator_name TEXT NOT NULL, text_translated TEXT NOT NULL,
  kind TEXT NOT NULL DEFAULT 'translation' CHECK(kind IN ('translation','transliteration')),
  UNIQUE(ayah_key, lang_code, translator_name, kind));

CREATE TABLE reciters(
  reciter_id TEXT PRIMARY KEY, name_ar TEXT NOT NULL, name_en TEXT NOT NULL,
  style TEXT, bitrate_kbps INTEGER DEFAULT 48, is_downloaded INTEGER NOT NULL DEFAULT 0);

CREATE TABLE quran_audio_segments(
  reciter_id TEXT NOT NULL REFERENCES reciters(reciter_id),
  ayah_key TEXT NOT NULL REFERENCES quran_ayahs(ayah_key),
  file_rel_path TEXT NOT NULL, start_ms INTEGER NOT NULL DEFAULT 0, end_ms INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY(reciter_id, ayah_key));

CREATE TABLE quran_bookmarks(
  id INTEGER PRIMARY KEY AUTOINCREMENT, label TEXT NOT NULL DEFAULT 'default',
  surah_number INTEGER NOT NULL, ayah_number INTEGER NOT NULL, page_number INTEGER NOT NULL,
  reciter_id TEXT, updated_at TEXT NOT NULL);

CREATE TABLE adhkar_categories(
  id INTEGER PRIMARY KEY AUTOINCREMENT, slug TEXT UNIQUE NOT NULL,
  title_ar TEXT NOT NULL, titles_json TEXT NOT NULL, sort_order INTEGER NOT NULL);

CREATE TABLE adhkar_items(
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  category_id INTEGER NOT NULL REFERENCES adhkar_categories(id),
  sort_order INTEGER NOT NULL, text_ar TEXT NOT NULL, transliteration TEXT,
  translations_json TEXT NOT NULL, reference_source TEXT,
  repeat_count INTEGER NOT NULL DEFAULT 1, audio_rel_path TEXT);

CREATE TABLE prayer_settings(
  id INTEGER PRIMARY KEY CHECK (id=1), latitude REAL, longitude REAL, city_name TEXT,
  method TEXT NOT NULL DEFAULT 'MWL', asr_juristic TEXT NOT NULL DEFAULT 'Standard',
  fajr_alert TEXT NOT NULL DEFAULT 'adhan', dhuhr_alert TEXT NOT NULL DEFAULT 'adhan',
  asr_alert TEXT NOT NULL DEFAULT 'adhan', maghrib_alert TEXT NOT NULL DEFAULT 'adhan',
  isha_alert TEXT NOT NULL DEFAULT 'adhan', selected_adhan TEXT NOT NULL DEFAULT 'adhan_makkah');

CREATE TABLE db_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
""")
    conn.execute("CREATE INDEX idx_ayahs_page ON quran_ayahs(page_number)")
    conn.execute("CREATE INDEX idx_ayahs_surah ON quran_ayahs(surah_number, ayah_number)")
    conn.execute("CREATE INDEX idx_ayahs_juz ON quran_ayahs(juz_number)")
    conn.execute("CREATE INDEX idx_trans_lang ON quran_translations(lang_code)")
    conn.execute("CREATE INDEX idx_adhkar_cat ON adhkar_items(category_id, sort_order)")

    build_quran(conn)
    # meaning translations (more languages addable modularly)
    build_translations(conn, [
        ("en.sahih", "en", "Sahih International"),
        ("de.aburida", "de", "Abu Rida"),
        ("tr.diyanet", "tr", "Diyanet Isleri"),
        ("fr.hamidullah", "fr", "Muhammad Hamidullah"),
        ("es.cortes", "es", "Julio Cortes"),
        ("ru.kuliev", "ru", "Elmir Kuliev"),
    ], kind="translation")
    # phonetic reading aids (transliteration) in latin+other scripts
    build_translations(conn, [
        ("en.transliteration", "en", "Transliteration (Latin)"),
        ("tr.transliteration", "tr", "Türkçe okunuş"),
        ("ru.transliteration", "ru", "Транслитерация"),
    ], kind="transliteration")
    build_reciters(conn)
    build_adhkar(conn)
    # default bookmark + prayer settings + adhan tone index
    conn.execute("INSERT INTO quran_bookmarks(label, surah_number, ayah_number, page_number, updated_at) "
                 "VALUES('default', 1, 1, 1, '2026-12-06T00:00:00Z')")
    conn.execute("INSERT INTO prayer_settings(id, method) VALUES(1, 'MWL')")
    # preinstalled adhan/tone registry into db_meta — device downloads these on first run
    # via setup/package_manager.py into /var/lib/liveflow/user_data/audio/; media_player.py
    # resolves paths in this order: user_data/audio/ -> /opt/liveflow/app/audio/ -> URL stream.
    for k, v in {
        "tone_adhan_makkah": "audio/adhan/adhan_makkah.mp3",
        "tone_adhan_madinah": "audio/adhan/adhan_madinah.mp3",
        "tone_short": "audio/tones/tone_short.mp3",
        "tone_long_calm": "audio/tones/tone_long_calm.mp3",
        "source_edition": "alquran.cloud quran-uthmani (Tanzil.net verified)",
        "source_adhkar": "hisnmuslim.com API (Hisn al-Muslim)",
        "audio_policy": "NO audio blobs inside this DB. Segments carry file_rel_path only; "
                        "device fetches on demand (per reciter/surah) via setup/package_manager.py "
                        "and caches under user_data/quran/audio/<reciter_id>/<surah>/; "
                        "adhkar audio_rel_path holds an URL until downloaded; "
                        "media_player.py plays via mpv/ALSA with soft-limiter.",
        "built_with": "tools/build_sacred_dbs.py",
    }.items():
        conn.execute("INSERT INTO db_meta(key, value) VALUES(?,?)", (k, v))
    conn.commit()
    conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    conn.execute("PRAGMA journal_mode=WAL")
    conn.commit()

    stats = {
        "surahs": conn.execute("SELECT COUNT(*) FROM surahs").fetchone()[0],
        "ayahs": conn.execute("SELECT COUNT(*) FROM quran_ayahs").fetchone()[0],
        "pages": conn.execute("SELECT COUNT(DISTINCT page_number) FROM quran_ayahs").fetchone()[0],
        "translations": conn.execute("SELECT COUNT(DISTINCT lang_code || translator_name) FROM quran_translations WHERE kind='translation'").fetchone()[0],
        "transliterations": conn.execute("SELECT COUNT(DISTINCT lang_code || translator_name) FROM quran_translations WHERE kind='transliteration'").fetchone()[0],
        "reciters": conn.execute("SELECT COUNT(*) FROM reciters").fetchone()[0],
        "audio_segments": conn.execute("SELECT COUNT(*) FROM quran_audio_segments").fetchone()[0],
        "adhkar_categories": conn.execute("SELECT COUNT(*) FROM adhkar_categories").fetchone()[0],
        "adhkar_items": conn.execute("SELECT COUNT(*) FROM adhkar_items").fetchone()[0],
        "size_bytes": OUT_DB.stat().st_size,
    }
    print("sacred_islam.db built:", stats)
    conn.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
