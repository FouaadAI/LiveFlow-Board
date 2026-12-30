#!/usr/bin/env python3
"""(b) Segment extraction with strict protection + closed unit dictionary.

Contract:
  extract_segments.py --corpus canonical_recipes.jsonl --target <lang>
                      [--source-lang en] [--shard N] [--shard-size 2500]
                      [--staging-dir DIR] [--build-units]

- Structural fields (amount, timer_sec, optional, step numbers) are never
  emitted as segments.
- units.json (in the corpus dir) lists EVERY unit value occurring per source
  language; it is built once from the corpus (--build-units, also automatic
  on first run). Any unit not in the dictionary is a hard error (exit 4).
- Free text is placeholder-protected (common.protect). Output per shard:
  <staging>/recipes.<target>/shards/shard-XXXX/segments.jsonl with records
  {recipe_slug, kind, index, src_lang, source, protected, spans}.
  Identical protected segments appear once per recipe here; the translation
  memory (tm.<src>-<tgt>.json in the language staging dir) is what dedups
  them across the run — segment identity = SHA-256 of the protected text.
"""
import argparse, collections, hashlib, json, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import protect, free_text_segments, SHARD_SIZE

STAGING_DEFAULT = os.path.expanduser("~/workspace/liveflow-lang-staging")

def segment_id(protected):
    return hashlib.sha256(protected.encode("utf-8")).hexdigest()

def load_or_build_units(corpus_path, corpus_dir):
    upath = os.path.join(corpus_dir, "units.json")
    if os.path.exists(upath):
        return json.load(open(upath, encoding="utf-8")), upath
    units = collections.defaultdict(set)
    with open(corpus_path, encoding="utf-8") as f:
        for line in f:
            rec = json.loads(line)
            for ing in rec.get("ingredients") or []:
                units[rec["lang_code"]].add(ing.get("unit") or "")
    out = {k: sorted(v) for k, v in sorted(units.items())}
    with open(upath, "w", encoding="utf-8") as f:
        json.dump(out, f, ensure_ascii=False, indent=1)
    return out, upath

def shard_recipes(corpus_path, source_lang, shard, shard_size):
    recs = []
    with open(corpus_path, encoding="utf-8") as f:
        for line in f:
            rec = json.loads(line)
            if source_lang is None or rec["lang_code"] == source_lang:
                recs.append(rec)
    start = (shard - 1) * shard_size
    return recs[start:start + shard_size], len(recs)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--corpus", required=True)
    ap.add_argument("--target", required=True)
    ap.add_argument("--source-lang", default="en")
    ap.add_argument("--shard", type=int, default=1)
    ap.add_argument("--shard-size", type=int, default=SHARD_SIZE)
    ap.add_argument("--staging-dir", default=STAGING_DEFAULT)
    ap.add_argument("--build-units", action="store_true")
    a = ap.parse_args()
    corpus_dir = os.path.dirname(os.path.abspath(a.corpus))
    units, upath = load_or_build_units(a.corpus, corpus_dir)
    known = set(units.get(a.source_lang, []))
    print(f"units dictionary: {upath} ({len(known)} units for {a.source_lang})")

    recs, total = shard_recipes(a.corpus, a.source_lang, a.shard, a.shard_size)
    if not recs:
        print(f"FAIL: shard {a.shard} empty (corpus has {total} recipes for {a.source_lang})")
        return 2
    outdir = os.path.join(a.staging_dir, f"recipes.{a.target}", "shards", f"shard-{a.shard:04d}")
    os.makedirs(outdir, exist_ok=True)
    n_seg = 0; uniq = set()
    with open(os.path.join(outdir, "segments.jsonl"), "w", encoding="utf-8") as out:
        for rec in recs:
            for ing in rec.get("ingredients") or []:
                u = ing.get("unit") or ""
                if u not in known:
                    print(f"HARD ERROR: unknown unit {u!r} in {rec['canonical_slug']} — not in units.json")
                    return 4
            for kind, idx, text in free_text_segments(rec):
                prot, spans = protect(text)
                uniq.add(segment_id(prot))
                out.write(json.dumps({"recipe_slug": rec["canonical_slug"], "kind": kind,
                                      "index": idx, "src_lang": rec["lang_code"],
                                      "source": text, "protected": prot, "spans": spans},
                                     ensure_ascii=False) + "\n")
                n_seg += 1
    meta = {"shard": a.shard, "target": a.target, "source_lang": a.source_lang,
            "recipes": len(recs), "segments": n_seg, "unique_segments": len(uniq),
            "first_slug": recs[0]["canonical_slug"], "last_slug": recs[-1]["canonical_slug"]}
    with open(os.path.join(outdir, "shard_meta.json"), "w", encoding="utf-8") as f:
        json.dump(meta, f, ensure_ascii=False, indent=1)
    print(json.dumps(meta, ensure_ascii=False))
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
