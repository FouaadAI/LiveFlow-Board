"""LiveFlow OS - modules/recipes_engine.py

Recipe engine (Phase 3b, item 3) over storage/recipes.db.

DB shape (tools/build_recipes_db.py): recipes (canonical_slug UNIQUE,
ingredients_json [{name, amount, unit, optional}], steps_json
[{step, text, timer_sec}]), recipe_aliases (title variants, dialect),
recipes_fts (FTS5: recipe_id UNINDEXED, lang_code, cuisine, title,
ingredients_text, diet_tags).

Features:
  - FTS5 MATCH search with alias LIKE fallback, dedupe by recipe id
  - serving scale 0.5..4.0 (None amounts stay None)
  - aggregated shopping list items
  - stepwise cooking guide with timer metadata + voice announce
  - user-created recipe insert (parameterized SQL, slug collision loop,
    matching FTS row); strict input type validation

Voice parity: injected voice hook called defensively; key actions also
return spoken summaries (German).
"""

from __future__ import annotations

import json
import re
import sqlite3
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, Iterator, List, Optional, Tuple, Union

SCALE_MIN = 0.5
SCALE_MAX = 4.0
MAX_INGREDIENTS = 200
MAX_STEPS = 100

# Phase 14 healthy-kitchen constants live in recipes_healthy_ext (owner of
# them); this module imports them at the BOTTOM (after RecipesEngine is
# defined) so the mixin attaches without a circular import.


def _utcnow_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _announce(voice: Any, text: str) -> None:
    if not voice:
        return
    try:
        announce = getattr(voice, "announce", None)
        if callable(announce):
            announce(text)
        elif callable(voice):
            voice(text)
    except Exception:
        pass


_SLUG_RE = re.compile(r"[^a-z0-9]+")


def _slugify(title: str) -> str:
    slug = _SLUG_RE.sub("-", (title or "").casefold()).strip("-")
    return slug or "rezept"


class RecipesEngine:
    """Read-mostly recipe service; writes ONLY user-created recipes."""

    def __init__(self, recipes_db: Union[str, Path], voice: Any = None) -> None:
        self.db_path = Path(recipes_db)
        if not self.db_path.exists():
            raise FileNotFoundError(f"recipes db not found: {self.db_path}")
        self.voice = voice

    # ------------------------------------------------------------------
    def _connect(self) -> sqlite3.Connection:
        conn = sqlite3.connect(str(self.db_path))
        conn.execute("PRAGMA foreign_keys=ON")
        return conn

    # ------------------------------------------------------------------
    # search
    # ------------------------------------------------------------------
    def search(self, query: str, cuisine: Optional[str] = None,
               lang: Optional[str] = None, limit: int = 10) -> List[Dict[str, Any]]:
        """FTS5 MATCH first, alias-join fallback second; dedupe by recipe id.

        Returns dicts: id, title, cuisine, servings, mins (prep+cook).
        """
        if not isinstance(query, str) or not query.strip():
            raise ValueError("query must be a non-empty string")
        if limit is None or not isinstance(limit, int) or isinstance(limit, bool) \
                or limit < 1:
            raise ValueError("limit must be int >= 1")
        query = query.strip()
        if len(query) > 120:
            raise ValueError("query too long (max 120 chars)")

        conn = self._connect()
        try:
            results: Dict[int, Dict[str, Any]] = {}

            def _row_to_dict(row: Tuple) -> Dict[str, Any]:
                prep = row[5] or 0
                cook = row[6] or 0
                return {"id": row[0], "title": row[1], "cuisine": row[2],
                        "servings": row[3], "mins": int(prep) + int(cook),
                        "lang_code": row[4]}

            # 1) full-text path (guarded: FTS syntax errors -> skip)
            fts_query = ' '.join(
                tok for tok in re.findall(r"[\w\u0600-\u06ff\u0400-\u04ff]+", query)
                if tok)[:120]
            if fts_query:
                base = ("SELECT r.id, r.title, r.cuisine, r.servings, r.lang_code, "
                        "r.prep_minutes, r.cook_minutes FROM recipes_fts f "
                        "JOIN recipes r ON r.id=f.recipe_id WHERE recipes_fts MATCH ?")
                params: List[Any] = [fts_query]
                if cuisine:
                    base += " AND r.cuisine=?"
                    params.append(cuisine.strip().lower())
                if lang:
                    base += " AND r.lang_code=?"
                    params.append(lang.strip().lower())
                base += " ORDER BY rank LIMIT ?"
                params.append(limit)
                try:
                    for row in conn.execute(base, params).fetchall():
                        results[row[0]] = _row_to_dict(row)
                except sqlite3.OperationalError:
                    results.clear()

            # 2) alias fallback (LIKE against recipe_aliases, case-insensitive)
            if not results:
                like = f"%{query.casefold()}%"
                base = ("SELECT r.id, r.title, r.cuisine, r.servings, r.lang_code, "
                        "r.prep_minutes, r.cook_minutes FROM recipes r "
                        "JOIN recipe_aliases a ON a.recipe_id = r.id "
                        "WHERE lower(a.alias_title) LIKE ?")
                params = [like]
                if cuisine:
                    base += " AND r.cuisine=?"
                    params.append(cuisine.strip().lower())
                if lang:
                    base += " AND r.lang_code=?"
                    params.append(lang.strip().lower())
                base += " ORDER BY r.id LIMIT ?"
                params.append(limit)
                for row in conn.execute(base, params).fetchall():
                    results[row[0]] = _row_to_dict(row)

            # 3) final title-LIKE safety net so a plain substring still hits
            if not results:
                like = f"%{query.casefold()}%"
                base = ("SELECT id, title, cuisine, servings, lang_code, "
                        "prep_minutes, cook_minutes FROM recipes "
                        "WHERE lower(title) LIKE ?")
                params = [like]
                if cuisine:
                    base += " AND cuisine=?"
                    params.append(cuisine.strip().lower())
                if lang:
                    base += " AND lang_code=?"
                    params.append(lang.strip().lower())
                base += " ORDER BY id LIMIT ?"
                params.append(limit)
                for row in conn.execute(base, params).fetchall():
                    results[row[0]] = _row_to_dict(row)

            return [results[k] for k in sorted(results)][:limit]
        finally:
            conn.close()

    # ------------------------------------------------------------------
    # detail + scaling
    # ------------------------------------------------------------------
    def get(self, recipe_id: int) -> Dict[str, Any]:
        """Full recipe dict incl. parsed ingredients/steps (voice-facing)."""
        if not isinstance(recipe_id, int) or isinstance(recipe_id, bool) or recipe_id < 1:
            raise ValueError("recipe_id must be int >= 1")
        conn = self._connect()
        try:
            row = conn.execute(
                "SELECT id, canonical_slug, lang_code, text_dir, country_code, cuisine, "
                "category, prep_minutes, cook_minutes, servings, difficulty, title, "
                "summary, ingredients_json, steps_json, diet_tags, source_name, "
                "is_user_created FROM recipes WHERE id=?", (recipe_id,)).fetchone()
            if row is None:
                raise ValueError(f"unknown recipe id {recipe_id}")
            recipe = {
                "id": row[0], "canonical_slug": row[1], "lang_code": row[2],
                "text_dir": row[3], "country_code": row[4], "cuisine": row[5],
                "category": row[6], "prep_minutes": row[7], "cook_minutes": row[8],
                "servings": row[9], "difficulty": row[10], "title": row[11],
                "summary": row[12],
                "ingredients": json.loads(row[13] or "[]"),
                "steps": json.loads(row[14] or "[]"),
                "diet_tags": json.loads(row[15] or "[]"),
                "source_name": row[16], "is_user_created": bool(row[17]),
            }
            recipe["spoken_summary"] = (
                f"Rezept {recipe['title']}: {len(recipe['ingredients'])} Zutaten, "
                f"{len(recipe['steps'])} Schritte, {recipe['servings']} Portionen")
            return recipe
        finally:
            conn.close()

    @staticmethod
    def scale_ingredient(ing: Dict[str, Any], factor: float) -> Dict[str, Any]:
        """Scale one ingredient's amount; None/absent stays None/absent."""
        out = dict(ing)
        amount = out.get("amount")
        if amount is not None:
            try:
                out["amount"] = round(float(amount) * factor, 3)
            except (TypeError, ValueError):
                out["amount"] = amount
        return out

    def scale(self, recipe_id: int, factor: float) -> Dict[str, Any]:
        """Scaled ingredients for factor 0.5..4.0; DB is never modified."""
        if isinstance(factor, bool) or not isinstance(factor, (int, float)) \
                or not SCALE_MIN <= factor <= SCALE_MAX:
            raise ValueError(f"factor must be {SCALE_MIN}..{SCALE_MAX}, got {factor}")
        recipe = self.get(recipe_id)
        scaled = [self.scale_ingredient(i, factor) for i in recipe["ingredients"]]
        return {
            "recipe_id": recipe_id, "factor": factor,
            "servings": round(recipe["servings"] * factor, 2) if recipe["servings"] else None,
            "ingredients": scaled,
            "spoken_summary": (f"Zutaten für {factor:g}x skaliert: "
                               f"{len(scaled)} Positionen"),
        }

    # ------------------------------------------------------------------
    # shopping list
    # ------------------------------------------------------------------
    def shopping_list_add(self, recipe_id: int, servings: int,
                          existing_list: Optional[List[Dict[str, Any]]] = None
                          ) -> List[Dict[str, Any]]:
        """Grocery items for target servings (name + unit aggregated amounts).

        existing_list: optional prior items [{'name','amount','unit'}] that
        get merged (same name+unit sums amounts). Pure function: DB untouched.
        """
        if servings is None or not isinstance(servings, int) or isinstance(servings, bool) \
                or servings < 1 or servings > 50:
            raise ValueError("servings must be int 1..50")
        recipe = self.get(recipe_id)
        merged: Dict[Tuple[str, str], Dict[str, Any]] = {}
        for item in (existing_list or []):
            if not isinstance(item, dict) or "name" not in item:
                raise ValueError("existing_list items must be dicts with 'name'")
            key = (str(item["name"]).casefold(), str(item.get("unit") or ""))
            entry = {"name": item["name"], "unit": item.get("unit"),
                     "amount": item.get("amount")}
            if key in merged and merged[key]["amount"] is not None \
                    and entry["amount"] is not None:
                try:
                    merged[key]["amount"] = round(
                        float(merged[key]["amount"]) + float(entry["amount"]), 3)
                    continue
                except (TypeError, ValueError):
                    pass
            merged[key] = entry

        factor = servings / recipe["servings"] if recipe["servings"] else 1.0
        for ing in recipe["ingredients"]:
            name = ing.get("name")
            amount = ing.get("amount")
            unit = ing.get("unit")
            if amount is not None:
                try:
                    amount = round(float(amount) * factor, 3)
                except (TypeError, ValueError):
                    pass
            key = (str(name).casefold(), str(unit or ""))
            if key in merged:
                prior = merged[key]
                if prior["amount"] is None or amount is None:
                    prior["amount"] = prior["amount"] if amount is None else amount
                else:
                    try:
                        prior["amount"] = round(float(prior["amount"]) + float(amount), 3)
                    except (TypeError, ValueError):
                        pass
            else:
                merged[key] = {"name": name, "amount": amount, "unit": unit}
        items = list(merged.values())
        _announce(self.voice, f"Einkaufsliste für {recipe['title']}: "
                              f"{len(items)} Positionen")
        return items

    # ------------------------------------------------------------------
    # cooking guide
    # ------------------------------------------------------------------
    def cooking_steps(self, recipe_id: int) -> List[Dict[str, Any]]:
        """Ordered step dicts with step number, text and timer_sec."""
        recipe = self.get(recipe_id)
        steps = []
        for s in recipe["steps"]:
            if not isinstance(s, dict):
                continue
            timer = s.get("timer_sec")
            if timer is not None:
                try:
                    timer = int(timer)
                except (TypeError, ValueError):
                    timer = None
            steps.append({
                "step": int(s.get("step") or len(steps) + 1),
                "text": s.get("text") or "",
                "timer_sec": timer,
            })
        return steps

    def current_step(self, recipe_id: int, idx: int) -> Dict[str, Any]:
        """Step at 0-based idx with position metadata for the stepwise UI."""
        steps = self.cooking_steps(recipe_id)
        if not isinstance(idx, int) or isinstance(idx, bool):
            raise ValueError("idx must be int")
        if not 0 <= idx < len(steps):
            raise ValueError(f"idx must be 0..{len(steps) - 1}, got {idx}")
        step = dict(steps[idx])
        step["index"] = idx
        step["is_last"] = idx == len(steps) - 1
        step["total_steps"] = len(steps)
        return step

    def iterate_steps(self, recipe_id: int) -> Iterator[Dict[str, Any]]:
        """Generator over steps for the guided-cooking loop."""
        for idx in range(len(self.cooking_steps(recipe_id))):
            yield self.current_step(recipe_id, idx)

    def start_cooking(self, recipe_id: int) -> Dict[str, Any]:
        """Entry point for cook mode: steps list + spoken intro."""
        steps = self.cooking_steps(recipe_id)
        recipe = self.get(recipe_id)
        summary = (f"Kochmodus gestartet: {recipe['title']}, "
                   f"{len(steps)} Schritte")
        _announce(self.voice, summary)
        return {"recipe_id": recipe_id, "title": recipe["title"],
                "steps": steps, "total_steps": len(steps),
                "spoken_summary": summary}

    def announce_step(self, step: Dict[str, Any], voice: Any = None) -> Dict[str, Any]:
        """Push 'Schritt N von M: <text>' through the voice hook."""
        if not isinstance(step, dict) or "step" not in step:
            raise ValueError("step must be a dict with 'step'")
        total = step.get("total_steps")
        number = step.get("step")
        text = step.get("text") or ""
        if total:
            summary = f"Schritt {number} von {total}: {text}"
        else:
            summary = f"Schritt {number}: {text}"
        timer = step.get("timer_sec")
        if timer:
            summary += f", Timer {timer} Sekunden"
        voice = voice if voice is not None else self.voice
        _announce(voice, summary)
        return {"spoken_summary": summary, "step": number,
                "timer_sec": timer}

    # ------------------------------------------------------------------
    # user-created recipes (single writable path)
    # ------------------------------------------------------------------
    def add_user_recipe(self, title: str, cuisine: str, servings: int,
                        ingredients: List[Dict[str, Any]],
                        steps: List[Dict[str, Any]], lang_code: str = "en",
                        text_dir: str = "ltr") -> Dict[str, Any]:
        """Insert a user recipe (is_user_created=1) + matching FTS row.

        Validates ALL input types (ValueError on anything unexpected),
        resolves canonical_slug collisions with a numeric suffix loop and
        writes via parameterized SQL only.
        """
        if not isinstance(title, str) or not title.strip():
            raise ValueError("title must be a non-empty string")
        if not isinstance(cuisine, str) or not cuisine.strip():
            raise ValueError("cuisine must be a non-empty string")
        if not isinstance(servings, int) or isinstance(servings, bool) \
                or servings < 1 or servings > 50:
            raise ValueError("servings must be int 1..50")
        if not isinstance(ingredients, list) or not ingredients \
                or len(ingredients) > MAX_INGREDIENTS:
            raise ValueError(f"ingredients must be a non-empty list (max {MAX_INGREDIENTS})")
        if not isinstance(steps, list) or not steps or len(steps) > MAX_STEPS:
            raise ValueError(f"steps must be a non-empty list (max {MAX_STEPS})")
        if not isinstance(lang_code, str) or not lang_code.strip():
            raise ValueError("lang_code must be a non-empty string")
        if text_dir not in ("ltr", "rtl"):
            raise ValueError("text_dir must be 'ltr' or 'rtl'")

        clean_ings: List[Dict[str, Any]] = []
        for ing in ingredients:
            if not isinstance(ing, dict) or not isinstance(ing.get("name"), str) \
                    or not ing["name"].strip():
                raise ValueError("each ingredient needs a non-empty 'name' string")
            amount = ing.get("amount")
            if amount is not None and (isinstance(amount, bool)
                                       or not isinstance(amount, (int, float))):
                raise ValueError("ingredient 'amount' must be number or None")
            unit = ing.get("unit")
            if unit is not None and not isinstance(unit, str):
                raise ValueError("ingredient 'unit' must be string or None")
            clean_ings.append({"name": ing["name"].strip(),
                               "amount": amount, "unit": unit,
                               "optional": bool(ing.get("optional", False))})
        clean_steps: List[Dict[str, Any]] = []
        for i, st in enumerate(steps, start=1):
            if not isinstance(st, dict) or not isinstance(st.get("text"), str) \
                    or not st["text"].strip():
                raise ValueError("each step needs a non-empty 'text' string")
            timer = st.get("timer_sec")
            if timer is not None and (isinstance(timer, bool)
                                      or not isinstance(timer, (int, float)) or timer < 0):
                raise ValueError("step 'timer_sec' must be non-negative number or None")
            clean_steps.append({"step": int(st.get("step") or i),
                                "text": st["text"].strip(),
                                "timer_sec": int(timer) if timer else None})

        cuisine = cuisine.strip().lower()
        lang_code = lang_code.strip().lower()
        now = _utcnow_iso()
        conn = self._connect()
        try:
            base_slug = _slugify(title)
            slug = base_slug
            suffix = 2
            while True:
                hit = conn.execute("SELECT 1 FROM recipes WHERE canonical_slug=?",
                                   (slug,)).fetchone()
                if not hit:
                    break
                slug = f"{base_slug}-{cuisine[:20]}-{suffix}"
                suffix += 1
                if suffix > 1000:
                    slug = f"{base_slug}-{now.replace(':', '').replace('-', '')}"
                    break
            cur = conn.execute(
                "INSERT INTO recipes(canonical_slug, lang_code, text_dir, country_code, "
                "cuisine, category, prep_minutes, cook_minutes, servings, difficulty, "
                "title, summary, ingredients_json, steps_json, nutrition_json, "
                "diet_tags, source_name, is_user_created, created_at, updated_at) "
                "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,1,?,?)",
                (slug, lang_code, text_dir, None, cuisine, None, None, None,
                 servings, "user", title.strip(), None,
                 json.dumps(clean_ings, ensure_ascii=False),
                 json.dumps(clean_steps, ensure_ascii=False), None, "[]",
                 "user", now, now))
            recipe_id = cur.lastrowid
            ings_text = " ".join(i["name"] for i in clean_ings)
            conn.execute(
                "INSERT INTO recipes_fts(recipe_id, lang_code, cuisine, title, "
                "ingredients_text, diet_tags) VALUES(?,?,?,?,?,?)",
                (recipe_id, lang_code, cuisine, title.strip(), ings_text, "[]"))
            conn.commit()
            return {
                "id": recipe_id, "canonical_slug": slug, "title": title.strip(),
                "cuisine": cuisine, "servings": servings,
                "ingredients": clean_ings, "steps": clean_steps,
                "spoken_summary": (f"Eigenes Rezept gespeichert: {title.strip()}, "
                                   f"{len(clean_steps)} Schritte"),
            }
        finally:
            conn.close()


# ---------------------------------------------------------------------------
# Phase 14 wiring: healthy kitchen smart layer (mixin onto the engine)
# ---------------------------------------------------------------------------
from modules.recipes_healthy_ext import (RecipesHealthyMixin,  # noqa: E402
                                         estimate_nutrition,
                                         classify_step_pictogram,
                                         HEALTHY_CATEGORY,
                                         HEALTHY_MEAL_TAGS,
                                         HEALTHY_SWEET_TAGS,
                                         HEALTHY_EXCLUDE_TAGS,
                                         LIGHT_DIET_TAGS,
                                         blobs_union)

# attach the healthy-kitchen API as real methods on the published class
# (bit-identical behaviour for everything else; no class redefinition)
for _name, _method in vars(RecipesHealthyMixin).items():
    if not _name.startswith("__") and callable(_method):
        setattr(RecipesEngine, _name, _method)
