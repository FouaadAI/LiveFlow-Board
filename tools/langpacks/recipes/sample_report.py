#!/usr/bin/env python3
"""(e) Reproducible sample report for one (language, shard).

Contract:
  sample_report.py --target <lang> --shard N [--corpus ...] [--seed 42]
                      [--source-lang en] [--staging-dir DIR]
Writes <staging>/recipes.<lang>/report-shard-XXXX.md (and report.md for
shard 1) with: 25 seeded source->target side-by-sides (title + 1 ingredient
+ 1 step), the 5 longest / 5 shortest target segments, target/source length
ratio median + p95, placeholder balance (from the state file: retries,
quarantined segments, copy-through count), quarantine list (with reason),
and the hash lines (source hash, shard output sha256).
"""
import argparse, json, os, random, statistics, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import free_text_segments
from extract_segments import shard_recipes

STAGING_DEFAULT = os.path.expanduser("~/workspace/liveflow-lang-staging")

def seg_pairs(src_rec, tgt_rec):
    s = {(k, i): t for k, i, t in free_text_segments(src_rec)}
    t = {(k, i): t for k, i, t in free_text_segments(tgt_rec)}
    return [(key[0], s[key], t.get(key, "")) for key in s]

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--target", required=True)
    ap.add_argument("--shard", type=int, required=True)
    ap.add_argument("--corpus", required=True)
    ap.add_argument("--source-lang", default="en")
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--staging-dir", default=STAGING_DEFAULT)
    a = ap.parse_args()
    lang_dir = os.path.join(a.staging_dir, f"recipes.{a.target}")
    state = json.load(open(os.path.join(a.staging_dir, "state", f"recipes.{a.target}.json"), encoding="utf-8"))
    sinfo = state["shards"][str(a.shard)]
    src_recs, _ = shard_recipes(a.corpus, a.source_lang, a.shard, 2500)
    tgt_recs = {}
    with open(os.path.join(lang_dir, "shards", f"shard-{a.shard:04d}", "translated.jsonl"), encoding="utf-8") as f:
        for line in f:
            r = json.loads(line); tgt_recs[r["canonical_slug"]] = r
    ratios = []; tgt_segs = []
    for sr in src_recs:
        tr = tgt_recs.get(sr["canonical_slug"])
        if not tr: continue
        for kind, s_text, t_text in seg_pairs(sr, tr):
            if s_text.strip():
                ratios.append(len(t_text) / max(1, len(s_text)))
                tgt_segs.append((len(t_text), kind, s_text, t_text))
    ratios.sort(); tgt_segs.sort()
    median = statistics.median(ratios) if ratios else 0
    p95 = ratios[int(0.95 * (len(ratios) - 1))] if ratios else 0
    rng = random.Random(a.seed)
    src_recs = [r for r in src_recs if r["canonical_slug"] in tgt_recs]
    sample = rng.sample(src_recs, min(25, len(src_recs)))
    L = [f"# Sample report — recipes.{a.target} shard {a.shard} (seed {a.seed})", "",
         f"- Source hash: `{state['source_sha256']}`",
         f"- Shard output sha256: `{sinfo.get('output_sha256')}`",
         f"- Engine: {sinfo.get('engine')} route {sinfo.get('route')} · seconds: {sinfo.get('seconds')}",
         f"- Segments: {sinfo.get('segment_count')} · retries: {sinfo.get('retries')} · quarantined: {len(sinfo.get('quarantined_segments') or [])} · copy-through quarantined: {sinfo.get('copy_through_quarantined', 0)}",
         f"- Length ratio target/source: median {median:.3f}, p95 {p95:.3f} (n={len(ratios)})",
         "", "## Quarantine", ""]
    q = sinfo.get("quarantined_segments") or []
    L += [f"- {x['recipe']} · {x['kind']}[{x['index']}] · {x['segment_id'][:12]}" + (f" · {x['reason']}" if x.get("reason") else "") for x in q] or ["(none)"]
    L += ["", "## 5 longest target segments", ""]
    for n, kind, s, t in tgt_segs[-5:][::-1]:
        L += [f"- [{kind}] src: {s[:160]}", f"  tgt ({n} chars): {t[:300]}"]
    L += ["", "## 5 shortest target segments", ""]
    for n, kind, s, t in tgt_segs[:5]:
        L += [f"- [{kind}] src: {s[:160]}", f"  tgt ({n} chars): {t[:300]}"]
    L += ["", "## Sample (source -> target)", ""]
    for sr in sample:
        tr = tgt_recs[sr["canonical_slug"]]
        ing_s = (sr.get("ingredients") or [{}])[0]; ing_t = (tr.get("ingredients") or [{}])[0]
        st_s = (sr.get("steps") or [{}])[0]; st_t = (tr.get("steps") or [{}])[0]
        L += [f"### {sr['canonical_slug']}",
              f"- Title: {sr['title']} -> {tr['title']}",
              f"- Ingredient: {ing_s.get('name')} [{ing_s.get('amount')} {ing_s.get('unit')}] -> {ing_t.get('name')} [{ing_t.get('amount')} {ing_t.get('unit')}]",
              f"- Step: {st_s.get('text')} -> {st_t.get('text')}", ""]
    out = os.path.join(lang_dir, f"report-shard-{a.shard:04d}.md")
    with open(out, "w", encoding="utf-8") as f:
        f.write("\n".join(L) + "\n")
    if a.shard == 1:
        with open(os.path.join(lang_dir, "report.md"), "w", encoding="utf-8") as f:
            f.write("\n".join(L) + "\n")
    print(f"report -> {out} (median {median:.3f} p95 {p95:.3f}, quarantined {len(q)})")
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
