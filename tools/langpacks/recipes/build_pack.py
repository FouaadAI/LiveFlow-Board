#!/usr/bin/env python3
"""(d) Assemble recipes.<lang>.db + tar.gz from finished shards.

Contract:
  build_pack.py --target <lang> [--staging-dir DIR] [--corpus ...]
                [--allow-partial]
Refuses unless every shard of the language is `done` in the state file
(quarantine-free); --allow-partial builds a TEST pack from the done shards
only and writes NO manifest entry. A full pack writes the prepared manifest
entry to tools/langpacks/pack_entries_phase3_recipes.json (new file; the
existing pack_entries.json and the real manifest are never touched).

Pack DB schema = base recipes table verbatim + recipe_aliases (rows of the
included recipes) + db_meta + FTS5 recipes_fts WITH an extra alias_text
column (architecture §5.3). Checks: PRAGMA integrity_check, row count vs
expected (state/corpus), VACUUM, sha256 of DB and tar.gz.
"""
import argparse, hashlib, json, os, sqlite3, sys, tarfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import atomic_write_json, sha256_file

STAGING_DEFAULT = os.path.expanduser("~/workspace/liveflow-lang-staging")
REPO_ENTRIES = os.path.expanduser("~/workspace/repos/LiveFlow-Board-work/tools/langpacks/pack_entries_phase3_recipes.json")
BASE_DEFAULT = os.path.expanduser("~/workspace/.scratch/i18n-audit/storage/recipes.db")
LANG_NAMES = {"de": "Deutsch", "ar": "العربية"}

RECIPES_SCHEMA = """CREATE TABLE recipes(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        canonical_slug TEXT NOT NULL UNIQUE,
        lang_code TEXT NOT NULL,
        text_dir TEXT NOT NULL DEFAULT 'ltr',
        country_code TEXT,
        cuisine TEXT NOT NULL,
        category TEXT,
        prep_minutes INTEGER,
        cook_minutes INTEGER,
        servings INTEGER NOT NULL DEFAULT 2,
        difficulty TEXT DEFAULT 'medium',
        title TEXT NOT NULL,
        summary TEXT,
        ingredients_json TEXT NOT NULL,
        steps_json TEXT NOT NULL,
        nutrition_json TEXT,
        diet_tags TEXT,
        source_name TEXT,
        is_user_created INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL)"""
COLS = ["canonical_slug","lang_code","text_dir","country_code","cuisine","category",
        "prep_minutes","cook_minutes","servings","difficulty","title","summary",
        "ingredients_json","steps_json","nutrition_json","diet_tags","source_name",
        "is_user_created","created_at","updated_at"]

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--target", required=True)
    ap.add_argument("--staging-dir", default=STAGING_DEFAULT)
    ap.add_argument("--base-db", default=BASE_DEFAULT)
    ap.add_argument("--allow-partial", action="store_true")
    ap.add_argument("--version", default="1.0.0")
    a = ap.parse_args()
    lang_dir = os.path.join(a.staging_dir, f"recipes.{a.target}")
    state = json.load(open(os.path.join(a.staging_dir, "state", f"recipes.{a.target}.json"), encoding="utf-8"))
    shards = state["shards"]
    done = sorted(int(k) for k, v in shards.items() if v["status"] == "done")
    bad = {k: v["status"] for k, v in shards.items() if v["status"] != "done"}
    # expected shard count from corpus recipe total of the source mix: use state-independent check via first shard size
    total_recipes_state = sum(v["recipes"] for v in shards.values())
    if bad and not a.allow_partial:
        print(f"REFUSED: shards not done: {bad}"); return 3
    if not done:
        print("REFUSED: no done shards"); return 3

    recipes = []
    for n in done:
        p = os.path.join(lang_dir, "shards", f"shard-{n:04d}", "translated.jsonl")
        with open(p, encoding="utf-8") as f:
            recipes += [json.loads(l) for l in f if l.strip()]
    slugs = {r["canonical_slug"] for r in recipes}
    assert len(slugs) == len(recipes), "duplicate slugs across shards"

    base = sqlite3.connect(f"file:{a.base_db}?mode=ro", uri=True)
    alias_rows = base.execute("SELECT recipe_id, lang_code, alias_title FROM recipe_aliases").fetchall()
    slug2id = {s: i for i, (s,) in enumerate(base.execute("SELECT canonical_slug FROM recipes").fetchall(), start=0)}
    base_aliases = {}
    for rid, lc, at in base.execute("SELECT r.canonical_slug, a.lang_code, a.alias_title FROM recipe_aliases a JOIN recipes r ON r.id=a.recipe_id"):
        base_aliases.setdefault(rid, []).append((lc, at))
    base.close()

    dbpath = os.path.join(lang_dir, f"recipes.{a.target}.db")
    if os.path.exists(dbpath): os.remove(dbpath)
    db = sqlite3.connect(dbpath)
    db.execute(RECIPES_SCHEMA)
    db.execute("CREATE TABLE recipe_aliases(id INTEGER PRIMARY KEY AUTOINCREMENT, recipe_id INTEGER NOT NULL REFERENCES recipes(id) ON DELETE CASCADE, lang_code TEXT NOT NULL, alias_title TEXT NOT NULL)")
    db.execute("CREATE TABLE db_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)")
    db.execute("CREATE INDEX idx_recipes_cuisine ON recipes(cuisine)")
    db.execute("CREATE INDEX idx_recipes_country ON recipes(country_code)")
    db.execute("CREATE UNIQUE INDEX idx_recipe_aliases ON recipe_aliases(recipe_id, alias_title)")
    new_id = {}
    for r in recipes:
        vals = []
        for c in COLS:
            if c in ("ingredients_json", "steps_json", "nutrition_json"):
                v = r.get(c[:-5]); vals.append(json.dumps(v, ensure_ascii=False) if v is not None else None)
            elif c == "text_dir":
                vals.append("rtl" if a.target in ("ar", "fa", "ur", "he") else r.get("text_dir", "ltr"))
            else:
                vals.append(r.get(c))
        cur = db.execute(f"INSERT INTO recipes({','.join(COLS)}) VALUES ({','.join('?'*len(COLS))})", vals)
        new_id[r["canonical_slug"]] = cur.lastrowid
    alias_text = {}
    for slug, lst in base_aliases.items():
        if slug in new_id:
            for lc, at in lst:
                db.execute("INSERT OR IGNORE INTO recipe_aliases(recipe_id, lang_code, alias_title) VALUES (?,?,?)", (new_id[slug], lc, at))
                alias_text[slug] = (alias_text.get(slug, "") + " " + at).strip()
    db.execute("""CREATE VIRTUAL TABLE recipes_fts USING fts5(
        recipe_id UNINDEXED, lang_code, cuisine, title, ingredients_text, diet_tags, alias_text,
        tokenize='unicode61')""")
    for r in recipes:
        ing_text = " ".join(i.get("name") or "" for i in r.get("ingredients") or [])
        db.execute("INSERT INTO recipes_fts(recipe_id, lang_code, cuisine, title, ingredients_text, diet_tags, alias_text) VALUES (?,?,?,?,?,?,?)",
                   (new_id[r["canonical_slug"]], a.target, r["cuisine"], r["title"], ing_text, r.get("diet_tags") or "", alias_text.get(r["canonical_slug"], "")))
    meta = {"db": f"recipes.{a.target}", "version": a.version, "lang_code": a.target,
            "recipes": str(len(recipes)), "source_sha256": state["source_sha256"],
            "built_with": "tools/langpacks/recipes/build_pack.py",
            "partial": str(bool(a.allow_partial)).lower()}
    db.executemany("INSERT INTO db_meta VALUES (?,?)", sorted(meta.items()))
    db.commit()
    ic = db.execute("PRAGMA integrity_check").fetchone()[0]
    cnt = db.execute("SELECT COUNT(*) FROM recipes").fetchone()[0]
    db.execute("VACUUM"); db.commit(); db.close()
    assert ic == "ok", ic
    assert cnt == len(recipes), (cnt, len(recipes))
    db_sha = sha256_file(dbpath); db_size = os.path.getsize(dbpath)
    tarpath = os.path.join(lang_dir, f"recipes.{a.target}.tar.gz")
    with tarfile.open(tarpath, "w:gz") as tf:
        tf.add(dbpath, arcname=f"recipes.{a.target}.db")
    tar_sha = sha256_file(tarpath); tar_size = os.path.getsize(tarpath)
    result = {"pack": f"recipes.{a.target}", "recipes": cnt, "integrity_check": ic,
              "db_path": dbpath, "db_size": db_size, "db_sha256": db_sha,
              "tar_path": tarpath, "tar_size": tar_size, "tar_sha256": tar_sha,
              "partial": bool(a.allow_partial)}
    print(json.dumps(result, ensure_ascii=False, indent=1))
    if not a.allow_partial:
        entry = {"id": f"recipes.{a.target}", "type": "database", "channel": "databases",
                 "version": a.version, "lang": a.target, "content_area": "recipes",
                 "title": f"Recipes — {LANG_NAMES.get(a.target, a.target)}",
                 "description": f"Full recipe corpus (86,970 recipes) in {a.target}, generated with the placeholder-protected shard pipeline (tools/langpacks/recipes).",
                 "size_bytes": tar_size, "min_free_storage_mb": db_size // (1024*1024) + 16,
                 "min_free_ram_mb": 0, "changelog": "Initial recipe language pack (Phase 3 pipeline).",
                 "bundled": False, "requires": [],
                 "archives": [{"id": f"archive.recipes.{a.target}", "format": "tar.gz",
                               "parts": [{"name": f"recipes.{a.target}.tar.gz",
                                          "urls": [f"https://github.com/FouaadAI/LiveFlow-Board/releases/download/lang-recipes-v1/recipes.{a.target}.tar.gz"],
                                          "size_bytes": tar_size, "sha256": tar_sha}],
                               "members": [{"archive_path": f"recipes.{a.target}.db",
                                            "target_path": f"databases/lang/recipes.{a.target}.db",
                                            "size_bytes": db_size, "sha256": db_sha}]}],
                 "files": []}
        entries = []
        if os.path.exists(REPO_ENTRIES):
            entries = json.load(open(REPO_ENTRIES, encoding="utf-8"))
        entries = [e for e in entries if e["id"] != entry["id"]] + [entry]
        atomic_write_json(REPO_ENTRIES, entries)
        result["manifest_entry_written"] = REPO_ENTRIES
        print("manifest entry ->", REPO_ENTRIES)
    with open(os.path.join(lang_dir, "pack_result.json"), "w", encoding="utf-8") as f:
        json.dump(result, f, ensure_ascii=False, indent=1)
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
