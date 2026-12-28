#!/usr/bin/env python3
"""Build a standalone Adhkar translation DB for one language from the
Hisn al-Muslim API (hisnmuslim.com). Matching against the base DB's
adhkar_items is by normalized Arabic text only; items without a certain
match stay empty (no row) and are counted in the report — nothing is
force-assigned.

Contract:
  build_adhkar_lang.py --lang <code> [--base-db PATH] [--staging-dir PATH]
Source: https://www.hisnmuslim.com/api/<lang>/husn_<lang>.json (category
index; each category links a TEXT json with ARABIC_TEXT + TRANSLATED_TEXT).
Output: <staging>/adhkar.<lang>/adhkar.<lang>.db + report.md
Exit code 4 if the source index is unavailable (HTTP != 200).
"""
import argparse, hashlib, json, os, re, sqlite3, sys, urllib.request, urllib.error

BASE_DEFAULT = os.path.expanduser("~/workspace/.scratch/i18n-audit/storage/sacred_islam.db")
STAGING_DEFAULT = os.path.expanduser("~/workspace/liveflow-lang-staging")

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

def fetch(url):
    req = urllib.request.Request(url, headers={"User-Agent": "liveflow-langpacks/1.0"})
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.status, r.read()

def fetch_json(url):
    status, raw = fetch(url)
    return status, json.loads(raw.decode("utf-8-sig"))

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--lang", required=True)
    ap.add_argument("--base-db", default=BASE_DEFAULT)
    ap.add_argument("--staging-dir", default=STAGING_DEFAULT)
    a = ap.parse_args()

    index_url = f"https://www.hisnmuslim.com/api/{a.lang}/husn_{a.lang}.json"
    try:
        status, index = fetch_json(index_url)
    except urllib.error.HTTPError as e:
        print(f"UNAVAILABLE {a.lang}: GET {index_url} -> HTTP {e.code}")
        return 4
    except Exception as e:
        print(f"UNAVAILABLE {a.lang}: GET {index_url} -> {type(e).__name__}: {e}")
        return 4
    if status != 200:
        print(f"UNAVAILABLE {a.lang}: GET {index_url} -> HTTP {status}")
        return 4
    categories = next(iter(index.values()))
    # pool of source items: normalized arabic -> translated text
    pool = {}
    cat_fetch_errors = []
    for cat in categories:
        turl = cat.get("TEXT")
        if not turl:
            continue
        try:
            _, payload = fetch_json(turl)
        except Exception as e:
            cat_fetch_errors.append(f"{turl}: {e}")
            continue
        for items in payload.values():
            for it in items:
                ar = it.get("ARABIC_TEXT", "")
                tr = (it.get("TRANSLATED_TEXT") or "").strip()
                key = normalize(ar)
                if key and tr:
                    pool.setdefault(key, tr)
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
    meta = {"source": "hisnmuslim.com API (Hisn al-Muslim)", "source_index_url": index_url,
            "lang_code": a.lang, "built_with": "tools/langpacks/build_adhkar_lang.py",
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
        f.write(f"# Adhkar language pack: {a.lang}\n\n- Source: {index_url} (Hisn al-Muslim API)\n- Source categories fetched: {len(categories)}; pool of translated items: {len(pool)}\n- Base items: {total}; matched: {len(matched)} ({rate:.1f}%); unmatched (left empty, no row): {len(unmatched)}\n- Unmatched item_ids: {', '.join(str(i) for i,_,_ in unmatched) or '—'}\n- Category titles written: {len(title_rows)}/7 (from base titles_json)\n- Category fetch errors: {cat_fetch_errors or 'none'}\n- integrity_check: {ic}\n- DB: `adhkar.{a.lang}.db` — {len(blob)} bytes — SHA-256 `{sha}`\n\n## Samples (first 80 chars)\n\n")
        for i, t in samples:
            f.write(f"- item `{i}`: {t}\n")
    print(f"OK {a.lang} matched={len(matched)}/{total} ({rate:.1f}%) titles={len(title_rows)} size={len(blob)} sha256={sha}")
    return 0

if __name__ == "__main__":
    sys.exit(main())
