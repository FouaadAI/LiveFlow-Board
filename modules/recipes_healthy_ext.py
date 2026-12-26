
# ===========================================================================
# Phase 14: Gesunde Küche (healthy meals/sweets/light) + smart nutrition
# ===========================================================================
from __future__ import annotations

import json
import re
import sqlite3
from typing import Any, Dict, List, Optional

# ---------------------------------------------------------------------------
# healthy kitchen constants (owner of this module; recipes_engine re-imports)
# ---------------------------------------------------------------------------
HEALTHY_CATEGORY = ("healthy_meals", "healthy_sweets", "light_diet")
HEALTHY_MEAL_TAGS = ("vegetarian", "vegan", "salad", "vegetable", "soup",
                     "grain", "fish", "fruit", "bean", "lentil")
HEALTHY_SWEET_TAGS = ("fruit", "yogurt", "apple", "berry", "banana", "oat",
                      "honey", "dates", "smoothie")
HEALTHY_EXCLUDE_TAGS = ("fry", "fried", "bacon", "cream cake", "candied",
                        "syrup pack", "deep-fried")
LIGHT_DIET_TAGS = HEALTHY_MEAL_TAGS + HEALTHY_SWEET_TAGS

# deterministic nutrition ESTIMATION constants (never presented as analysed
# values; every surface carries estimated=True + est. marker):
NUTRITION_BASE_KCAL_PER_100G = {   # rough reference per ingredient keyword
    "oil": 8.0, "butter": 7.2, "sugar": 4.0, "honey": 3.0, "syrup": 2.6,
    "flour": 3.6, "cheese": 3.5, "parmesan": 4.3, "feta": 2.6,
    "meat": 2.3, "beef": 2.8, "chicken": 2.2, "pork": 2.9, "lamb": 2.9,
    "bacon": 4.2, "fish": 1.6, "salmon": 2.1, "shrimp": 0.99,
    "egg": 1.5, "eggs": 1.5, "milk": 0.6, "yogurt": 0.7, "cream": 3.4,
    "rice": 1.3, "pasta": 1.3, "spaghetti": 1.3, "macaroni": 1.3,
    "penne": 1.3, "noodle": 1.3, "potato": 0.8, "bread": 2.7,
    "tortilla": 3.0, "fruit": 0.6, "apple": 0.52, "banana": 0.89,
    "berry": 0.5, "berries": 0.5, "vegetable": 0.35, "spinach": 0.23,
    "broccoli": 0.34, "salad": 0.15, "tomato": 0.18, "carrot": 0.41,
    "bean": 1.2, "chickpea": 1.6, "lentil": 1.2, "tofu": 0.76,
    "nut": 6.0, "almond": 5.8, "walnut": 6.5, "peanut": 5.7,
    "oat": 3.7, "oats": 3.7, "quinoa": 3.7, "grain": 3.2, "oil ": 8.0,
}
NUTRITION_PROTO_KCAL_PER_100G = {  # protein g per 100 g reference
    "meat": 0.26, "beef": 0.26, "chicken": 0.27, "pork": 0.27,
    "lamb": 0.25, "fish": 0.19, "shrimp": 0.20, "salmon": 0.20,
    "egg": 0.13, "egg ": 0.13, "eggs": 0.13, "milk": 0.034,
    "cheese": 0.25, "parmesan": 0.36, "feta": 0.14, "yogurt": 0.035,
    "bean": 0.08, "chickpea": 0.09, "lentil": 0.09, "tofu": 0.08,
    "nut": 0.16, "almond": 0.21, "walnut": 0.15,
    "oat": 0.10, "oats": 0.10, "quinoa": 0.14, "spaghetti": 0.05,
    "macaroni": 0.05, "noodle": 0.05, "pasta": 0.05, "penne": 0.05,
    "rice": 0.026, "bread": 0.08, "tortilla": 0.06, "potato": 0.02,
    "vegetable": 0.018, "spinach": 0.024, "broccoli": 0.03,
    "fruit": 0.006,
}
UNIT_GRAMS = {"g": 1.0, "gram": 1.0, "grams": 1.0, "kg": 1000.0,
              "ml": 1.0, "tbsp": 15.0, "tsp": 5.0,
              "cup": 240.0, "cups": 240.0, "piece": 80.0, "pieces": 80.0,
              "clove": 3.0, "slice": 25.0, "pinch": 1.0, "tbl": 15.0,
              "tablespoon": 15.0, "teaspoon": 5.0, "oz": 28.0, "ounce": 28.0,
              "lb": 454.0, "pound": 454.0, "can": 240.0, "cans": 240.0,
              "jar": 200.0, "package": 250.0, "pack": 250.0, "clove ": 3.0,
              "medium": 100.0, "large": 120.0, "small": 60.0, "serving": 150.0}

if False:   # typing only (circular import guard: runtime import is lazy)
    from modules.recipes_engine import RecipesEngine  # noqa: F401


class RecipesHealthyMixin:
    """Healthy-kitchen filter + calorie/protein goal ranking (offline,
    deterministic; estimated nutrition values are always FLAGGED)."""

    # ------------------------------------------------------------------
    @staticmethod
    def _tags_of(recipe: Dict[str, Any]) -> List[str]:
        """diet_tags lowercased (dict row payload from _fetch_batch)."""
        tags = recipe.get("diet_tags")
        return [str(t).casefold() for t in (tags or [])]

    # healthy_categories lives on the engine (self._connect etc.)

    def healthy_categories(self) -> List[Dict[str, Any]]:
        """The 3 healthy categories with i18n labels."""
        from modules import i18n
        out = []
        for cat in HEALTHY_CATEGORY:
            out.append({"category": cat,
                        "label": i18n.t("healthy.category." + cat, "de")})
        return out

    @staticmethod
    def _healthy_match(rec: Dict[str, Any], category: str) -> bool:
        """Pure tag matcher (no DB) — the category rules are strict."""
        tags = RecipesHealthyMixin._tags_of(rec)
        title = str(rec.get("title") or "").casefold()
        blob = " ".join([title] + tags).casefold()
        if any(bad in blob for bad in HEALTHY_EXCLUDE_TAGS):
            return False
        if category == "healthy_sweets":
            is_sweetish = "dessert" in blob or "sweet" in blob \
                or "pudding" in blob
            return is_sweetish and any(t in blob for t in HEALTHY_SWEET_TAGS)
        if category == "light_diet":
            if sum(1 for t in HEALTHY_MEAL_TAGS if t in blob) < 2:
                return False
            return any(k in blob for k in ("salad", "soup", "broth",
                                           "steamed", "grilled"))
        # healthy_meals default: NOT dessert + a healthy staple tag
        return ("dessert" not in blob) and \
            any(t in blob for t in HEALTHY_MEAL_TAGS)

    def _fetch_batch(self, limit: int, category: Optional[str],
                     max_minutes: Optional[int]) -> List[Dict[str, Any]]:
        """Read a bounded candidate batch from recipes.db (read-only)."""
        conn = self._connect()
        try:
            base = ("SELECT id, title, cuisine, servings, lang_code, "
                    "prep_minutes, cook_minutes, diet_tags, category "
                    "FROM recipes WHERE diet_tags IS NOT NULL "
                    "AND diet_tags NOT IN ('[]', '')")
            params: List[Any] = []
            if category == "healthy_sweets":
                base += (" AND (lower(diet_tags) LIKE ? "
                         "OR lower(category) LIKE ?)")
                params += ["%dessert%", "%dessert%"]
            elif category in ("healthy_meals", "light_diet"):
                base += " AND lower(diet_tags) NOT LIKE '%dessert%'"
            if max_minutes is not None:
                if not isinstance(max_minutes, int) \
                        or isinstance(max_minutes, bool) \
                        or not 1 <= max_minutes <= 600:
                    raise ValueError("max_minutes must be int 1..600")
                base += (" AND COALESCE(prep_minutes,0)+"
                         "COALESCE(cook_minutes,0) <= ?")
                params.append(max_minutes)
            base += " ORDER BY id LIMIT ?"
            params.append(max(1, min(int(limit), 4000)))
            rows = conn.execute(base, params).fetchall()
        finally:
            conn.close()
        out = []
        for r in rows:
            try:
                tags = json.loads(r[7] or "[]")
            except json.JSONDecodeError:
                tags = []
            out.append({"id": r[0], "title": r[1], "cuisine": r[2],
                        "servings": r[3] or 1, "lang_code": r[4],
                        "mins": int(r[5] or 0) + int(r[6] or 0),
                        "prep_minutes": r[5], "cook_minutes": r[6],
                        "diet_tags": tags, "category": r[8]})
        return out

    def healthy_recipes(self, category: str = "healthy_meals",
                        limit: int = 12,
                        max_kcal: Optional[int] = None,
                        min_protein_g: Optional[float] = None,
                        goal_protein_pct: Optional[float] = None,
                        max_minutes: Optional[int] = None
                        ) -> Dict[str, Any]:
        """Smart healthy selection + calorie/protein goal ranking.

        category: healthy_meals | healthy_sweets | light_diet
        max_kcal: soft calorie LIMIT (per portion, estimated) -> filters.
        min_protein_g: protein goal filter (per portion, estimated).
        goal_protein_pct: prefer the target protein share when ranking
            (0..100).
        Every result carries an ESTIMATED nutrition block and the
        estimated flag True (never presented as analysed values).
        """
        from modules import i18n
        if category not in HEALTHY_CATEGORY:
            raise ValueError("category must be one of " +
                             ",".join(HEALTHY_CATEGORY))
        if max_kcal is not None and (isinstance(max_kcal, bool)
                                     or not isinstance(max_kcal, (int, float))
                                     or not 20 <= max_kcal <= 5000):
            raise ValueError("max_kcal must be number 20..5000")
        if min_protein_g is not None and (isinstance(min_protein_g, bool)
                                          or not isinstance(min_protein_g,
                                                            (int, float))
                                          or not 0 <= min_protein_g <= 300):
            raise ValueError("min_protein_g must be number 0..300")
        if goal_protein_pct is not None and \
                (isinstance(goal_protein_pct, bool)
                 or not isinstance(goal_protein_pct, (int, float))
                 or not 0 <= goal_protein_pct <= 100):
            raise ValueError("goal_protein_pct must be number 0..100")

        batch = self._fetch_batch(4000, category, max_minutes)
        matched: List[Dict[str, Any]] = []
        for rec in batch:
            if not self._healthy_match(rec, category):
                continue
            matched.append(rec)
        # two-stage scoring to keep the CM5 within budget: cheap pre-score
        # (tags + minutes) narrows to the shortlist BEFORE the per-recipe
        # nutrition pass (each full recipe read is a single indexed fetch).
        prescored: List[Tuple[float, Dict[str, Any]]] = []
        for rec in matched:
            pre = 100.0 - min(60.0, rec["mins"] / 6.0)
            prescored.append((pre, rec))
        prescored.sort(key=lambda t: -t[0])
        scored: List[Dict[str, Any]] = []
        for _pre, rec in prescored[:400]:      # nutrition pass cap (CM5)
            full = self.get(int(rec["id"]))
            servings = int(max(1, full.get("servings") or 1))
            nut = estimate_nutrition(full, servings=servings)
            if max_kcal is not None and \
                    nut["calories_per_portion"] > float(max_kcal):
                continue
            if min_protein_g is not None and \
                    nut["protein_g_per_portion"] < float(min_protein_g):
                continue
            score = 50.0 + _pre * 0.4
            if goal_protein_pct is not None:
                score += max(0.0, 50.0 - abs(
                    nut["protein_share_pct"] - float(goal_protein_pct)))
            kcal = nut["calories_per_portion"]
            if kcal > 0:
                score += max(0.0, 30.0 - (kcal / 25.0))
            else:
                score -= 15.0              # estimable candidates win
            scored.append({**rec, "servings": servings,
                           "nutrition_estimated": nut,
                           "score": round(score, 2)})
        scored.sort(key=lambda r: -r["score"])
        top = scored[:max(1, min(int(limit), 50))]
        label = i18n.t("healthy.category." + category, "de")
        for r in top:
            n = r["nutrition_estimated"]
            r["spoken_summary"] = (
                f"{label}: {r['title']} ca. {n['calories_per_portion']} kcal, "
                f"Protein ca. {n['protein_g_per_portion']} g (Geschaetzt)")
        return {"ok": True, "category": category, "label": label,
                "matched": len(matched), "results": top,
                "filters": {"max_kcal": max_kcal,
                            "min_protein_g": min_protein_g,
                            "goal_protein_pct": goal_protein_pct,
                            "max_minutes": max_minutes},
                "nutrition_note": "estimated_values_flagged",
                "spoken_summary": (f"Gesunde Auswahl: {len(top)}"
                                   if top else "")}

    # ------------------------------------------------------------------
    def nutrition_for(self, recipe_id: int, servings: Optional[int] = None
                      ) -> Dict[str, Any]:
        """ESTIMATED nutrition for one recipe (per portion + total); the
        source marker 'estimated_formula' stays honest; DB read-only."""
        recipe = self.get(recipe_id)
        target = servings if servings is not None else \
            (recipe.get("servings") or 1)
        if not isinstance(target, int) or isinstance(target, bool) \
                or not 1 <= target <= 50:
            raise ValueError("servings must be int 1..50")
        nut = estimate_nutrition(recipe, servings=target)
        nut["recipe_id"] = recipe_id
        nut["title"] = recipe["title"]
        nut["scaled_from_servings"] = recipe.get("servings") or 1
        nut["nut_source"] = "estimated_formula"   # klar gekennzeichnet
        return nut

    # ------------------------------------------------------------------
    def healthy_cook_guide(self, recipe_id: int) -> Dict[str, Any]:
        """Stepwise cook guidance WITH generated SVG visuals (pictogram per
        step + timer bars) - pure local generation, no assets."""
        recipe = self.get(recipe_id)
        steps = self.cooking_steps(recipe_id)
        from ui import svg_visuals
        visual_steps = []
        for s in steps:
            kind = classify_step_pictogram(s.get("text") or "")
            pict = svg_visuals.pictogram(kind, label=s["text"][:40])
            timer = None
            if s.get("timer_sec"):
                timer = svg_visuals.timer_bar(0, int(s["timer_sec"]),
                                              label=s["text"][:32])
            visual_steps.append({**s, "pictogram_kind": kind,
                                 "svg": pict["svg"],
                                 "timer_svg": timer["svg"] if timer else None})
        return {"ok": True, "recipe_id": recipe_id, "title": recipe["title"],
                "steps": visual_steps, "total_steps": len(visual_steps),
                "spoken_summary": (f"Visuelle Kochfuehrung: "
                                   f"{len(visual_steps)} Schritte")}


def blobs_union(tags: Any, title: str, extra: str) -> str:
    """Tiny helper: join tags + title + extra for matchers."""
    joined = " ".join(str(t) for t in (tags or []))
    return " ".join((joined, title, extra)).casefold()


def classify_step_pictogram(step_text: str) -> str:
    """Deterministic step-text -> pictogram kind classifier (matches BOTH
    raw umlaut and accent-folded/ue-typed variants)."""
    t = (step_text or "").casefold()
    # fold ue->u style variants AND raw umlauts for German verbs
    import unicodedata as _un
    folded = "".join(c for c in _un.normalize("NFD", t)
                     if not _un.combining(c)).casefold()
    t = t + " " + folded
    if any(k in t for k in ("cut", "chop", "dice", "slice", "schneid",
                            "hack", "schal", "schael")):
        return "cut"
    if any(k in t for k in ("bake", "oven", "backe", "im ofen",
                            "im oven")) or re.search(r"\bback", t):
        return "oven"
    if any(k in t for k in ("boil", "simmer", "koch", "sied", "blanch")):
        return "boil"
    if any(k in t for k in ("heat", "fry", "sear", "brat", "erhit")):
        return "heat"
    if any(k in t for k in ("stir", "mix", "whisk", "ruhr", "rühre",
                            "verruhr", "verrühre", "misch", "knet")):
        return "stir"
    if any(k in t for k in ("chill", "cool", "refrigerat", "kuhl", "kühl",
                            "kalt")):
        return "chill"
    if any(k in t for k in ("rest", "wait", "marinade", "ruhen", "ziehen",
                            "durchziehen")):
        return "rest"
    if any(k in t for k in ("plate", "serve", "servier", "anricht")):
        return "plate"
    return "mix"


def _name_gram_hints(name: str) -> float:
    """Parse embedded gram hints from noisy ingredient names like
    '1 (400g) tin Chopped tomatoes' -> 400.0 (deterministic regex; used
    ONLY inside the flagged estimator as a fallback hint)."""
    import re as _re
    m = _re.search(r"(\d{1,4}(?:[.,]\d{1,3})?)\s*(?:g\b|gr[ae]?mme?n?\b)"
                   r"|(\(\s*\d{1,4})\s*g", (name or "").casefold())
    if m:
        try:
            val = m.group(1) or (m.group(2) or "").strip("(. ")
            g = float(str(val).replace(",", "."))
            if 1 <= g <= 5000:
                return g
        except (TypeError, ValueError):
            pass
    return 0.0


def _unit_grams(unit: str) -> float:
    """Deterministic unit-to-gram reference (approximate by design; used
    ONLY inside the flagged nutrition estimator)."""
    if not unit:
        return 0.0
    return UNIT_GRAMS.get(str(unit).casefold().strip(), 0.0)


def _ingredient_factor(name: str, table: Dict[str, float]) -> float:
    """First matching keyword factor (deterministic, first-hit wins)."""
    low = (name or "").casefold()
    for keyword, factor in table.items():
        if keyword in low:
            return factor
    return 0.0


def estimate_nutrition(recipe: Dict[str, Any], servings: int = 1
                       ) -> Dict[str, Any]:
    """ESTIMATED calories + protein from the ingredient list (deterministic
    formula over the reference tables). The return value ALWAYS carries
    ``estimated: True`` - no surface may present it as measured.

    servings scaling is linear; amounts without a known unit count as a
    small generic contribution (10 kcal) to stay conservative.
    """
    servings = max(1, min(50, int(servings or 1)))
    total_g = 0.0
    kcal = 0.0
    protein = 0.0
    unknown_units = 0
    for ing in (recipe.get("ingredients") or []):
        if not isinstance(ing, dict):
            continue
        name = str(ing.get("name") or "")
        amount = ing.get("amount")
        unit = str(ing.get("unit") or "")
        grams = 0.0
        if amount is not None:
            try:
                amount_f = float(amount)
            except (TypeError, ValueError):
                amount_f = 0.0
            grams = amount_f * _unit_grams(unit)
            if grams <= 0.0:
                grams = min(120.0, amount_f * 60.0)     # generic piece ~60g
                unknown_units += 1
        else:
            # amountless rows: try the gram hint inside the raw name text
            hint = _name_gram_hints(name) or _name_gram_hints(unit)
            if hint:
                grams = hint
        kcal_factor = _ingredient_factor(name, NUTRITION_BASE_KCAL_PER_100G)
        protein_factor = _ingredient_factor(name,
                                            NUTRITION_PROTO_KCAL_PER_100G)
        if kcal_factor <= 0.0 and protein_factor <= 0.0:
            kcal_factor = 0.5                            # generic fallback
        total_g += grams
        kcal += grams * kcal_factor
        protein += grams * (protein_factor if calories_factor_valid(
            protein_factor) else 0.0)
    kcal_per_portion = max(0, int(round(kcal / max(1.0, servings))))
    protein_per_portion = round(protein / max(1.0, servings), 1)
    protein_share = round(100.0 * (protein_per_portion * 4.0)
                          / max(1.0, float(kcal_per_portion)), 1) \
        if kcal_per_portion else 0.0
    return {
        "estimated": True,
        "calories_per_portion": kcal_per_portion,
        "protein_g_per_portion": protein_per_portion,
        "protein_share_pct": min(100.0, protein_share),
        "total_kcal": int(round(kcal)),
        "total_protein_g": round(protein, 1),
        "total_grams_est": int(round(total_g)),
        "unknown_units": unknown_units,
        "servings": servings,
        "formula": "reference_table_v1",
    }


def calories_factor_valid(factor: float) -> bool:
    return isinstance(factor, (int, float)) and factor > 0
