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
| `unit_audit.py` | unit-cleanup contract audit: distinct corpus `unit` values NOT in the closed `units.json` dictionary, as list + count (exit 5 when any) |
| `test_pipeline_guards.py` | stdlib unittest suite for the copy-through guard and the unit audit (13 tests) |

Staging: `~/workspace/liveflow-lang-staging/recipes.<lang>/` (+ `state/`,
`recipes-corpus/`). Structural fields (amount, timer_sec, optional, step
numbers) never reach an engine; numbers inside free text travel as `⟦n⟧`
placeholders and are restored from the original source spans.

## Copy-through-Wächter

Rule (since 2026-12-30, in `translate_shard.py`): after a segment has been
translated and its placeholders restored, the restored target is compared
with the original source. If the two are equal after normalisation, the
segment is NOT accepted as a translation — it goes to quarantine with
reason `copy_through`, and the source text stays in the output (same
fallback as any other quarantine: shard status `quarantined`, exit 7).

- Normalisation: strip leading/trailing whitespace, collapse internal
  whitespace runs to single spaces. Deliberately NO casefolding — a
  case-only difference counts as a translation, not as copy-through.
- The comparison runs on the RESTORED text, so placeholder segments are
  judged with their original source spans back in place.
- Balance: the shard state carries the separate counter
  `copy_through_quarantined`; every quarantine entry now carries a
  `reason` (`copy_through` or `placeholder_validation_failed`).
  `sample_report.py` shows the counter in its header line and the reason
  in the quarantine list.
- Known consequence of the strict rule: a segment consisting only of
  protected spans (e.g. just `200 g`) always restores to its source and
  therefore quarantines as `copy_through` — it carries no translatable
  text, and the rule makes that visible instead of silent.
- Covered by `test_pipeline_guards.py`: identical text quarantines, a real
  translation passes, whitespace-only differences still trigger the
  guard, and the placeholder path compares the restored text.

## Unit-Bereinigungs-Vertrag

Current state (measured in Phase 3): the canonical corpus contains
49,308 distinct mangled `unit` values. Units are translated only through
the closed `units.json` dictionary (`extract_segments.py`); an unknown
unit is a hard error (exit 4) — but a dictionary auto-built from a dirty
corpus simply absorbs the mangled values, so the dictionary alone does
not prove a clean base.

Contract: a mass translation run may only start on a cleaned canonical
base. `unit_audit.py` makes the contract checkable — it counts the
distinct corpus `unit` values that are NOT in the closed dictionary and
reports them as a sorted list plus count (exit 0 = clean, exit 5 =
unlisted units found). The cleanup itself is a one-time operation on the
canonical base and is NOT part of this tool: it changes
`canonical_recipes.jsonl`, producing a new source SHA-256, after which
`translate_shard.py` refuses every old state (exit 6) and the run
restarts with `--restart`. Before the mass run, the cleaned base is
additionally validated by the 200-segment gate over the CommandEngine;
that gate test is a separate step and is not part of this package.
