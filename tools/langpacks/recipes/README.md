# tools/langpacks/recipes — Phase-3 recipe shard pipeline

Staged, resumable pipeline that turns the canonical recipe corpus into
per-language packs `recipes.<lang>` (architecture §5). No monolith run:
2,500-recipe shards, state file per language, placeholder protection,
translation memory, quarantine instead of silent errors.

| Tool | Contract |
|---|---|
| `prepare_corpus.py` | base DB -> `canonical_recipes.jsonl` (HTML entities normalised, canonical slug order) + `corpus_stats.json`; dedup/overlap checks; source SHA-256 |
| `extract_segments.py` | per shard: protected segments (`segments.jsonl`); closed `units.json` dictionary — unknown unit = hard error (exit 4) |
| `engines.py` | engine adapters behind one interface: `argos` (offline, direct or pivot via en), `command` (external JSONL process — future local/hosted engine), `null` (tests only) |
| `translate_shard.py` | one shard: TM dedup, placeholder validation (exact multiset), retry <=3 then quarantine, atomic state/output writes, resume + source-hash refusal (exit 6) |
| `build_pack.py` | all shards done -> `recipes.<lang>.db` (base schema + FTS incl. alias_text) + tar.gz + prepared entry in `pack_entries_phase3_recipes.json` (full packs only) |
| `sample_report.py` | seeded 25-sample source->target report, length ratios, placeholder/quarantine balance, hashes |

Staging: `~/workspace/liveflow-lang-staging/recipes.<lang>/` (+ `state/`,
`recipes-corpus/`). Structural fields (amount, timer_sec, optional, step
numbers) never reach an engine; numbers inside free text travel as `⟦n⟧`
placeholders and are restored from the original source spans.
