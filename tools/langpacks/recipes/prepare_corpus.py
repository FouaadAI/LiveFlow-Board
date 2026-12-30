#!/usr/bin/env python3
"""(a) Canonical corpus preparation for the recipe pipeline.

Contract:
  prepare_corpus.py [--base-db PATH] [--out-dir DIR]
Reads the base recipes.db read-only, normalises HTML entities (Turkish
source contains &Ouml; etc.), checks dedup (canonical_slug / id uniqueness,
cross-corpus slug overlap en/tr/it), and exports the canonical corpus as
JSONL (one recipe per line, stable canonical order = ORDER BY canonical_slug)
plus corpus_stats.json (counts, unique segments, char/token estimates).

Outputs (default ~/workspace/liveflow-lang-staging/recipes-corpus/):
  canonical_recipes.jsonl, corpus_stats.json
The SHA-256 of canonical_recipes.jsonl is the source hash used by every
later stage (state files refuse to mix source states).
"""
import argparse, collections, json, os, sqlite3, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import recipe_from_row, canonical_json, sha256_file, atomic_write, free_text_segments, protect

BASE_DEFAULT = os.path.expanduser("~/workspace/.scratch/i18n-audit/storage/recipes.db")
OUT_DEFAULT = os.path.expanduser("~/workspace/liveflow-lang-staging/recipes-corpus")

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-db", default=BASE_DEFAULT)
    ap.add_argument("--out-dir", default=OUT_DEFAULT)
    a = ap.parse_args()
    os.makedirs(a.out_dir, exist_ok=True)
    db = sqlite3.connect(f"file:{a.base_db}?mode=ro", uri=True)
    db.row_factory = sqlite3.Row
    rows = db.execute("SELECT * FROM recipes ORDER BY canonical_slug").fetchall()
    aliases = db.execute("SELECT recipe_id, lang_code, alias_title FROM recipe_aliases ORDER BY recipe_id, alias_title").fetchall()
    db.close()

    slugs = [r["canonical_slug"] for r in rows]
    ids = [r["id"] for r in rows]
    assert len(slugs) == len(set(slugs)), "duplicate canonical_slug!"
    assert len(ids) == len(set(ids)), "duplicate id!"
    by_lang = collections.defaultdict(set)
    for r in rows:
        by_lang[r["lang_code"]].add(r["canonical_slug"])
    langs = sorted(by_lang)
    overlap = {}
    for i, l1 in enumerate(langs):
        for l2 in langs[i+1:]:
            overlap[f"{l1}∩{l2}"] = len(by_lang[l1] & by_lang[l2])

    stats = {"total_recipes": len(rows), "slug_overlap": overlap,
             "aliases": len(aliases), "per_lang": {}}
    seg_unique = collections.defaultdict(set)   # (lang, kind) -> protected texts
    seg_total = collections.Counter()
    chars = collections.Counter()
    lines = []
    for r in rows:
        rec = recipe_from_row(r)
        lines.append(canonical_json(rec))
        lang = rec["lang_code"]
        for kind, _i, text in free_text_segments(rec):
            prot, _spans = protect(text)
            seg_total[(lang, kind)] += 1
            seg_unique[(lang, kind)].add(prot)
            chars[lang] += len(text)
    out_path = os.path.join(a.out_dir, "canonical_recipes.jsonl")
    atomic_write(out_path, ("\n".join(lines) + "\n").encode("utf-8"))
    src_hash = sha256_file(out_path)

    all_unique = set()
    for (lang, kind), s in seg_unique.items():
        all_unique |= {(lang, t) for t in s}
    for lang in langs:
        kinds = {}
        for kind in ("title", "summary", "ingredient_name", "step_text"):
            kinds[kind] = {"total": seg_total[(lang, kind)],
                           "unique_protected": len(seg_unique[(lang, kind)])}
        tot = sum(v["total"] for v in kinds.values())
        uniq = sum(v["unique_protected"] for v in kinds.values())
        stats["per_lang"][lang] = {
            "recipes": len(by_lang[lang]), "segments": kinds,
            "segments_total": tot, "segments_unique_protected": uniq,
            "free_text_chars": chars[lang],
            "token_estimate_input": round(chars[lang] / 4),   # ~4 chars/token rule of thumb
        }
    stats["source_sha256"] = src_hash
    stats["all_langs"] = {"segments_total": sum(v["segments_total"] for v in stats["per_lang"].values()),
                          "segments_unique_protected": sum(v["segments_unique_protected"] for v in stats["per_lang"].values()),
                          "free_text_chars": sum(v["free_text_chars"] for v in stats["per_lang"].values())}
    with open(os.path.join(a.out_dir, "corpus_stats.json"), "w", encoding="utf-8") as f:
        json.dump(stats, f, ensure_ascii=False, indent=1)
    print(json.dumps(stats, ensure_ascii=False, indent=1))
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
