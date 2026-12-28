#!/usr/bin/env python3
"""Build a standalone Quran translation DB for one language from an open
alquran.cloud edition. Never machine-translates: the text comes verbatim
from the named edition.

Contract:
  build_quran_lang.py --lang <code> --edition <alquran-cloud-edition-id>
                      [--base-db PATH] [--staging-dir PATH]

Output: <staging>/quran.<lang>/quran.<lang>.db + report.md + .verified marker
(resume: an existing verified artifact with the same edition hash is reused).
"""
import argparse, hashlib, json, os, sqlite3, sys, urllib.request

BASE_DEFAULT = os.path.expanduser("~/.scratch/i18n-audit/storage/sacred_islam.db") \
    if os.path.exists(os.path.expanduser("~/.scratch/i18n-audit/storage/sacred_islam.db")) \
    else os.path.expanduser("~/workspace/.scratch/i18n-audit/storage/sacred_islam.db")
STAGING_DEFAULT = os.path.expanduser("~/workspace/liveflow-lang-staging")
SAMPLE_KEYS = ["1:1","1:7","2:255","2:286","3:139","4:34","5:3","6:59","7:54","9:129",
               "11:6","12:4","14:34","18:109","24:35","33:56","36:58","40:60","55:13",
               "67:1","78:1","93:1","99:7","112:1","114:6"]

SCHEMA = """CREATE TABLE quran_translations(
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ayah_key TEXT NOT NULL,
  lang_code TEXT NOT NULL, translator_name TEXT NOT NULL, text_translated TEXT NOT NULL,
  kind TEXT NOT NULL DEFAULT 'translation' CHECK(kind IN ('translation','transliteration')),
  UNIQUE(ayah_key, lang_code, translator_name, kind))"""

def fetch(url):
    req = urllib.request.Request(url, headers={"User-Agent": "liveflow-langpacks/1.0"})
    with urllib.request.urlopen(req, timeout=120) as r:
        return r.read()

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--lang", required=True)
    ap.add_argument("--edition", required=True)
    ap.add_argument("--base-db", default=BASE_DEFAULT)
    ap.add_argument("--staging-dir", default=STAGING_DEFAULT)
    a = ap.parse_args()

    outdir = os.path.join(a.staging_dir, f"quran.{a.lang}")
    os.makedirs(outdir, exist_ok=True)
    dbpath = os.path.join(outdir, f"quran.{a.lang}.db")
    marker = os.path.join(outdir, ".verified")
    report = os.path.join(outdir, "report.md")

    base = sqlite3.connect(f"file:{a.base_db}?mode=ro", uri=True)
    base_keys = [r[0] for r in base.execute("SELECT ayah_key FROM quran_ayahs ORDER BY surah_number, ayah_number")]
    base.close()
    assert len(base_keys) == 6236, len(base_keys)

    url = f"https://api.alquran.cloud/v1/quran/{a.edition}"
    raw = fetch(url)
    edition_hash = hashlib.sha256(raw).hexdigest()
    payload = json.loads(raw.decode("utf-8"))
    if payload.get("code") != 200:
        print(f"FAIL edition {a.edition}: API code {payload.get('code')} status {payload.get('status')} data={payload.get('data')}")
        return 2
    data = payload["data"]
    ed = data["edition"]
    # alquran.cloud silently falls back to the Arabic Uthmani edition
    # (HTTP 200!) for unknown edition IDs. Refuse anything that is not
    # exactly the requested translation edition.
    if ed.get("identifier") != a.edition or ed.get("language") != a.lang or ed.get("type") not in ("translation", "transliteration"):
        print(f"FAIL {a.lang}: edition mismatch — requested {a.edition}, API returned identifier={ed.get('identifier')} language={ed.get('language')} type={ed.get('type')} (silent Uthmani fallback or wrong edition); NOT building")
        return 5
    translator = ed.get("englishName")
    if not translator or translator == "Unknown":
        translator = ed.get("name") or a.edition

    # resume check
    if os.path.exists(marker) and os.path.exists(dbpath):
        m = dict(l.split("=",1) for l in open(marker).read().splitlines() if "=" in l)
        if m.get("edition") == a.edition and m.get("edition_sha256") == edition_hash:
            print(f"RESUME-SKIP {a.lang}: verified artifact exists (db sha {m.get('db_sha256','')[:16]}...)")
            return 0

    texts = {}
    for surah in data["surahs"]:
        for ayah in surah["ayahs"]:
            key = f"{surah['number']}:{ayah['numberInSurah']}"
            texts[key] = ayah["text"]
    missing = [k for k in base_keys if k not in texts]
    extra = [k for k in texts if k not in set(base_keys)]
    empty = [k for k in base_keys if k in texts and not texts[k].strip()]
    if missing or extra or empty or len(texts) != 6236:
        print(f"FAIL {a.lang}: fetched={len(texts)} missing={len(missing)} extra={len(extra)} empty={len(empty)}")
        return 3

    if os.path.exists(dbpath):
        os.remove(dbpath)
    db = sqlite3.connect(dbpath)
    db.execute(SCHEMA)
    db.execute("CREATE TABLE db_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)")
    db.executemany(
        "INSERT INTO quran_translations(ayah_key, lang_code, translator_name, text_translated, kind) VALUES (?,?,?,?, 'translation')",
        [(k, a.lang, translator, texts[k]) for k in base_keys])
    meta = {"source_edition": a.edition, "translator": translator,
            "built_with": "tools/langpacks/build_quran_lang.py",
            "ayah_count": "6236", "lang_code": a.lang,
            "source_url": url, "edition_json_sha256": edition_hash}
    db.executemany("INSERT INTO db_meta VALUES (?,?)", sorted(meta.items()))
    db.commit()
    ic = db.execute("PRAGMA integrity_check").fetchone()[0]
    count = db.execute("SELECT COUNT(*) FROM quran_translations").fetchone()[0]
    samples = db.execute("SELECT ayah_key, substr(text_translated,1,80) FROM quran_translations WHERE ayah_key IN (%s) ORDER BY ayah_key" % ",".join("?"*len(SAMPLE_KEYS)), SAMPLE_KEYS).fetchall()
    db.close()
    assert ic == "ok" and count == 6236, (ic, count)
    blob = open(dbpath, "rb").read()
    sha = hashlib.sha256(blob).hexdigest()
    with open(marker, "w") as f:
        f.write(f"edition={a.edition}\nedition_sha256={edition_hash}\ndb_sha256={sha}\n")
    with open(report, "w", encoding="utf-8") as f:
        f.write(f"# Quran language pack: {a.lang}\n\n- Edition: `{a.edition}` (alquran.cloud)\n- Translator (edition metadata): {translator}\n- Source URL: {url}\n- Edition JSON SHA-256: `{edition_hash}`\n- Ayahs: {count} (integrity_check: {ic})\n- DB: `quran.{a.lang}.db` — {len(blob)} bytes — SHA-256 `{sha}`\n\n## Samples (first 80 chars)\n\n")
        for k, t in samples:
            f.write(f"- `{k}`: {t}\n")
    print(f"OK {a.lang} edition={a.edition} translator={translator} rows={count} size={len(blob)} sha256={sha}")
    return 0

if __name__ == "__main__":
    sys.exit(main())
