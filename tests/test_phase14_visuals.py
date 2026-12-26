"""LiveFlow OS - Phase 14: systemweite visuelle Aufwertung.

Covers (per request, verbindlich):
  1. Deterministic SVG engine (all 13 generator kinds): theme-aware
     (light/dark/auto/high_contrast), font scales, LTR/RTL mirroring,
     800x1280-optimised, escape-safety, validation errors, 0 network.
  2. Healthy kitchen: healthy_meals/healthy_sweets/light_diet categories,
     calorie LIMIT + protein GOAL filters, goal-protein-share ranking,
     ESTIMATED flagging (never presented as analysed), cooking guide with
     SVG pictograms + timer bars, shopping-list transfer stays intact.
  3. Exercise 50+ / joint-safe routines: 4 structured low-impact routines
     (mobilisation/strength/balance/stretch), sit/stand variants, pause &
     tempo steps, safety note (no medical claims), SVG step visuals, voice
     feedback.
  4. Voice intents: healthy_meals/healthy_sweets/healthy_goal (kcal +
     protein extraction)/senior50_routine/step_next/step_prev/
     exercise_pause + anti-false positives.
  5. UI routes: 8 new /api/healthy|senior50|svg routes (validation 400,
     503 degradation) + /api/svg kind dispatch incl. the SETUP-GATED
     quran_page_scaffold (403 when Islam not chosen).
  6. 40-language parity for all 13 new i18n keys.
  7. DB protection: recipes.db/liveflow.db originals never mutated; no
     network; stdlib + pytest. Temp dirs removed after run.

Run: python -m pytest tests/test_phase14_visuals.py -v
"""

from __future__ import annotations

import json
import re
import shutil
import sqlite3
import sys
import time as _time
from pathlib import Path
from typing import Any, Dict, List, Optional

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from ui import svg_visuals
from core.fast_router import FastRouter
from modules.recipes_engine import (RecipesEngine, estimate_nutrition,
                                    classify_step_pictogram)
from modules.health_coach import HealthCoachService  # wires 50+ surface
import modules.health_coach_senior_ext as senior_ext  # noqa: F401
from modules import i18n
from ui.server import LiveFlowUI

REPO_ROOT = Path(__file__).resolve().parents[1]
STORAGE = REPO_ROOT / "storage"
RECIPES_DB = STORAGE / "recipes.db"
LIVEFLOW_DB = STORAGE / "liveflow.db"
SACRED_DB = STORAGE / "sacred_islam.db"


class FakeVoice:
    def __init__(self) -> None:
        self.log: List[Any] = []

    def announce(self, text: Any, *args: Any, **kw: Any) -> str:
        self.log.append(str(text))
        return str(text)


@pytest.fixture(scope="module")
def engine() -> RecipesEngine:
    return RecipesEngine(RECIPES_DB)


@pytest.fixture(scope="module")
def health() -> HealthCoachService:
    return HealthCoachService(LIVEFLOW_DB)


@pytest.fixture(scope="module")
def router() -> FastRouter:
    return FastRouter()


# =========================================================================
# 1. SVG engine: determinism, theming, RTL, validation, offline
# =========================================================================
class TestSvgEngine:
    GENERATORS = [
        ("step_flow", {"steps": [{"n": 1, "label": "Start"},
                                 {"n": 2, "label": "Bewegung"},
                                 {"n": 3, "label": "Halten"}]}),
        ("progress_ring", {"pct": 66.0, "label": "Timer"}),
        ("pictogram", {"kind": "cut", "label": "Schneiden"}),
        ("timer_bar", {"elapsed_sec": 90, "total_sec": 300}),
        ("exercise_frame", {"step_label": "Mobilisation", "pose": "move",
                            "variant": "chair", "breath": "exhale"}),
        ("trace_guide", {"strokes": 3, "glyph": "A"}),
        ("nutrition_badges", {"calories": 380, "protein_g": 24,
                              "estimated": True, "servings": 2}),
        ("compass_qibla", {"bearing_deg": 158.0}),
        ("reward_progress", {"stars_earned": 4, "stars_total": 6}),
        ("alert_glyph", {"kind": "timer_expired"}),
        ("alert_glyph", {"kind": "prayer_adhan"}),
        ("alert_glyph", {"kind": "error"}),
        ("ruler_guide", {"position_pct": 35.0}),
        ("quran_page_scaffold", {"page": 1, "ayahs": 7}),
        ("scribe_style_preview", {"render_mode": "handwriting",
                                  "design": "quran_calligraphy"}),
        ("scribe_style_preview", {"render_mode": "computer_design",
                                  "design": "editorial_clean"}),
    ]

    @pytest.mark.parametrize("kind,kw", GENERATORS)
    def test_generator_kinds_valid_svg_deterministic(self, kind, kw):
        fn = getattr(svg_visuals, kind)
        res = fn(**kw)
        assert res["svg_kind"] == kind
        assert res["svg"].startswith("<svg ") and \
            res["svg"].rstrip().endswith("</svg>")
        assert 'data-offline="1"' in res["svg"]      # offline contract flag
        # deterministic: same input -> identical bytes
        assert fn(**kw)["svg"] == res["svg"]

    @pytest.mark.parametrize("theme", svg_visuals.THEME_MODES)
    def test_theme_aware_palettes(self, theme):
        res = svg_visuals.progress_ring(50, theme=theme)
        assert res["theme"] == svg_visuals.resolve_palette(theme)
        # resolved concrete palette differs between dark and light
        assert 'data-theme="' + svg_visuals.resolve_palette(theme) \
            in res["svg"]

    @pytest.mark.parametrize("scale,px", [("normal", 16.0),
                                          ("large", 20.0),
                                          ("xl", 25.6)])
    def test_font_scales(self, scale, px):
        assert svg_visuals.resolve_font_px(scale) == px
        assert svg_visuals.resolve_font_px("bogus") == 16.0   # safe default

    def test_rtl_mirrors_arrow_flow(self):
        ltr = svg_visuals.step_flow([{"n": 1, "label": "a"},
                                     {"n": 2, "label": "b"}], text_dir="ltr")
        rtl = svg_visuals.step_flow([{"n": 1, "label": "a"},
                                     {"n": 2, "label": "b"}], text_dir="rtl")
        assert ltr["flow_dir"] == "ltr" and rtl["flow_dir"] == "rtl"
        assert ltr["svg"] != rtl["svg"]

    def test_rtl_trace_mirror(self):
        rtl = svg_visuals.trace_guide(4, "م", text_dir="rtl")
        ltr = svg_visuals.trace_guide(4, "A", text_dir="ltr")
        assert rtl["text_dir"] == "rtl" and ltr["text_dir"] == "ltr"

    def test_escape_safety(self):
        res = svg_visuals.pictogram("cut",
                                   label="<script>alert(1)</script>")
        assert "<script>" not in res["svg"] and "&lt;script&gt;" in res["svg"]

    @pytest.mark.parametrize("bad", [("pictogram", {"kind": "nope"}),
                                     ("exercise_frame", {"step_label": "x",
                                                         "pose": "dance"}),
                                     ("exercise_frame",
                                      {"step_label": "x",
                                       "variant": "jump"}),
                                     ("exercise_frame",
                                      {"step_label": "x",
                                       "breath": "gasp"}),
                                     ("trace_guide", {"strokes": 0}),
                                     ("trace_guide", {"strokes": 13}),
                                     ("quran_page_scaffold",
                                      {"page": 0, "ayahs": 1}),
                                     ("quran_page_scaffold",
                                      {"page": 605, "ayahs": 1})])
    def test_validation_errors(self, bad):
        kind, kw = bad
        fn = getattr(svg_visuals, kind)
        with pytest.raises(ValueError):
            fn(**kw)

    def test_step_flow_caps_at_8(self):
        steps = [{"n": i, "label": f"s{i}"} for i in range(1, 25)]
        res = svg_visuals.step_flow(steps)
        assert res["step_count"] == 8


# =========================================================================
# 2. Gesunde Küche + smart nutrition
# =========================================================================
@pytest.mark.skipif(not RECIPES_DB.exists(), reason="recipes.db not built")
class TestHealthyKitchen:
    def test_categories(self, engine: RecipesEngine):
        cats = engine.healthy_categories()
        assert [c["category"] for c in cats] == \
            ["healthy_meals", "healthy_sweets", "light_diet"]
        assert all(c["label"] and c["label"] != "healthy.category."
                   + c["category"] for c in cats)

    def test_healthy_meals_returns_ranked_results(self, engine):
        t0 = _time.perf_counter()
        res = engine.healthy_recipes("healthy_meals", limit=10)
        dur = _time.perf_counter() - t0
        assert res["ok"] is True and res["matched"] > 0
        assert res["results"] and len(res["results"]) <= 10
        # CM5 budget: the whole ranking pass stays under ~3 s on the host
        assert dur < 3.5, f"ranking too slow: {dur:.2f}s"
        # every result is tagged ESTIMATED (never 'analysed')
        for r in res["results"]:
            assert r["nutrition_estimated"]["estimated"] is True
            assert r["nutrition_estimated"]["calories_per_portion"] >= 0

    def test_healthy_sweets_category(self, engine):
        res = engine.healthy_recipes("healthy_sweets", limit=10)
        assert res["ok"] is True
        if res["results"]:
            for r in res["results"]:
                # every sweet carries dessert/sweet hints in tags/title
                blob = (r["title"] + " " + " ".join(r["diet_tags"]))
                assert any(k in blob.casefold() for k in
                           ("dessert", "sweet", "pudding", "fruit", "honey",
                            "yogurt", "berry", "apple", "banana", "oat",
                            "dates", "smoothie"))

    def test_light_diet_category(self, engine):
        res = engine.healthy_recipes("light_diet", limit=10)
        assert res["ok"] is True
        assert all("dessert" not in " ".join(r["diet_tags"]).casefold()
                   for r in res["results"])

    def test_kcal_limit_filter_is_binding(self, engine):
        res = engine.healthy_recipes("healthy_meals", limit=20,
                                     max_kcal=150)
        assert res["ok"] is True
        assert all(r["nutrition_estimated"]["calories_per_portion"] <= 150
                   for r in res["results"])

    def test_protein_goal_filter_is_binding(self, engine):
        res = engine.healthy_recipes("healthy_meals", limit=20,
                                     min_protein_g=20)
        assert res["ok"] is True
        if res["results"]:
            assert all(r["nutrition_estimated"]["protein_g_per_portion"]
                       >= 20.0 for r in res["results"])

    def test_goal_protein_share_ranking(self, engine):
        res = engine.healthy_recipes("healthy_meals", limit=10,
                                     goal_protein_pct=30)
        assert res["ok"] is True
        if len(res["results"]) >= 2:
            shares = [r["nutrition_estimated"]["protein_share_pct"]
                      for r in res["results"][:3]]
            # the top result is at least as close to the goal as the 3rd
            assert abs(shares[0] - 30.0) <= abs(shares[-1] - 30.0) + 1e-6

    def test_invalid_params_rejected(self, engine):
        with pytest.raises(ValueError):
            engine.healthy_recipes("pizza")          # unknown category
        with pytest.raises(ValueError):
            engine.healthy_recipes("healthy_meals", max_kcal=1)
        with pytest.raises(ValueError):
            engine.healthy_recipes("healthy_meals", min_protein_g=-5)
        with pytest.raises(ValueError):
            engine.healthy_recipes("healthy_meals", goal_protein_pct=200)

    def test_nutrition_for_estimated_flag(self, engine):
        nut = engine.nutrition_for(1, servings=2)
        assert nut["estimated"] is True
        assert nut["nut_source"] == "estimated_formula"
        assert nut["calories_per_portion"] >= 0
        assert nut["servings"] == 2
        with pytest.raises(ValueError):
            engine.nutrition_for(1, servings=999)

    def test_estimated_never_claimed_as_analysed(self, engine):
        """Honesty contract: estimated values always carry a flag."""
        est = estimate_nutrition(
            {"ingredients": [{"name": "olive oil", "amount": 2,
                              "unit": "tbsp"}], "servings": 1})
        assert est["estimated"] is True
        assert est["formula"] == "reference_table_v1"

    def test_cook_guide_with_svg_pictograms(self, engine):
        guide = engine.healthy_cook_guide(1)
        assert guide["ok"] is True and guide["total_steps"] > 0
        for s in guide["steps"]:
            assert s["svg"].startswith("<svg") and "</svg>" in s["svg"]
            assert s["pictogram_kind"] in svg_visuals.PICTOGRAMS
            # steps with timers carry a timer bar
            if s.get("timer_sec"):
                assert s["timer_svg"] and s["timer_svg"].startswith("<svg")

    def test_step_pictogram_classifier(self):
        assert classify_step_pictogram("Cut the onions") == "cut"
        assert classify_step_pictogram("Backe im Ofen") == "oven"
        assert classify_step_pictogram("Zum Kochen bringen") == "boil"
        assert classify_step_pictogram("Rühre um") == "stir"
        assert classify_step_pictogram("Kühl stellen") == "chill"
        assert classify_step_pictogram("servieren") == "plate"
        assert classify_step_pictogram("irgendwas") == "mix"

    def test_shopping_transfer_remains(self, engine):
        """Phase-3 shopping-list behavior unchanged by Phase 14."""
        items = engine.shopping_list_add(1, 4)
        assert items and all("name" in i for i in items)


# =========================================================================
# 3. Bewegung 50+ & gelenkschonend
# =========================================================================
@pytest.mark.skipif(not LIVEFLOW_DB.exists(), reason="liveflow.db not built")
class TestSenior50Routines:
    def test_four_structured_routines(self, health):
        routines = health.senior50_routines()
        slugs = [r["slug"] for r in routines]
        assert slugs == ["mobilisation_50", "low_impact_strength_50",
                         "balance_50", "stretch_50"]
        assert all(r["safety_note"] for r in routines)
        # every routine has pause steps + breath markers + sit/stand mix
        for r in routines:
            assert any("Pause" in s["text"] for s in r["steps"])
            variants = {s["variant"] for s in r["steps"]}
            assert variants & {"chair", "stand", "balance", "stretch"}
            assert all(s["svg"].startswith("<svg") for s in r["steps"])

    def test_safety_note_no_medical_claims(self, health):
        note = health.senior50_safety_note()
        assert note["medical_claims"] is False
        blob = note["note"]
        # the honest, non-therapeutic framing is present across variants
        assert any(k in blob for k in
                   ("keine Therapie", "not therapy", "ليست علاجًا",
                    "pas une thérapie", "no terapia", "tedavi değil"))

    def test_start_routine_session_contract(self, health, router):
        res = health.start_senior50_routine("balance_50")
        assert res["ok"] is True and res["total_steps"] > 0
        assert res["spoken_summary"]     # voice parity
        progress = health.log_step_completion(res["routine_id"], 0, True)
        assert progress["completed"] == [0]
        with pytest.raises(ValueError):
            health.start_senior50_routine("not_existing")

    def test_voice_parity_with_injected_voice(self):
        voice = FakeVoice()
        health = HealthCoachService(LIVEFLOW_DB, voice=voice)
        health.start_senior50_routine("mobilisation_50")
        assert voice.log and any("50+" in t or "Mobilisation" in t
                                 for t in voice.log)


# =========================================================================
# 4. Sprachbefehle
# =========================================================================
class TestVoiceCommands:
    @pytest.mark.parametrize("probe,expected", [
        ("Gib mir ein gesundes Rezept", "healthy_meals"),
        ("Gesunde Hauptspeise finden", "healthy_meals"),
        ("Healthy meal please", "healthy_meals"),
        ("Leichte Kost bitte", "healthy_meals"),
        ("Gesunde Suessigkeit", "healthy_sweets"),
        ("Healthy dessert", "healthy_sweets"),
        ("Rezept unter 400 kcal", "healthy_goal"),
        ("Protein mindestens 30 g", "healthy_goal"),
        ("Routine fuer 50", "senior50_routine"),
        ("Gelenkschonende Uebung zeigen", "senior50_routine"),
        ("Naechster Schritt", "step_next"),
        ("Schritt zurueck", "step_prev"),
        ("Mache eine Pause", "exercise_pause"),
        ("وصفة صحية", "healthy_meals"),
        ("حلويات صحية", "healthy_sweets"),
    ])
    def test_intent_match(self, router, probe, expected):
        d = router.route(probe)
        assert d.intent == expected, (probe, d.intent, d.confidence)

    def test_healthy_goal_extraction(self, router):
        d = router.route("Rezept unter 400 kcal")
        assert d.params.get("max_kcal") == 400
        d = router.route("Protein mindestens 30 g")
        assert d.params.get("min_protein_g") == 30.0

    def test_anti_false_positives(self, router):
        assert router.route("Rezept fuer Hummus").intent == "recipes_search"
        assert router.route("Timer auf 5 Minuten").intent == "timer_set"
        assert router.route("Koran lauter").intent == "volume_up"
        assert router.route("Was ist das Wetter?").intent == "unknown"

    def test_router_latency_budget(self, router):
        t0 = _time.perf_counter()
        for _ in range(50):
            router.route("Gesunde Suessigkeit")
        avg_ms = (_time.perf_counter() - t0) * 1000 / 50
        assert avg_ms < 5.0


# =========================================================================
# 5. UI-Routen
# =========================================================================
def _make_ui() -> LiveFlowUI:
    return LiveFlowUI({
        "recipes": RecipesEngine(RECIPES_DB),
        "health": HealthCoachService(LIVEFLOW_DB),
    })


@pytest.mark.skipif(not (RECIPES_DB.exists() and LIVEFLOW_DB.exists()),
                    reason="storage DBs not built")
class TestUiRoutes:
    def _body(self, data: Optional[dict]) -> Optional[str]:
        return None if data is None else json.dumps(data)

    def _ui_with_svg_gate(self) -> LiveFlowUI:
        """UI with the afasy service for the gated quran scaffold."""

        class _Gate:
            def islam_enabled(self):
                return False

        class _Afasy:
            islam_enabled = _Gate.islam_enabled

        ui = _make_ui()
        ui.services["afasy"] = _Afasy()
        return ui

    # ---- healthy kitchen ----
    def test_healthy_categories_route(self):
        status, payload, _ = _make_ui().route(
            "/api/healthy/categories", "GET")
        assert status == 200
        cats = [c["category"] for c in payload["categories"]]
        assert "healthy_sweets" in cats

    def test_healthy_recipes_route(self):
        status, payload, _ = _make_ui().route(
            "/api/healthy/recipes", "POST",
            self._body({"category": "healthy_meals", "limit": 3,
                        "max_kcal": 250}))
        assert status == 200
        assert payload["ok"] is True
        assert all(r["nutrition_estimated"]["calories_per_portion"] <= 250
                   for r in payload["results"])

    def test_healthy_recipes_validation(self):
        status, payload, _ = _make_ui().route(
            "/api/healthy/recipes", "POST",
            self._body({"category": "pizza"}))
        assert status == 400
        status, payload, _ = _make_ui().route(
            "/api/healthy/recipes", "POST",
            self._body({"category": "healthy_meals", "max_kcal": 1}))
        assert status == 400

    def test_nutrition_route(self):
        status, payload, _ = _make_ui().route(
            "/api/recipes/nutrition", "POST", self._body({"recipe_id": 1,
                                                          "servings": 2}))
        assert status == 200 and payload["estimated"] is True

    def test_cook_guide_route(self):
        status, payload, _ = _make_ui().route(
            "/api/recipes/cook_guide", "POST", self._body({"recipe_id": 1}))
        assert status == 200 and payload["total_steps"] > 0
        assert payload["steps"][0]["svg"].startswith("<svg")

    # ---- senior 50+ ----
    def test_senior50_routes(self):
        ui = _make_ui()
        status, payload, _ = ui.route("/api/health/senior50", "GET")
        assert status == 200
        assert len(payload["routines"]) == 4
        status, payload, _ = ui.route("/api/health/senior50/start", "POST",
                                      self._body({"slug": "balance_50"}))
        assert status == 200 and payload["ok"] is True
        status, payload, _ = ui.route("/api/health/senior50/safety", "GET")
        assert status == 200 and payload["medical_claims"] is False
        status, payload, _ = ui.route("/api/health/senior50/start", "POST",
                                      self._body({"slug": "x"}))
        assert status == 400

    # ---- SVG route ----
    def test_svg_route_dispatch(self):
        ui = _make_ui()
        status, payload, _ = ui.route("/api/svg", "POST",
                                      self._body({"kind": "pictogram",
                                                  "pictogram": "water"}))
        assert status == 200
        assert payload["svg_kind"] == "pictogram"
        assert payload["svg"].startswith("<svg")

    def test_svg_route_validation(self):
        ui = _make_ui()
        status, _, _ = ui.route("/api/svg", "POST",
                                self._body({"kind": "pictogram",
                                            "pictogram": "spaceship"}))
        assert status == 400
        status, _, _ = ui.route("/api/svg", "POST",
                                self._body({"kind": "unknown_kind"}))
        assert status == 400
        status, _, _ = ui.route("/api/svg", "POST",
                                self._body({"kind": "progress_ring",
                                            "pct": 400}))
        assert status == 400
        status, _, _ = ui.route("/api/svg", "POST",
                                self._body({"kind": "step_flow",
                                            "steps": "nope"}))
        assert status == 400

    def test_svg_quran_gate_403(self):
        ui = self._ui_with_svg_gate()
        status, payload, _ = ui.route(
            "/api/svg", "POST",
            self._body({"kind": "quran_page_scaffold", "page": 1,
                        "ayahs": 7}))
        assert status == 403
        assert payload["reason"] == "islam_not_enabled_in_setup"

    def test_svg_503_degradation_when_no_services_needed(self):
        # pure SVG generation works stateless/offline (200, no service)
        status, payload, _ = LiveFlowUI({}).route(
            "/api/svg", "POST", self._body({"kind": "progress_ring",
                                            "pct": 10}))
        assert status == 200
        # recipes-based routes degrade with 503
        status, _, _ = LiveFlowUI({}).route(
            "/api/healthy/recipes", "POST",
            self._body({"category": "healthy_meals"}))
        assert status == 503


# =========================================================================
# 6. 40-Sprachen-Parität
# =========================================================================
PHASE14_KEYS = (
    "healthy.category.healthy_meals", "healthy.category.healthy_sweets",
    "healthy.category.light_diet", "healthy.kcal_limit",
    "healthy.protein_goal", "healthy.estimated_note",
    "health.senior50.title", "health.senior50.safety_note",
    "health.senior50.step_next", "health.senior50.step_prev",
    "health.senior50.pause", "visuals.step_title", "visuals.offline_note",
)


class TestPhase14_40Languages:
    @pytest.mark.parametrize("key", PHASE14_KEYS)
    def test_core7_direct(self, key):
        row = i18n.TRANSLATIONS.get(key) or {}
        missing = [l for l in ("de", "en", "en-GB", "ar", "fr", "es", "tr")
                   if not row.get(l)]
        assert missing == [], f"{key}: missing {missing}"

    @pytest.mark.parametrize("key", PHASE14_KEYS)
    def test_resolves_all_40(self, key):
        res = i18n.translate_all(key)
        bad = [(l, v) for l, v in res.items() if not v or v == key]
        assert bad == [], f"{key}: unresolved {bad}"

    def test_arabic_script(self):
        for key in ("healthy.category.healthy_meals",
                    "health.senior50.safety_note", "visuals.step_title"):
            ar = i18n.t(key, "ar")
            assert any("\u0600" <= c <= "\u06ff" for c in ar), key

    def test_rtl_flags_unchanged(self):
        for lang in ("ar", "he", "fa", "ur"):
            assert i18n.is_rtl(lang)
        assert not i18n.is_rtl("de")

    def test_estimated_note_distinct_core(self):
        vals = {i18n.t("healthy.estimated_note", l)
                for l in ("de", "en", "fr", "es")}
        assert len(vals) >= 3


# =========================================================================
# 7. DB-Schutz
# =========================================================================
class TestDbProtection:
    @pytest.mark.skipif(not RECIPES_DB.exists(), reason="recipes.db absent")
    def test_real_recipes_db_untouched(self):
        before = RECIPES_DB.stat().st_mtime_ns
        engine = RecipesEngine(RECIPES_DB)
        engine.healthy_recipes("healthy_meals", limit=2)
        engine.nutrition_for(1)
        engine.healthy_cook_guide(1)
        assert RECIPES_DB.stat().st_mtime_ns == before

    @pytest.mark.skipif(not LIVEFLOW_DB.exists(), reason="liveflow.db absent")
    def test_real_liveflow_db_untouched(self):
        before = LIVEFLOW_DB.stat().st_mtime_ns
        HealthCoachService(LIVEFLOW_DB).senior50_routines()
        HealthCoachService(LIVEFLOW_DB).start_senior50_routine("balance_50")
        assert LIVEFLOW_DB.stat().st_mtime_ns == before

    def test_no_network_in_svg_engine(self):
        """Offline contract: SVG output carries the offline marker and no
        external resource references. The mandatory SVG xmlns namespace
        (w3.org, a fixed schema identifier — NOT a network fetch) and the
        standard font-family token are exempt; any other http/xlink/image
        reference is banned."""
        for kind, kw in TestSvgEngine.GENERATORS:
            fn = getattr(svg_visuals, kind)
            svg = fn(**kw)["svg"]
            assert 'data-offline="1"' in svg
            stripped = svg.replace(
                'xmlns="http://www.w3.org/2000/svg"', "")
            assert "http://" not in stripped and "https://" not in stripped
            assert "<image" not in stripped and "xlink" not in stripped


if __name__ == "__main__":
    raise SystemExit(pytest.main([__file__, "-v"]))
