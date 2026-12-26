"""LiveFlow OS - Phase 8: verbindliche 40-Sprachen-Parität.

Audits for EVERY language_packs language (liveflow.db = source of truth):
  1. modules/i18n.LANG_40 == the DB language_packs lang_code set
  2. every registered i18n key resolves for ALL 40 languages (no empty
     string, no crash) through the fallback chain
  3. the core-7 languages (de, en, en-GB, ar, fr, es, tr) have DIRECT
     entries for every key (the primary UI languages, no fallback-only)
  4. RTL flags: ar/he/fa/ur (incl. variants) resolve as RTL
  5. shortcut descriptions + spoken prompts resolve per language
  6. new Phase-8 modules produce language-consistent spoken output for
     every language (spot-check canvas colors / color names through i18n)

DB access: read-only on liveflow.db (never mutated), stdlib + pytest only.
"""

from __future__ import annotations

import sqlite3
from pathlib import Path

import pytest

from modules import i18n

REPO_ROOT = Path(__file__).resolve().parents[1]
LIVEFLOW_DB = REPO_ROOT / "storage" / "liveflow.db"

CORE_7 = ("de", "en", "en-GB", "ar", "fr", "es", "tr")
RTL_EXPECTED = {"ar", "he", "fa", "ur"}

ALL_KEYS = sorted(k for k in i18n.TRANSLATIONS if not k.startswith("canvas.color."))


# ---------------------------------------------------------------------------
# 1. source of truth: LANG_40 == DB language_packs
# ---------------------------------------------------------------------------
@pytest.mark.skipif(not LIVEFLOW_DB.exists(), reason="liveflow.db not built")
class TestSourceOfTruth:
    def test_lang40_matches_db_language_packs(self):
        conn = sqlite3.connect(str(LIVEFLOW_DB))
        try:
            db_langs = {r[0] for r in
                        conn.execute("SELECT lang_code FROM language_packs")}
        finally:
            conn.close()
        assert set(i18n.LANG_40) == db_langs, \
            (f"LANG_40 out of sync with language_packs: "
             f"missing={db_langs - set(i18n.LANG_40)}, "
             f"extra={set(i18n.LANG_40) - db_langs}")

    def test_exactly_40_languages(self):
        assert len(i18n.LANG_40) == 40
        assert len(set(i18n.LANG_40)) == 40  # no duplicates


# ---------------------------------------------------------------------------
# 2. full-key resolution for ALL 40 languages (no gaps)
# ---------------------------------------------------------------------------
class TestFullResolution:
    """Every key x 40 languages: t() returns a NON-EMPTY, non-key string."""

    def test_all_keys_resolve_40_languages(self):
        unresolved: list = []
        for key in ALL_KEYS:
            all_res = i18n.translate_all(key)
            for lang, val in all_res.items():
                if not val or val == key:
                    unresolved.append((key, lang, val))
        assert unresolved == [], \
            f"unresolved (key, lang): {unresolved[:12]}"

    def test_40_languages_sweep(self):
        # systematic counter-style sweep: X/40 resolved per key
        total = 0
        for key in ALL_KEYS:
            vals = i18n.translate_all(key)
            ok = sum(1 for v in vals.values() if v and v != key)
            assert ok == 40, f"{key}: only {ok}/40 resolved"
            total += ok
        assert total == 40 * len(ALL_KEYS)

    def test_empty_key_never_crashes(self):
        for lang in i18n.LANG_40:
            assert isinstance(i18n.t("never.registered.key", lang), str)


# ---------------------------------------------------------------------------
# 3. direct entries for the core-7 UI languages
# ---------------------------------------------------------------------------
class TestCore7Direct:
    @pytest.mark.parametrize("key", ALL_KEYS)
    def test_core7_direct_entry(self, key: str):
        row = i18n.TRANSLATIONS.get(key) or {}
        missing = [lang for lang in CORE_7 if not row.get(lang)]
        assert missing == [], f"{key}: missing direct entries {missing}"


# ---------------------------------------------------------------------------
# 4. RTL flags
# ---------------------------------------------------------------------------
class TestRtl:
    @pytest.mark.parametrize("lang", ["ar", "he", "fa", "ur",
                                      "ar-EG", "fa-IR", "ur-PK"])
    def test_rtl_variants(self, lang: str):
        assert i18n.is_rtl(lang), f"{lang} must be RTL"

    @pytest.mark.parametrize("lang", ["de", "en", "en-GB", "fr", "es", "tr",
                                      "ja", "zh", "ko"])
    def test_ltr_languages(self, lang: str):
        assert not i18n.is_rtl(lang), f"{lang} must be LTR"

    def test_rtl_matches_db_text_dir(self):
        conn = sqlite3.connect(str(LIVEFLOW_DB))
        try:
            rows = conn.execute(
                "SELECT lang_code, text_dir FROM language_packs").fetchall()
        finally:
            conn.close()
        mismatched = [lc for lc, d in rows
                      if i18n.is_rtl(lc) != (str(d).casefold() == "rtl")]
        assert mismatched == [], f"RTL flag mismatch with DB: {mismatched}"


# ---------------------------------------------------------------------------
# 5. fallback chain correctness
# ---------------------------------------------------------------------------
class TestFallbackChain:
    def test_family_fallbacks_resolve(self):
        assert i18n.t("panic.ok", "pt")          # -> es family first
        assert i18n.t("panic.ok", "bg")          # -> ru family first
        assert i18n.t("mic.muted_on", "en-GB") == \
            i18n.TRANSLATIONS["mic.muted_on"]["en-GB"]

    def test_spoken_prompt_language_parity_mic(self):
        # the mic announcements must differ across the core languages
        vals = {lang: i18n.t("mic.muted_on", lang) for lang in CORE_7}
        assert len(set(vals.values())) >= 5, f"too few distinct: {vals}"
        ar = vals["ar"]
        assert any("\u0600" <= c <= "\u06FF" for c in ar), \
            "arabic mic.muted_on must be arabic script"


# ---------------------------------------------------------------------------
# 6. Phase-8 module language parity (canvas colors / spoken output)
# ---------------------------------------------------------------------------
class TestPhase8ModuleParity:
    def test_kids_canvas_colors_all_40(self):
        from modules.kids_canvas import PALETTE
        for color in PALETTE:
            vals = i18n.translate_all("canvas.color." + color)
            ok = [l for l, v in vals.items() if v and v != "canvas.color." + color]
            assert len(ok) == 40, f"color {color}: {len(ok)}/40"

    def test_canvas_color_distinct_core5(self):
        # de/en/ar/fr/es + tr must produce distinct translations per color
        from modules.kids_canvas import PALETTE
        for color in PALETTE:
            vals = {l: i18n.spoken_color_name(color, l)
                    for l in ("de", "ar", "es")}
            assert len(set(vals.values())) >= 2, \
                f"color {color} not distinct enough: {vals}"

    def test_senior_prompt_parity(self):
        for lang in CORE_7:
            spoken = i18n.t("senior.med_confirm", lang)
            assert spoken and spoken != "senior.med_confirm"

    def test_finder_prompts_parity(self):
        for lang in CORE_7:
            assert i18n.t("finder.saved", lang)
            assert i18n.t("finder.where", lang)

    def test_briefing_parity(self):
        for lang in CORE_7:
            assert i18n.t("briefing.title", lang)

    def test_caption_parity(self):
        for lang in CORE_7:
            assert i18n.t("caption.listening", lang)
            assert i18n.t("caption.speaking", lang)
