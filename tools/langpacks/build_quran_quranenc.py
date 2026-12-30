#!/usr/bin/env python3
"""Build a standalone Quran translation DB for one language from a
QuranEnc (quranenc.com) translation edition. Sibling of
build_quran_lang.py with the identical output contract; used for
languages alquran.cloud does not carry.

QuranEnc terms of re-publishing (https://quranenc.com/en/home/about):
contents of the translations can be downloaded and re-published if
(1) no modification, addition, or deletion of the content,
(2) the publisher and the source (QuranEnc.com) are clearly referred to,
(3) the version number is mentioned when re-publishing,
(4) notes on the translation are notified to QuranEnc.com,
(5) the translation is updated according to the latest source version,
(6) no inappropriate advertisements are shown with the translations.
This tool therefore stores the translation text VERBATIM (the separate
QuranEnc footnotes field is not part of the text and is not stored),
and records publisher, source URL, translation version and the license
terms in db_meta.

Contract:
  build_quran_quranenc.py --lang <code> --key <quranenc-translation-key>
                          --translator <name> --version <x.y.z>
                          [--base-db PATH] [--staging-dir PATH]

Input: GET https://quranenc.com/api/v1/translation/sura/<key>/<1..114>
Output: <staging>/quran.<lang>/quran.<lang>.db + report.md + .verified
        + source_quranenc.json (combined raw source, for auditability)
Strict checks (same spirit as build_quran_lang.py): every one of the
6,236 base ayah_keys exactly once, no empty texts, otherwise abort.
Never machine-translates.
"""
import argparse, hashlib, json, os, sqlite3, sys, urllib.request

BASE_DEFAULT = os.path.expanduser("~/workspace/.scratch/i18n-audit/storage/sacred_islam.db")
STAGING_DEFAULT = os.path.expanduser("~/workspace/liveflow-lang-staging")
SAMPLE_KEYS = ["1:1","1:7","2:255","2:286","3:139","4:34","5:3","6:59","7:54","9:129",
               "11:6","12:4","14:34","18:109","24:35","33:56","36:58","40:60","55:13",
               "67:1","78:1","93:1","99:7","112:1","114:6"]
LICENSE = ("QuranEnc terms of re-publishing (quranenc.com/en/home/about): "
           "re-publishing allowed with no modification/addition/deletion of the content, "
           "clear reference to the publisher and the source (QuranEnc.com), version number "
           "mentioned, notes notified to QuranEnc.com, updates to the latest version, "
           "no inappropriate advertisements.")
PUBLISHER = "Rowwad Translation Center (via QuranEnc.com)"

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
    ap.add_argument("--key", required=True, help="QuranEnc translation key, e.g. ukrainian_yakubovych")
    ap.add_argument("--translator", required=True, help="Translator name as on the QuranEnc browse page")
    ap.add_argument("--version", required=True, help="Translation version as on the QuranEnc browse page")
    ap.add_argument("--base-db", default=BASE_DEFAULT)
    ap.add_argument("--staging-dir", default=STAGING_DEFAULT)
    a = ap.parse_args()

    outdir = os.path.join(a.staging_dir, f"quran.{a.lang}")
    os.makedirs(outdir, exist_ok=True)
    dbpath = os.path.join(outdir, f"quran.{a.lang}.db")
    marker = os.path.join(outdir, ".verified")
    report = os.path.join(outdir, "report.md")
    srcpath = os.path.join(outdir, "source_quranenc.json")

    base = sqlite3.connect(f"file:{a.base_db}?mode=ro", uri=True)
    base_keys = [r[0] for r in base.execute("SELECT ayah_key FROM quran_ayahs ORDER BY surah_number, ayah_number")]
    base.close()
    assert len(base_keys) == 6236, len(base_keys)

    # Fetch all 114 suras; keep the raw per-sura payloads as the auditable source file.
    combined = {}
    texts = {}
    for sura in range(1, 115):
        url = f"https://quranenc.com/api/v1/translation/sura/{a.key}/{sura}"
        payload = json.loads(fetch(url).decode("utf-8"))
        result = payload.get("result")
        if not result:
            print(f"FAIL {a.lang}: sura {sura}: empty result from QuranEnc (unknown key?)")
            return 5
        combined[str(sura)] = payload
        for ayah in result:
            if ayah.get("sura") != str(sura):
                print(f"FAIL {a.lang}: sura mismatch in payload for sura {sura}")
                return 5
            key = f"{ayah['sura']}:{ayah['aya']}"
            if key in texts:
                print(f"FAIL {a.lang}: duplicate ayah {key}")
                return 3
            texts[key] = ayah["translation"]
    src_blob = json.dumps(combined, ensure_ascii=False, sort_keys=True).encode("utf-8")
    source_hash = hashlib.sha256(src_blob).hexdigest()
    with open(srcpath, "wb") as f:
        f.write(src_blob)

    missing = [k for k in base_keys if k not in texts]
    extra = [k for k in texts if k not in set(base_keys)]
    empty = [k for k in base_keys if k in texts and not texts[k].strip()]
    if missing or extra or empty or len(texts) != 6236:
        print(f"FAIL {a.lang}: fetched={len(texts)} missing={len(missing)} extra={len(extra)} empty={len(empty)}")
        return 3

    # resume check
    if os.path.exists(marker) and os.path.exists(dbpath):
        m = dict(l.split("=", 1) for l in open(marker).read().splitlines() if "=" in l)
        if m.get("edition") == f"quranenc:{a.key}" and m.get("edition_sha256") == source_hash:
            print(f"RESUME-SKIP {a.lang}: verified artifact exists (db sha {m.get('db_sha256','')[:16]}...)")
            return 0

    if os.path.exists(dbpath):
        os.remove(dbpath)
    db = sqlite3.connect(dbpath)
    db.execute(SCHEMA)
    db.execute("CREATE TABLE db_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)")
    db.executemany(
        "INSERT INTO quran_translations(ayah_key, lang_code, translator_name, text_translated, kind) VALUES (?,?,?,?, 'translation')",
        [(k, a.lang, a.translator, texts[k]) for k in base_keys])
    source_url = f"https://quranenc.com/api/v1/translation/sura/{a.key}/{{sura}}"
    meta = {"source_edition": f"quranenc:{a.key}", "translator": a.translator,
            "built_with": "tools/langpacks/build_quran_quranenc.py",
            "ayah_count": "6236", "lang_code": a.lang,
            "source_url": source_url, "edition_json_sha256": source_hash,
            "source_version": a.version, "publisher": PUBLISHER,
            "license": LICENSE}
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
        f.write(f"edition=quranenc:{a.key}\nedition_sha256={source_hash}\ndb_sha256={sha}\n")
    with open(report, "w", encoding="utf-8") as f:
        f.write(f"# Quran language pack: {a.lang}\n\n- Edition: `quranenc:{a.key}` (QuranEnc.com)\n- Translator: {a.translator}\n- Publisher: {PUBLISHER}\n- Translation version: {a.version}\n- Source URL: {source_url}\n- License: {LICENSE}\n- Source JSON (combined, source_quranenc.json) SHA-256: `{source_hash}`\n- Ayahs: {count} (integrity_check: {ic})\n- DB: `quran.{a.lang}.db` — {len(blob)} bytes — SHA-256 `{sha}`\n\n## Samples (first 80 chars)\n\n")
        for k, t in samples:
            f.write(f"- `{k}`: {t}\n")
    print(f"OK {a.lang} edition=quranenc:{a.key} translator={a.translator} rows={count} size={len(blob)} sha256={sha}")
    return 0

if __name__ == "__main__":
    sys.exit(main())
