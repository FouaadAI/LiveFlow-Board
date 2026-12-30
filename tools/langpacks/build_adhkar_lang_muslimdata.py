#!/usr/bin/env python3
"""Build a standalone Adhkar translation DB for one language from the
MuslimData project database (kosratdev/muslim-data-ios / muslim-data-android,
Apache License 2.0). This is a SECOND, separate source adapter next to
build_adhkar_lang.py (hisnmuslim.com API); the Hisn path stays unchanged.

MuslimData ships the Hisn al-Muslim azkars (287 items) with translations
in ar, ckb, ckb_BADINI, en, fa and ru in its bundled SQLite DB
(muslim_db_v*.db, tables azkar_item / azkar_item_translation).
Matching against the base DB's adhkar_items is by normalized Arabic text
only (same normalization as build_adhkar_lang.py); items without a certain
match stay empty (no row) and are counted in the report.

Contract:
  build_adhkar_lang_muslimdata.py --lang <code> --source-db PATH
                                  [--base-db PATH] [--staging-dir PATH]
Output: <staging>/adhkar.<lang>/adhkar.<lang>.db + report.md
Exit code 4 if the source DB has no translations for the language.
"""
import argparse, hashlib, json, os, re, sqlite3, sys

BASE_DEFAULT = os.path.expanduser("~/workspace/.scratch/i18n-audit/storage/sacred_islam.db")
STAGING_DEFAULT = os.path.expanduser("~/workspace/liveflow-lang-staging")
SOURCE_URL = "https://github.com/kosratdev/muslim-data-ios"
SOURCE_LICENSE = "Apache License 2.0"

DIACRITICS = re.compile(r"[ً-ٰٟـ]")
DECOR = re.compile(r"[﴿﴾\(\)\*«»\"'.,;:!?؟،؛\-–—/\\|]+")

def normalize(s):
    if not s:
        return ""
    s = DIACRITICS.sub("", s)
    s = s.replace("إ", "ا").replace("أ", "ا").replace("آ", "ا").replace("ٱ", "ا")
    s = s.replace("ى", "ي").replace("ة", "ه").replace("ؤ", "و").replace("ئ", "ي")
    s = DECOR.sub(" ", s)
    return re.sub(r"\s+", " ", s).strip()

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--lang", required=True)
    ap.add_argument("--source-db", required=True)
    ap.add_argument("--base-db", default=BASE_DEFAULT)
    ap.add_argument("--staging-dir", default=STAGING_DEFAULT)
    a = ap.parse_args()

    src = sqlite3.connect(f"file:{a.source_db}?mode=ro", uri=True)
    langs = [r[0] for r in src.execute("SELECT DISTINCT language FROM azkar_item_translation")]
    if a.lang not in langs:
        print(f"UNAVAILABLE {a.lang}: MuslimData source languages are {langs}")
        return 4
    pool = {}
    for ar, tr in src.execute(
        "SELECT i.item, t.item_translation FROM azkar_item i "
        "JOIN azkar_item_translation t ON t.item_id = i._id WHERE t.language = ?",
        (a.lang,)):
        tr = (tr or "").strip()
        key = normalize(ar)
        if key and tr:
            pool.setdefault(key, tr)
    src.close()

    base = sqlite3.connect(f"file:{a.base_db}?mode=ro", uri=True)
    items = base.execute("SELECT id, category_id, text_ar FROM adhkar_items ORDER BY category_id, sort_order, id").fetchall()
    cats = base.execute("SELECT id, titles_json FROM adhkar_categories ORDER BY id").fetchall()
    base.close()

    matched, unmatched = [], []
    for item_id, cat_id, text_ar in items:
        tr = pool.get(normalize(text_ar))
        (matched if tr else unmatched).append((item_id, cat_id, tr))

    outdir = os.path.join(a.staging_dir, f"adhkar.{a.lang}")
    os.makedirs(outdir, exist_ok=True)
    dbpath = os.path.join(outdir, f"adhkar.{a.lang}.db")
    if os.path.exists(dbpath):
        os.remove(dbpath)
    db = sqlite3.connect(dbpath)
    db.execute("CREATE TABLE adhkar_translations(item_id INTEGER PRIMARY KEY, lang_code TEXT, text TEXT, transliteration TEXT)")
    db.execute("CREATE TABLE adhkar_category_titles(category_id INTEGER PRIMARY KEY, lang_code TEXT, title TEXT)")
    db.execute("CREATE TABLE db_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)")
    db.executemany("INSERT INTO adhkar_translations(item_id, lang_code, text, transliteration) VALUES (?,?,?,NULL)",
                   [(i, a.lang, t) for i, _, t in matched])
    title_rows = []
    for cat_id, titles_json in cats:
        try:
            titles = json.loads(titles_json)
        except Exception:
            titles = {}
        if titles.get(a.lang):
            title_rows.append((cat_id, a.lang, titles[a.lang]))
    db.executemany("INSERT INTO adhkar_category_titles VALUES (?,?,?)", title_rows)
    total = len(items)
    meta = {"source": "MuslimData project (Hisn al-Muslim azkars, bundled SQLite DB)",
            "source_url": SOURCE_URL,
            "source_db_file": os.path.basename(a.source_db),
            "license": SOURCE_LICENSE,
            "translator": "not named in source (MuslimData project)",
            "lang_code": a.lang, "built_with": "tools/langpacks/build_adhkar_lang_muslimdata.py",
            "base_items": str(total), "matched_items": str(len(matched)),
            "category_titles_from": "base DB adhkar_categories.titles_json"}
    db.executemany("INSERT INTO db_meta VALUES (?,?)", sorted(meta.items()))
    db.commit()
    ic = db.execute("PRAGMA integrity_check").fetchone()[0]
    count = db.execute("SELECT COUNT(*) FROM adhkar_translations").fetchone()[0]
    samples = db.execute("SELECT item_id, substr(text,1,80) FROM adhkar_translations ORDER BY item_id LIMIT 25").fetchall()
    db.close()
    assert ic == "ok"
    blob = open(dbpath, "rb").read()
    sha = hashlib.sha256(blob).hexdigest()
    rate = 100.0 * len(matched) / total if total else 0.0
    with open(os.path.join(outdir, "report.md"), "w", encoding="utf-8") as f:
        f.write(f"# Adhkar language pack: {a.lang}\n\n- Source: MuslimData project ({SOURCE_URL}), bundled DB `{os.path.basename(a.source_db)}`, license {SOURCE_LICENSE}\n- Source pool of translated items: {len(pool)}\n- Base items: {total}; matched: {len(matched)} ({rate:.1f}%); unmatched (left empty, no row): {len(unmatched)}\n- Unmatched item_ids: {', '.join(str(i) for i,_,_ in unmatched) or '—'}\n- Category titles written: {len(title_rows)}/7 (from base titles_json)\n- integrity_check: {ic}\n- DB: `adhkar.{a.lang}.db` — {len(blob)} bytes — SHA-256 `{sha}`\n\n## Samples (first 80 chars)\n\n")
        for i, t in samples:
            f.write(f"- item `{i}`: {t}\n")
    print(f"OK {a.lang} matched={len(matched)}/{total} ({rate:.1f}%) titles={len(title_rows)} size={len(blob)} sha256={sha}")
    return 0

if __name__ == "__main__":
    sys.exit(main())
