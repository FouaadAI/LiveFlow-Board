#!/usr/bin/env python3
"""Complete kids_vocabulary for languages missing concepts, using the
curated table data/kids_missing_concepts.json. Base rows are copied
unchanged; curated rows are added. Builds one standalone DB per language
with ALL 73 rows of that language.

Contract:
  build_kids_lang.py [--base-db PATH] [--staging-dir PATH] [--data PATH]
                     [--langs bg,bn,...]   (default: all incomplete languages)
Output per language: <staging>/kids.<lang>/kids.<lang>.db + report.md
"""
import argparse, hashlib, json, os, sqlite3, sys

BASE_DEFAULT = os.path.expanduser("~/workspace/.scratch/i18n-audit/storage/kids_learn.db")
STAGING_DEFAULT = os.path.expanduser("~/workspace/liveflow-lang-staging")
SCHEMA = """CREATE TABLE kids_vocabulary(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        concept_key TEXT NOT NULL,
        category TEXT NOT NULL,
        emoji_char TEXT,
        asset_path TEXT,
        lang_code TEXT NOT NULL,
        word TEXT NOT NULL,
        article TEXT,
        syllabified TEXT,
        tts_text TEXT NOT NULL,
        UNIQUE(concept_key, lang_code))"""

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-db", default=BASE_DEFAULT)
    ap.add_argument("--staging-dir", default=STAGING_DEFAULT)
    ap.add_argument("--data", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "data", "kids_missing_concepts.json"))
    ap.add_argument("--langs", default="")
    a = ap.parse_args()
    curated = json.load(open(a.data, encoding="utf-8"))
    base = sqlite3.connect(f"file:{a.base_db}?mode=ro", uri=True)
    all_concepts = sorted(r[0] for r in base.execute("SELECT DISTINCT concept_key FROM kids_vocabulary"))
    assert len(all_concepts) == 73
    concept_info = {r[0]: (r[1], r[2]) for r in base.execute("SELECT concept_key, category, emoji_char FROM kids_vocabulary GROUP BY concept_key")}
    langs = [l for (l,) in base.execute("SELECT DISTINCT lang_code FROM kids_vocabulary ORDER BY lang_code")]
    targets = [l.strip() for l in a.langs.split(",") if l.strip()] or None
    results = []
    for lang in langs:
        rows = base.execute("SELECT concept_key, category, emoji_char, asset_path, lang_code, word, article, syllabified, tts_text FROM kids_vocabulary WHERE lang_code=? ORDER BY concept_key", (lang,)).fetchall()
        have = {r[0] for r in rows}
        missing = [c for c in all_concepts if c not in have]
        if not missing:
            continue
        if targets and lang not in targets:
            continue
        added = []
        for ck in missing:
            entry = curated.get(ck, {}).get(lang)
            if not entry:
                print(f"FAIL {lang}: no curated entry for {ck}")
                return 2
            cat, emoji = concept_info[ck]
            added.append((ck, cat, emoji, None, lang, entry["word"], entry.get("article"), entry.get("syllabified"), entry.get("tts_text") or entry["word"]))
        outdir = os.path.join(a.staging_dir, f"kids.{lang}")
        os.makedirs(outdir, exist_ok=True)
        dbpath = os.path.join(outdir, f"kids.{lang}.db")
        if os.path.exists(dbpath):
            os.remove(dbpath)
        db = sqlite3.connect(dbpath)
        db.execute(SCHEMA)
        db.execute("CREATE TABLE db_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)")
        db.executemany("INSERT INTO kids_vocabulary(concept_key, category, emoji_char, asset_path, lang_code, word, article, syllabified, tts_text) VALUES (?,?,?,?,?,?,?,?,?)", rows + added)
        meta = {"db": "kids_learn (language pack)", "lang_code": lang, "concepts": "73",
                "completed_by": "tools/langpacks curated table",
                "curated_source": "tools/langpacks/data/kids_missing_concepts.json",
                "built_with": "tools/langpacks/build_kids_lang.py",
                "base_rows": str(len(rows)), "added_rows": str(len(added))}
        db.executemany("INSERT INTO db_meta VALUES (?,?)", sorted(meta.items()))
        db.commit()
        ic = db.execute("PRAGMA integrity_check").fetchone()[0]
        count = db.execute("SELECT COUNT(*) FROM kids_vocabulary").fetchone()[0]
        empty = db.execute("SELECT COUNT(*) FROM kids_vocabulary WHERE word IS NULL OR trim(word)=''").fetchone()[0]
        samples = db.execute("SELECT concept_key, word, article FROM kids_vocabulary WHERE concept_key IN (SELECT concept_key FROM kids_vocabulary ORDER BY concept_key) ORDER BY concept_key").fetchall()
        db.close()
        assert ic == "ok" and count == 73 and empty == 0, (lang, ic, count, empty)
        blob = open(dbpath, "rb").read()
        sha = hashlib.sha256(blob).hexdigest()
        with open(os.path.join(outdir, "report.md"), "w", encoding="utf-8") as f:
            f.write(f"# Kids language pack: {lang}\n\n- Rows: {count}/73 (base {len(rows)} + curated {len(added)})\n- Added concepts: {', '.join(m for m in missing)}\n- integrity_check: {ic}; empty words: {empty}\n- DB: `kids.{lang}.db` — {len(blob)} bytes — SHA-256 `{sha}`\n\n## Added rows\n\n")
            for r in added:
                f.write(f"- `{r[0]}`: {r[6] + ' ' if r[6] else ''}{r[5]}\n")
        results.append((lang, len(rows), len(added), len(blob), sha))
        print(f"OK {lang} base={len(rows)} added={len(added)} total={count} size={len(blob)} sha256={sha}")
    base.close()
    print(f"DONE languages={len(results)}")
    return 0

if __name__ == "__main__":
    sys.exit(main())
