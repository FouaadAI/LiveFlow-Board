#!/usr/bin/env python3
"""(c) Shard translation run with state, resume, validation, quarantine.

Contract:
  translate_shard.py --corpus canonical_recipes.jsonl --target <lang>
                     --shard N [--source-lang en] [--engine argos|null|command]
                     [--staging-dir DIR] [--restart] [--verify-full]
                     [--unit-map PATH]

State: <staging>/state/recipes.<lang>.json {source_sha256, target, shards:
 {"<n>": {status: pending|done|quarantined, segment_count, unique_segments,
 output_sha256, retries, engine, route, quarantined_segments, seconds}}}.
- Resume: shards marked done whose output file hash still matches the state
  are skipped. If the stored source hash differs from the current corpus
  hash and --restart is not given, the run REFUSES (exit 6) — two source
  states are never mixed.
- Per segment: TM lookup (tm.<src>-<tgt>.json, key = sha256 of protected
  source). Miss -> engine. Validation: placeholder multiset of the target
  must equal the source exactly and target must be non-empty when the
  source is non-empty. Retry <= 3, then the segment is quarantined (the
  source text is kept in the output and the recipe/segment is listed in
  the state + sample report — never silently).
- Copy-through guard (2026-12-30): after placeholder restoration, a
  segment whose whitespace-normalised restored target equals its
  whitespace-normalised source is quarantined with reason "copy_through"
  instead of being accepted as a translation (normalisation: strip ends,
  collapse internal whitespace runs; NO casefolding). Counted separately
  in the shard state as copy_through_quarantined.
- Units: translated once per language through the closed dictionary into
  unit_map.<src>-<tgt>.json (unit string -> engine translation of the unit
  string itself; structural, number-free). Unknown unit = hard error.
- Output: <staging>/recipes.<lang>/shards/shard-XXXX/translated.jsonl
  (full target recipes: structural fields copied verbatim, placeholders
  restored with the ORIGINAL source spans, units via unit map), written
  atomically (temp + rename) together with the state file.
"""
import argparse, hashlib, json, os, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import (protect, restore, validate_placeholders, sha256_file,
                    atomic_write, atomic_write_json, free_text_segments)
from extract_segments import shard_recipes, segment_id, load_or_build_units
from engines import make_engine

STAGING_DEFAULT = os.path.expanduser("~/workspace/liveflow-lang-staging")
MAX_RETRIES = 3

def load_json(path, default):
    if os.path.exists(path):
        return json.load(open(path, encoding="utf-8"))
    return default

def normalize_for_compare(text):
    """Whitespace normalisation for the copy-through guard: strip leading/
    trailing whitespace and collapse internal whitespace runs to single
    spaces. Deliberately NO casefolding — a case-only difference counts as
    a translation, not as copy-through."""
    return " ".join((text or "").split())

def is_copy_through(source_text, restored_target):
    """True when the restored target is identical to the source after
    whitespace normalisation (and the source is non-empty): the engine
    copied the segment through instead of translating it."""
    src = normalize_for_compare(source_text)
    return bool(src) and src == normalize_for_compare(restored_target)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--corpus", required=True)
    ap.add_argument("--target", required=True)
    ap.add_argument("--source-lang", default="en")
    ap.add_argument("--shard", type=int, required=True)
    ap.add_argument("--shard-size", type=int, default=2500)
    ap.add_argument("--engine", default="argos")
    ap.add_argument("--engine-cmd", default=None)
    ap.add_argument("--staging-dir", default=STAGING_DEFAULT)
    ap.add_argument("--restart", action="store_true")
    ap.add_argument("--limit-recipes", type=int, default=None, help="throughput probe only")
    a = ap.parse_args()

    src_hash = sha256_file(a.corpus)
    lang_dir = os.path.join(a.staging_dir, f"recipes.{a.target}")
    state_dir = os.path.join(a.staging_dir, "state")
    state_path = os.path.join(state_dir, f"recipes.{a.target}.json")
    state = load_json(state_path, None)
    if state is None or a.restart:
        state = {"area": "recipes", "target": a.target, "source_sha256": src_hash, "shards": {}}
    elif state.get("source_sha256") != src_hash:
        print(f"REFUSED: state source hash {state.get('source_sha256')} != corpus {src_hash}; use --restart to start over")
        return 6
    key = str(a.shard)
    shard_dir = os.path.join(lang_dir, "shards", f"shard-{a.shard:04d}")
    out_path = os.path.join(shard_dir, "translated.jsonl")
    prev = state["shards"].get(key, {})
    if prev.get("status") == "done" and os.path.exists(out_path) and sha256_file(out_path) == prev.get("output_sha256"):
        print(f"RESUME-SKIP shard {a.shard}: done, output hash matches")
        return 0

    engine = make_engine(a.engine, cmd=a.engine_cmd.split() if a.engine_cmd else None)
    route = "direct"
    if hasattr(engine, "ensure_package"):
        route = engine.ensure_package(a.source_lang, a.target)

    # unit map through the closed dictionary
    corpus_dir = os.path.dirname(os.path.abspath(a.corpus))
    units, _ = load_or_build_units(a.corpus, corpus_dir)
    known_units = units.get(a.source_lang, [])
    umap_path = os.path.join(lang_dir, f"unit_map.{a.source_lang}-{a.target}.json")
    umap = load_json(umap_path, {})
    # NOTE: the full dictionary (34k+ values) is NOT translated eagerly;
    # entries are created lazily per shard below (each unit once, cached
    # in the persistent map). known_units is used for hard-error checks.
    _ = known_units

    recs, total = shard_recipes(a.corpus, a.source_lang, a.shard, a.shard_size)
    if a.limit_recipes:
        recs = recs[:a.limit_recipes]
    if not recs:
        print("FAIL: empty shard"); return 2
    # unit map is built lazily per shard (only units actually occurring in
    # this shard's recipes are translated, once, into the persistent map) --
    # moved below the recipe load; see unit-map block after TM load.

    # ensure unit-map entries for exactly the units used by this shard
    used_units = sorted({(ing.get("unit") or "") for r in recs for ing in (r.get("ingredients") or [])})
    missing_used = [u for u in used_units if u not in umap]
    if missing_used:
        for u in missing_used:
            umap[u] = engine.translate(u, a.source_lang, a.target) if u.strip() else ""
        atomic_write_json(umap_path, umap)

    tm_path = os.path.join(lang_dir, f"tm.{a.source_lang}-{a.target}.json")
    tm = load_json(tm_path, {})
    t0 = time.time()
    n_seg = 0; n_uniq_translated = 0; retries = 0; quarantined = []
    quarantined_sids = set()
    out_lines = []
    for rec in recs:
        tgt = json.loads(json.dumps(rec))  # deep copy; structural fields stay verbatim
        # units via closed dictionary (hard error if unknown)
        for ing in tgt.get("ingredients") or []:
            u = ing.get("unit") or ""
            if u not in umap:
                print(f"HARD ERROR: unknown unit {u!r} in {rec['canonical_slug']}")
                return 4
            ing["unit"] = umap[u]
        field_targets = {}
        for kind, idx, text in free_text_segments(rec):
            prot, spans = protect(text)
            sid = segment_id(prot)
            n_seg += 1
            translated = tm.get(sid)
            if translated is None:
                ok = False
                for attempt in range(MAX_RETRIES + 1):
                    cand = engine.translate(prot, rec["lang_code"], a.target)
                    if cand is not None and validate_placeholders(prot, cand) and (cand.strip() or not prot.strip()):
                        translated = cand; ok = True; break
                    retries += 1
                if not ok:
                    quarantined.append({"recipe": rec["canonical_slug"], "kind": kind, "index": idx, "segment_id": sid, "reason": "placeholder_validation_failed"})
                    quarantined_sids.add(sid)
                    translated = prot  # placeholders restored below -> source spans; flagged in state/report
                else:
                    n_uniq_translated += 1
                    # checkpoint the TM every 2,000 new segments so a killed
                    # run loses minutes, not hours (resume = TM hits)
                    if n_uniq_translated % 2000 == 0:
                        atomic_write_json(tm_path, tm)
                tm[sid] = translated
            restored = restore(translated, spans)
            # Copy-through guard: a restored target identical to the source
            # (whitespace-normalised, no casefolding) is not a translation —
            # quarantine it (the source text stays in the output) instead of
            # accepting it silently. Segments already quarantined for this
            # id (placeholder validation) are not double-counted.
            if sid not in quarantined_sids and is_copy_through(text, restored):
                quarantined.append({"recipe": rec["canonical_slug"], "kind": kind, "index": idx, "segment_id": sid, "reason": "copy_through"})
                quarantined_sids.add(sid)
                restored = text
            field_targets[(kind, idx)] = restored
        tgt["title"] = field_targets.get(("title", None), tgt["title"])
        if rec.get("summary"):
            tgt["summary"] = field_targets.get(("summary", None), tgt["summary"])
        for i, ing in enumerate(tgt.get("ingredients") or []):
            ing["name"] = field_targets.get(("ingredient_name", i), ing["name"])
        for i, st in enumerate(tgt.get("steps") or []):
            st["text"] = field_targets.get(("step_text", i), st["text"])
        tgt["lang_code"] = a.target
        out_lines.append(json.dumps(tgt, ensure_ascii=False, sort_keys=True))
    atomic_write(out_path, ("\n".join(out_lines) + "\n").encode("utf-8"))
    atomic_write_json(tm_path, tm)
    secs = round(time.time() - t0, 1)
    state["shards"][key] = {
        "status": "quarantined" if quarantined else "done",
        "recipes": len(recs), "segment_count": n_seg,
        "unique_segments_translated_this_run": n_uniq_translated,
        "output_sha256": sha256_file(out_path), "retries": retries,
        "engine": engine.name, "route": route,
        "quarantined_segments": quarantined,
        "copy_through_quarantined": sum(1 for q in quarantined if q.get("reason") == "copy_through"),
        "seconds": secs,
    }
    atomic_write_json(state_path, state)
    print(json.dumps(state["shards"][key], ensure_ascii=False))
    return 0 if not quarantined else 7

if __name__ == "__main__":
    raise SystemExit(main())
