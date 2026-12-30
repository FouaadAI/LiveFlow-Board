#!/usr/bin/env python3
"""Unit-cleanup contract audit for the recipe pipeline (Phase 4).

Contract:
  unit_audit.py --corpus canonical_recipes.jsonl [--source-lang en]
                [--units PATH]

The pipeline translates `unit` values only through the closed dictionary
units.json (see extract_segments.load_or_build_units); an unknown unit is
a hard error there (exit 4). This audit is the checkable form of the
unit-cleanup contract:

- It counts the DISTINCT unit values occurring in the corpus that are NOT
  listed in the closed dictionary for their language, and reports them as
  a sorted list plus a count (JSON on stdout, with a per-language
  breakdown in unlisted_by_lang).
- Background: Phase 3 measured 49,308 distinct mangled unit values in the
  canonical corpus. A mass translation run must therefore only start
  after a one-time cleanup of the canonical base. The cleanup changes
  canonical_recipes.jsonl, i.e. it produces a NEW source SHA-256, so every
  existing shard state is refused by translate_shard.py (exit 6) and the
  run restarts cleanly with --restart. This tool performs NO cleanup and
  starts NO translation run; it only measures.

Exit codes: 0 = no unlisted units; 5 = unlisted units found;
2 = dictionary or corpus unreadable.
"""
import argparse, collections, json, os, sys

def audit_units(corpus_path, units, source_lang=None):
    """Count distinct corpus `unit` values missing from the closed
    dictionary `units` (the parsed units.json: {lang: [unit, ...]}).
    With source_lang, only recipes of that language are audited (against
    that language's dictionary entry). Returns a dict with the sorted
    unlisted values (unlisted_units), their count (unlisted_count), the
    total number of distinct unit values seen (distinct_units) and a
    per-language breakdown (unlisted_by_lang)."""
    known = {lang: set(vals) for lang, vals in (units or {}).items()}
    seen = collections.defaultdict(set)
    with open(corpus_path, encoding="utf-8") as f:
        for line in f:
            if not line.strip():
                continue
            rec = json.loads(line)
            lang = rec.get("lang_code")
            if source_lang is not None and lang != source_lang:
                continue
            for ing in rec.get("ingredients") or []:
                seen[lang].add(ing.get("unit") or "")
    unlisted_by_lang = {}
    distinct = 0
    for lang in sorted(seen, key=lambda k: str(k)):
        distinct += len(seen[lang])
        missing = sorted(seen[lang] - known.get(lang, set()))
        if missing:
            unlisted_by_lang[lang] = missing
    unlisted = sorted({u for vals in unlisted_by_lang.values() for u in vals})
    return {"source_lang": source_lang, "distinct_units": distinct,
            "unlisted_units": unlisted, "unlisted_count": len(unlisted),
            "unlisted_by_lang": unlisted_by_lang}

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--corpus", required=True)
    ap.add_argument("--source-lang", default=None)
    ap.add_argument("--units", default=None,
                    help="closed unit dictionary (default: units.json next to the corpus)")
    a = ap.parse_args()
    upath = a.units or os.path.join(os.path.dirname(os.path.abspath(a.corpus)), "units.json")
    if not os.path.exists(upath):
        print(f"FAIL: closed unit dictionary not found: {upath}")
        return 2
    try:
        with open(upath, encoding="utf-8") as f:
            units = json.load(f)
        result = audit_units(a.corpus, units, a.source_lang)
    except (OSError, ValueError) as e:
        print(f"FAIL: {e}")
        return 2
    result["units_dictionary"] = upath
    print(json.dumps(result, ensure_ascii=False, indent=1))
    return 0 if result["unlisted_count"] == 0 else 5

if __name__ == "__main__":
    raise SystemExit(main())
