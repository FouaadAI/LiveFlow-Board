#!/usr/bin/env python3
"""Tests for the Phase-4 pipeline guards (stdlib unittest only).

Covers:
  (a) copy-through segments are quarantined (identical target text),
  (b) a real translation passes the shard run,
  (c) whitespace-only differences still trigger the guard (normalisation),
  (d) placeholder protection stays intact — the guard compares the
      RESTORED text, so a placeholder segment is judged on its restored
      form (original source spans back in place),
  (e) the unit audit counts unlisted units and accepts listed ones.

The shard-run tests execute translate_shard.py as a subprocess against a
tiny corpus in a temp dir (null engine = identity, command engine =
small local translator scripts), i.e. they exercise the real run path,
not a mock.

Run: python3 -m unittest test_pipeline_guards -v   (in this directory)
or:  python3 test_pipeline_guards.py
"""
import json, os, subprocess, sys, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from common import protect, restore
from translate_shard import normalize_for_compare, is_copy_through
from unit_audit import audit_units

TRANSLATE_SHARD = os.path.join(HERE, "translate_shard.py")
UNIT_AUDIT = os.path.join(HERE, "unit_audit.py")

BASE_RECIPE = {"canonical_slug": "test-soup", "lang_code": "en",
               "title": "Tomato Soup", "summary": None,
               "ingredients": [{"name": "Salt", "unit": "g"}],
               "steps": [{"text": "Stir well"}]}
NUMBER_RECIPE = {"canonical_slug": "test-bread", "lang_code": "en",
                 "title": "Tomato Soup", "summary": None,
                 "ingredients": [{"name": "Salt", "unit": "g"}],
                 "steps": [{"text": "Add 200 g flour"}]}

PREFIX_ENGINE = (
    "import sys, json\n"
    "for line in sys.stdin:\n"
    "    if line.strip():\n"
    "        d = json.loads(line)\n"
    "        print(json.dumps({'text': 'Translated: ' + d['text']}, ensure_ascii=False), flush=True)\n"
)
WHITESPACE_ENGINE = (
    "import sys, json\n"
    "for line in sys.stdin:\n"
    "    if line.strip():\n"
    "        d = json.loads(line)\n"
    "        print(json.dumps({'text': '  ' + d['text'].replace(' ', '   ') + ' '}, ensure_ascii=False), flush=True)\n"
)
WORD_ENGINE = (
    "import sys, json\n"
    "REPL = [('Tomato Soup', 'Tomatensuppe'), ('Salt', 'Salz'),\n"
    "        ('Add', 'Zugeben'), ('flour', 'Mehl')]\n"
    "for line in sys.stdin:\n"
    "    if line.strip():\n"
    "        d = json.loads(line)\n"
    "        t = d['text']\n"
    "        for s, r in REPL:\n"
    "            t = t.replace(s, r)\n"
    "        print(json.dumps({'text': t}, ensure_ascii=False), flush=True)\n"
)

def write_corpus(dirpath, recipes, units):
    corpus = os.path.join(dirpath, "canonical_recipes.jsonl")
    with open(corpus, "w", encoding="utf-8") as f:
        for r in recipes:
            f.write(json.dumps(r, ensure_ascii=False) + "\n")
    with open(os.path.join(dirpath, "units.json"), "w", encoding="utf-8") as f:
        json.dump(units, f, ensure_ascii=False)
    return corpus

def write_engine(dirpath, name, body):
    path = os.path.join(dirpath, name)
    with open(path, "w", encoding="utf-8") as f:
        f.write(body)
    return path

def run_shard(dirpath, corpus, engine_args):
    """Run translate_shard.py (shard 1, target de) in a temp staging dir.
    Returns (CompletedProcess, shard_state_or_None, output_recipes)."""
    staging = os.path.join(dirpath, "staging")
    cmd = [sys.executable, TRANSLATE_SHARD, "--corpus", corpus, "--target", "de",
           "--shard", "1", "--staging-dir", staging] + engine_args
    p = subprocess.run(cmd, capture_output=True, text=True)
    state_path = os.path.join(staging, "state", "recipes.de.json")
    state = None
    if os.path.exists(state_path):
        with open(state_path, encoding="utf-8") as f:
            state = json.load(f)["shards"].get("1")
    out_path = os.path.join(staging, "recipes.de", "shards", "shard-0001", "translated.jsonl")
    out = []
    if os.path.exists(out_path):
        with open(out_path, encoding="utf-8") as f:
            out = [json.loads(line) for line in f if line.strip()]
    return p, state, out

class TestCopyThroughFunction(unittest.TestCase):
    def test_normalize_collapses_whitespace(self):
        self.assertEqual(normalize_for_compare("  a \t b\n  c "), "a b c")
        self.assertEqual(normalize_for_compare(""), "")
        self.assertEqual(normalize_for_compare(None), "")

    def test_copy_through_identical_text(self):
        self.assertTrue(is_copy_through("Tomato Soup", "Tomato Soup"))
        self.assertTrue(is_copy_through("Salt", "Salt"))

    def test_real_translation_is_not_copy_through(self):
        self.assertFalse(is_copy_through("Salt", "Salz"))
        # NO casefolding: a case-only difference is a translation, not copy-through
        self.assertFalse(is_copy_through("Salt", "salt"))
        # empty source never quarantines as copy-through
        self.assertFalse(is_copy_through("", ""))

    def test_whitespace_only_difference_is_copy_through(self):
        self.assertTrue(is_copy_through("Tomato Soup", "  Tomato   Soup "))
        self.assertTrue(is_copy_through(" Tomato  Soup", "Tomato Soup"))

    def test_placeholder_restored_text_is_compared(self):
        src = "Add 200 g flour"
        prot, spans = protect(src)
        self.assertEqual(prot, "Add ⟦1⟧ flour")
        self.assertEqual(spans, ["200 g"])
        # engine returned the protected text verbatim -> restored == source
        self.assertTrue(is_copy_through(src, restore(prot, spans)))
        # engine translated around the placeholder -> restored differs
        translated_prot = prot.replace("Add", "Zugeben").replace("flour", "Mehl")
        restored = restore(translated_prot, spans)
        self.assertEqual(restored, "Zugeben 200 g Mehl")
        self.assertFalse(is_copy_through(src, restored))

class TestShardRunGuards(unittest.TestCase):
    def test_null_engine_copy_through_quarantined(self):
        with tempfile.TemporaryDirectory() as d:
            corpus = write_corpus(d, [BASE_RECIPE], {"en": ["g"]})
            p, sinfo, out = run_shard(d, corpus, ["--engine", "null"])
            self.assertEqual(p.returncode, 7, p.stdout + p.stderr)
            self.assertEqual(sinfo["status"], "quarantined")
            # 3 segments (title, ingredient name, step), all copied through
            self.assertEqual(sinfo["copy_through_quarantined"], 3)
            self.assertEqual(len(sinfo["quarantined_segments"]), 3)
            self.assertEqual({q["reason"] for q in sinfo["quarantined_segments"]}, {"copy_through"})
            # source text is kept in the output
            self.assertEqual(out[0]["title"], "Tomato Soup")
            self.assertEqual(out[0]["steps"][0]["text"], "Stir well")

    def test_real_translation_passes(self):
        with tempfile.TemporaryDirectory() as d:
            corpus = write_corpus(d, [BASE_RECIPE], {"en": ["g"]})
            eng = write_engine(d, "prefix_engine.py", PREFIX_ENGINE)
            p, sinfo, out = run_shard(d, corpus, ["--engine", "command",
                                                  "--engine-cmd", f"{sys.executable} {eng}"])
            self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
            self.assertEqual(sinfo["status"], "done")
            self.assertEqual(sinfo["copy_through_quarantined"], 0)
            self.assertEqual(sinfo["quarantined_segments"], [])
            self.assertTrue(out[0]["title"].startswith("Translated: "))

    def test_whitespace_engine_quarantined(self):
        with tempfile.TemporaryDirectory() as d:
            corpus = write_corpus(d, [BASE_RECIPE], {"en": ["g"]})
            eng = write_engine(d, "ws_engine.py", WHITESPACE_ENGINE)
            p, sinfo, out = run_shard(d, corpus, ["--engine", "command",
                                                  "--engine-cmd", f"{sys.executable} {eng}"])
            self.assertEqual(p.returncode, 7, p.stdout + p.stderr)
            self.assertEqual(sinfo["status"], "quarantined")
            self.assertEqual(sinfo["copy_through_quarantined"], 3)
            self.assertEqual({q["reason"] for q in sinfo["quarantined_segments"]}, {"copy_through"})

    def test_placeholder_translation_restored_and_passes(self):
        with tempfile.TemporaryDirectory() as d:
            corpus = write_corpus(d, [NUMBER_RECIPE], {"en": ["g"]})
            eng = write_engine(d, "word_engine.py", WORD_ENGINE)
            p, sinfo, out = run_shard(d, corpus, ["--engine", "command",
                                                  "--engine-cmd", f"{sys.executable} {eng}"])
            self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
            self.assertEqual(sinfo["status"], "done")
            self.assertEqual(sinfo["copy_through_quarantined"], 0)
            # original span "200 g" restored verbatim into the translation
            self.assertEqual(out[0]["steps"][0]["text"], "Zugeben 200 g Mehl")
            self.assertEqual(out[0]["title"], "Tomatensuppe")
            self.assertEqual(out[0]["ingredients"][0]["name"], "Salz")

    def test_placeholder_copy_through_quarantined(self):
        with tempfile.TemporaryDirectory() as d:
            corpus = write_corpus(d, [NUMBER_RECIPE], {"en": ["g"]})
            p, sinfo, out = run_shard(d, corpus, ["--engine", "null"])
            self.assertEqual(p.returncode, 7, p.stdout + p.stderr)
            steps_q = [q for q in sinfo["quarantined_segments"] if q["kind"] == "step_text"]
            self.assertEqual(len(steps_q), 1)
            self.assertEqual(steps_q[0]["reason"], "copy_through")
            # restored source (with the original "200 g" span) stays in output
            self.assertEqual(out[0]["steps"][0]["text"], "Add 200 g flour")

class TestUnitAudit(unittest.TestCase):
    def test_audit_counts_unlisted_units(self):
        with tempfile.TemporaryDirectory() as d:
            rec = dict(BASE_RECIPE)
            rec["ingredients"] = [{"name": "Salt", "unit": "g"},
                                  {"name": "Flour", "unit": "kg"},
                                  {"name": "Oil", "unit": "EL"},
                                  {"name": "More salt", "unit": "g"}]
            corpus = write_corpus(d, [rec], {"en": ["g", "kg"]})
            r = audit_units(corpus, {"en": ["g", "kg"]}, "en")
            self.assertEqual(r["distinct_units"], 3)
            self.assertEqual(r["unlisted_units"], ["EL"])
            self.assertEqual(r["unlisted_count"], 1)
            self.assertEqual(r["unlisted_by_lang"], {"en": ["EL"]})

    def test_audit_accepts_listed_units(self):
        with tempfile.TemporaryDirectory() as d:
            corpus = write_corpus(d, [BASE_RECIPE], {"en": ["g"]})
            r = audit_units(corpus, {"en": ["g"]}, "en")
            self.assertEqual(r["unlisted_count"], 0)
            self.assertEqual(r["unlisted_units"], [])
            self.assertEqual(r["distinct_units"], 1)

    def test_audit_cli_exit_codes(self):
        with tempfile.TemporaryDirectory() as d:
            rec = dict(BASE_RECIPE)
            rec["ingredients"] = [{"name": "Salt", "unit": "g"},
                                  {"name": "Oil", "unit": "EL"}]
            corpus = write_corpus(d, [rec], {"en": ["g"]})
            p = subprocess.run([sys.executable, UNIT_AUDIT, "--corpus", corpus, "--source-lang", "en"],
                               capture_output=True, text=True)
            self.assertEqual(p.returncode, 5, p.stdout + p.stderr)
            self.assertEqual(json.loads(p.stdout)["unlisted_count"], 1)
            write_corpus(d, [rec], {"en": ["EL", "g"]})
            p = subprocess.run([sys.executable, UNIT_AUDIT, "--corpus", corpus, "--source-lang", "en"],
                               capture_output=True, text=True)
            self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
            self.assertEqual(json.loads(p.stdout)["unlisted_count"], 0)

if __name__ == "__main__":
    unittest.main(verbosity=2)
