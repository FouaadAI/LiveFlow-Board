"""LiveFlow OS - PC build pipeline for storage/recipes.db.

Multi-source recipe aggregation:
  1. TheMealDB (complete, cached tools/_raw/themealdb_details.json)
  2. Wikibooks Cookbook (MediaWiki wikitext cache tools/_raw/wikibooks_wikitext.json)
  3. dpapathanasiou/recipes (GitHub mirror of Epicurious-style recipes, filtered JSONL)
  4. Turkish recipe corpus (HF mmkocak/turkish-recipes-175K validation split)
  5. Kerala (India) curated JSON, Italian curated CSV
  6. Curated seed classics (arabic/levantine/gulf/maghrebian/international) with dialect aliases

Normalization: ingredients -> [{"name","amount","unit","optional"}],
steps -> [{"step","text","timer_sec"}] with automatic timer detection,
titles/cuisine/country -> BCP-47 + text_dir metadata.

Deduplication runs AFTER the full download: fuzzy normalized-name matching,
ingredient token Jaccard overlap, description similarity; duplicates are merged
(aliases, sources and countries unioned) and true duplicates removed.

Result: storage/recipes.db with recipes, recipe_aliases, recipes_fts (FTS5).
"""

from __future__ import annotations

import csv
import json
import re
import sqlite3
import sys
import unicodedata
from collections import Counter
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Dict, Iterable, List, Optional, Tuple

REPO_ROOT = Path(__file__).resolve().parents[1]
RAW_DIR = REPO_ROOT / "tools" / "_raw"
OUT_DB = REPO_ROOT / "storage" / "recipes.db"
SEED_FILE = REPO_ROOT / "tools" / "_curated_seed.json"

# ---------------------------------------------------------------------------
# unit + quantity parsing
# ---------------------------------------------------------------------------

UNIT_ALIASES: Dict[str, str] = {
    # metric
    "g": "g", "gram": "g", "grams": "g", "gramm": "g", "g's": "g",
    "kg": "kg", "kilo": "kg", "kilogram": "kg", "kilogramm": "kg",
    "ml": "ml", "milliliter": "ml", "cc": "ml",
    "l": "l", "liter": "l", "litre": "l", "litri": "l",
    # imperial / kitchen
    "tbsp": "tbsp", "tablespoon": "tbsp", "tablespoons": "tbsp", "el": "tbsp",
    "tsp": "tsp", "teaspoon": "tsp", "teaspoons": "tsp", "tl": "tsp",
    "cup": "cup", "cups": "cup", "tasse": "cup", "tassen": "cup",
    "oz": "oz", "ounce": "oz", "ounces": "oz",
    "lb": "lb", "lbs": "lb", "pound": "lb", "pounds": "lb", "pound": "lb",
    "pinch": "pinch", "prize": "pinch", "pinchee": "pinch", "pizzico": "pinch",
    "clove": "clove", "cloves": "clove", "clove's": "clove", "zehen": "clove",
    "stick": "stick", "sticks": "stick", "stange": "stick",
    "can": "can", "cans": "can", "dose": "can", "dosen": "can",
    "piece": "piece", "pieces": "piece", "pc": "piece", "pcs": "piece",
    "stuck": "piece", "stück": "piece", "pezzi": "piece", "adet": "piece",
    "slice": "slice", "slices": "slice", "scheibe": "slice",
    "sheet": "sheet", "sheets": "sheet", "sprig": "sprig", "sprigs": "sprig",
    "handful": "handful", "handfull": "handful", "handvoll": "handful",
    "dash": "dash", "splash": "splash", "spritzer": "splash",
    "qt": "qt", "quart": "qt", "quarts": "qt", "gal": "gal", "gallon": "gal",
    "fl oz": "fl oz", "fluid ounce": "fl oz",
    "pack": "pack", "package": "pack", "packet": "pack", "packung": "pack",
    "bunch": "bunch", "bunches": "bunch", "bund": "bunch",
    "head": "head", "heads": "head", "kopf": "head", "stem": "stem", "stalk": "stalk",
    "su bardagi": "cup", "su bardağı": "cup", "bardak": "cup",
    "tatlı kaşığı": "tsp", "çay kaşığı": "tsp", "yemek kaşığı": "tbsp",
}

FRACTIONS: Dict[str, float] = {
    "¼": 0.25, "½": 0.5, "¾": 0.75, "⅓": 1 / 3, "⅔": 2 / 3,
    "⅛": 0.125, "⅜": 0.375, "⅝": 0.625, "⅞": 0.875, "⅕": 0.2, "⅖": 0.4,
}
MIXED_FRACTIONS: Dict[str, str] = {"½": "1/2", "¼": "1/4", "¾": "3/4",
                                   "⅓": "1/3", "⅔": "2/3", "⅛": "1/8",
                                   "⅜": "3/8", "⅝": "5/8", "⅞": "7/8"}
WORD_NUMBERS: Dict[str, float] = {
    "a": 1, "an": 1, "one": 1, "ein": 1, "eine": 1, "einer": 1, "uno": 1, "una": 1,
    "two": 2, "zwei": 2, "due": 2, "dos": 2, "three": 3, "drei": 3, "tre": 3,
    "four": 4, "vier": 4, "quattro": 4, "five": 5, "fünf": 5, "six": 6,
    "seven": 7, "eight": 8, "neuf": 9, "nine": 9, "ten": 10, "half": 0.5,
    "half-a": 0.5, "quarter": 0.25, "third": 1 / 3, "double": 2, "couple": 2,
    "few": 3, "handful": 1,
}

TIMER_PATTERNS = [
    (re.compile(r"\b(\d+(?:\.\d+)?)\s*(?:-|to|bis)\s*(\d+(?:\.\d+)?)\s*"
                r"(seconds?|secs?|minutes?|mins?|minuten|hours?|hrs?|stunden|minut|dakika|saat)\b", re.I),
     "range"),
    (re.compile(r"\b(\d+(?:\.\d+)?)\s*(seconds?|secs?|minutes?|mins?|minuten|hours?|hrs?|stunden|minut|dakika|saat)\b", re.I),
     "single"),
    (re.compile(r"\b(\d+(?:\.\d+)?)\s*(secondi|minuti|ore)\b", re.I), "single"),
    (re.compile(r"\b(moins\s+de\s+|environ\s+)?(\d+(?:\.\d+)?)\s*(secondes?|minutes?|heures?)\b", re.I), "single"),
    (re.compile(r"\b(\d+(?:\.\d+)?)\s*(saniye|dakika|saat)\b", re.I), "single"),
]

UNIT_SECONDS = {
    "second": 1, "seconds": 1, "sec": 1, "secs": 1, "secondi": 1, "secondes": 1, "saniye": 1,
    "minute": 60, "minutes": 60, "min": 60, "mins": 60, "minuten": 60, "minut": 60,
    "minuti": 60, "minutes": 60, "dakika": 60,
    "hour": 3600, "hours": 3600, "hr": 3600, "hrs": 3600, "stunden": 3600, "ore": 3600,
    "heures": 3600, "saat": 3600,
}
# normalize to singular key lookups
_UNIT_SECONDS = dict(UNIT_SECONDS)
for _k, _v in list(UNIT_SECONDS.items()):
    _UNIT_SECONDS[_k.lower()] = _v

TIME_IN_WORDS = [
    (re.compile(r"(\d+)\s*hour[s]?\s*(\d+)\s*min", re.I), lambda m: int(m.group(1)) * 3600 + int(m.group(2)) * 60),
]

def parse_timer(text: str) -> Optional[int]:
    """Find first explicit cooking time in a step text; return seconds or None."""
    if not text:
        return None
    low = text.lower()
    # "1 hour 30 minutes" combined form first
    for pat, fn in TIME_IN_WORDS:
        m = pat.search(low)
        if m:
            return int(fn(m))
    for pat, kind in TIMER_PATTERNS[:2] + TIMER_PATTERNS[2:]:
        m = pat.search(low)
        if not m:
            continue
        if kind == "range":
            n1, n2, unit = float(m.group(1)), float(m.group(2)), m.group(3)
            avg = (n1 + n2) / 2
        else:
            try:
                avg = float(m.group(1))
                unit = m.group(2)
            except (IndexError, ValueError):
                continue
        unit_l = unit.lower().rstrip("s")
        key = unit if unit.lower() in _UNIT_SECONDS else unit_l
        if key in _UNIT_SECONDS or unit_l in _UNIT_SECONDS:
            sec_per = _UNIT_SECONDS.get(key, _UNIT_SECONDS.get(unit_l))
            if sec_per:
                return int(avg * sec_per)
    return None


def _norm_space(s: str) -> str:
    return re.sub(r"\s+", " ", s or "").strip()


def _norm_text_for_match(s: str) -> str:
    s = unicodedata.normalize("NFKD", s or "").casefold()
    s = "".join(c for c in s if not unicodedata.combining(c))
    s = re.sub(r"[^a-z0-9\s\u0600-\u06ff\u0400-\u04ff\u00c0-\u024f]", " ", s)
    return _norm_space(s)


def _token_set(s: str) -> frozenset:
    return frozenset(w for w in _norm_text_for_match(s).split() if len(w) > 1)


# ---------------------------------------------------------------------------
# ingredient parsing
# ---------------------------------------------------------------------------

ING_NUM_RE = re.compile(
    r"^\s*((\d+\s+\d+/\d+)|(\d+/\d+)|(\d+[.,]\d+)|(\d+)|([¼½¾⅓⅔⅛⅜⅝⅞]))\s*([a-zA-Z\u00c0-\u024f][a-zA-Z\u00c0-\u024f .]{0,15})?"
    r"\s+(.*)$"
)

def parse_quantity(raw: str) -> Tuple[Optional[float], str]:
    """Parse '1 1/2 cups x' / '½ l x' / '2 x' / 'x'. Returns (amount, unit)."""
    s = _norm_space(raw)
    # mixed units like "fl oz"
    s = s.replace("fl oz", "fl_oz")
    m = ING_NUM_RE.match(s)
    if not m:
        return None, s.replace("fl_oz", "fl oz")
    qty_token = m.group(1).strip()
    unit_token = (m.group(7) or "").strip()
    rest = (m.group(8) or "").strip()
    # convert fractions in token
    def frac_to_float(tok: str) -> Optional[float]:
        # mixed "1 1/2"
        mm = re.match(r"^(\d+)\s+(\d+)/(\d+)$", tok)
        if mm:
            return (float(mm.group(1)) * float(mm.group(3)) + float(mm.group(2))) / float(mm.group(3))
        mm = re.match(r"^(\d+)/(\d+)$", tok)
        if mm:
            return float(mm.group(1)) / float(mm.group(2))
        if tok in MIXED_FRACTIONS:
            tok = MIXED_FRACTIONS[tok]
            return frac_to_float(tok)
        if tok in FRACTIONS:
            return FRACTIONS[tok]
        tok = tok.replace(",", ".")
        try:
            return float(tok)
        except ValueError:
            return None
    amount = frac_to_float(qty_token)
    # leftover quantity words sometimes captured in unit or rest
    if amount is None:
        first = rest.split(" ", 1)
        if first and first[0].casefold() in WORD_NUMBERS:
            amount = WORD_NUMBERS[first[0].casefold()]
            rest = first[1] if len(first) > 1 else ""
    # if unit is actually a number word, pull it
    if unit_token and unit_token.casefold() in WORD_NUMBERS and amount is None:
        amount = WORD_NUMBERS[unit_token.casefold()]
        unit_token = ""
    unit_clean = unit_token.replace("fl_oz", "fl oz").casefold().strip()
    unit_norm = UNIT_ALIASES.get(unit_clean, unit_clean if unit_clean else "")
    return amount, unit_norm


def parse_ingredient(raw: str, lang: str = "en") -> Dict[str, Any]:
    """Parse an ingredient line into structured dict."""
    raw = _norm_space(str(raw))
    if not raw:
        return {"name": "", "amount": None, "unit": "", "optional": False}
    # 'q.b.' / 'quanto basta' / 'nach Geschmack' -> optional to-taste
    optional = bool(re.search(r"\b(q\.b\.|quanto basta|to taste|nach geschmack|optional|isteğe bağlı|as needed)\b", raw, re.I))
    raw = re.sub(r",?\s*(q\.b\.|quanto basta|to taste|nach geschmack|or to taste|optional|isteğe bağlı|as needed)[.,]?\s*$", "", raw, flags=re.I)
    amount, rest = parse_quantity(raw)
    name = rest if amount is not None else raw
    # strip leading 'of'
    name = re.sub(r"^of\s+", "", name, flags=re.I)
    name = _norm_space(name)
    if not name:
        return {"name": raw, "amount": None, "unit": "", "optional": False}
    return {"name": name, "amount": amount, "unit": unit_norm if (unit_norm := parse_quantity(raw)[1]) else "",
            "optional": optional}


# ---------------------------------------------------------------------------
# data model
# ---------------------------------------------------------------------------

@dataclass
class RawRecipe:
    source: str
    title: str
    cuisine: str
    country_code: Optional[str]
    category: Optional[str]
    lang_code: str
    text_dir: str
    ingredients_raw: List[str] = field(default_factory=list)
    steps_raw: List[str] = field(default_factory=list)
    aliases: List[Tuple[str, str]] = field(default_factory=list)  # (lang, alias)
    servings: Optional[int] = None
    prep_minutes: Optional[int] = None
    cook_minutes: Optional[int] = None
    difficulty: str = "medium"
    summary: Optional[str] = None
    diet_tags: List[str] = field(default_factory=list)
    notes: str = ""
    ingredients: List[Dict[str, Any]] = field(default_factory=list)
    steps: List[Dict[str, Any]] = field(default_factory=list)

    def normalize(self) -> None:
        self.title = _norm_space(self.title)
        if self.ingredients_raw:
            self.ingredients = [parse_ingredient(x, self.lang_code) for x in self.ingredients_raw if _norm_space(str(x))]
        if self.steps_raw:
            self.steps = []
            step_no = 1
            for raw in self.steps_raw:
                txt = _norm_space(str(raw))
                if not txt:
                    continue
                # split on sentence boundaries for very long instruction blocks
                substeps = re.split(r"(?<=[.!?])\s+(?=[A-ZÀ-ÿ\u0600-\u06ff])", txt)
                for sub in substeps:
                    sub = _norm_space(sub)
                    if not sub:
                        continue
                    self.steps.append({"step": step_no, "text": sub, "timer_sec": parse_timer(sub)})
                    step_no += 1

    @property
    def norm_title_key(self) -> str:
        return _norm_text_for_match(self.title)

    @property
    def ingredient_tokens(self) -> frozenset:
        toks: set = set()
        for ing in self.ingredients:
            toks |= _token_set(re.sub(r"\b(g|ml|tbsp|tsp|cup|clove|piece|oz)\b", " ", ing["name"]))
        return frozenset(toks)


# ---------------------------------------------------------------------------
# source extractors
# ---------------------------------------------------------------------------

def extract_themealdb(path: Path) -> List[RawRecipe]:
    if not path.exists():
        return []
    details = json.loads(path.read_text(encoding="utf-8"))
    out: List[RawRecipe] = []
    COUNTRY = {
        "Indian": "IN", "Italian": "IT", "French": "FR", "Mexican": "MX", "Chinese": "CN",
        "Japanese": "JP", "Thai": "TH", "Vietnamese": "VN", "Spanish": "ES", "Turkish": "TR",
        "Moroccan": "MA", "Egyptian": "EG", "Syrian": "SY", "Lebanese": "LB", "Palestinian": "PS",
        "Algerian": "DZ", "Tunisian": "TN", "Saudi": "SA", "Yemenite": "YE", "Iraqi": "IQ",
        "German": "DE", "British": "GB", "American": "US", "Canadian": "CA", "Greek": "GR",
        "Croatian": "HR", "Portuguese": "PT", "Malaysian": "MY", "Polish": "PL", "Dutch": "NL",
        "Filipino": "PH", "Kenyan": "KE", "Ghanaian": "GH", "Nigerian": "NG", "Jamaican": "JM",
        "Russian": "RU", "Ukrainian": "UA", "Uruguayan": "UY", "Irish": "IE", "Austrian": "AT",
        "Hungarian": "HU", "Danish": "DK", "Swedish": "SE", "Norwegian": "NO", "Finnish": "FI",
        "Czech": "CZ", "Slovak": "SK", "Slovenian": "SI", "Romanian": "RO", "Bulgarian": "BG",
        "Serbian": "RS", "Bosnian": "BA", "Moldovan": "MD", "Georgian": "GE", "Armenian": "AM",
        "Azerbaijani": "AZ", "Kazakh": "KZ", "Uzbek": "UZ", "Mongolian": "MN", "Belarusian": "BY",
        "Lithuanian": "LT", "Latvian": "LV", "Estonian": "EE", "Icelandic": "IS", "Maltese": "MT",
        "Cypriot": "CY", "Pakistani": "PK", "Bangladeshi": "BD", "Nepalese": "NP", "Sri Lankan": "LK",
        "Indonesian": "ID", "Burmese": "MM", "Cambodian": "KH", "Singapore": "SG", "Koreas": "KR",
        "South Korean": "KR", "Chinese/": "CN", "Argentinian": "AR", "Brazilian": "BR",
        "Chilean": "CL", "Peruvian": "PE", "Colombian": "CO", "Venezuelan": "VE", "Ecuadorian": "EC",
        "Bolivian": "BO", "Cuban": "CU", "Dominican": "DO", "Puerto Rican": "PR", " Haitian": "HT",
        "Ethiopian": "ET", "Sudanese": "SD", "Somali": "SO", "Tanzanian": "TZ", "Ugandan": "UG",
        "Zambian": "ZM", "Zimbabwean": "ZW", "South African": "ZA", "Botswanan": "BW",
        "Israeli": "IL", "Iranian": "IR", "Jordanian": "JO", "Kuwaiti": "KW", "Omani": "OM",
        "Qatari": "QA", "Emirati": "AE", "Bahraini": "BH", "Kurdish": "KU", "Catalan": "ES",
        "Basque": "ES", "Andorran": "AD", "Gibraltarian": "GI", "Malawian": "MW",
    }
    for mid, meal in details.items():
        title = (meal.get("strMeal") or "").strip()
        if not title:
            continue
        area = (meal.get("strArea") or "").strip()
        cat = (meal.get("strCategory") or "").strip() or None
        ings: List[str] = []
        for i in range(1, 21):
            n = (meal.get(f"strIngredient{i}") or "").strip()
            m = (meal.get(f"strMeasure{i}") or "").strip()
            if not n:
                continue
            combined = f"{m} {n}".strip() if m else n
            if combined.casefold() == "n/a" or n.casefold() == "n/a":
                continue
            ings.append(combined if m else f"1 {n}")
        steps: List[str] = []
        for i in range(1, 21):
            s = (meal.get(f"strInstructions") or "")
            break
        for chunk in re.split(r"\r?\n+", meal.get("strInstructions") or ""):
            chunk = chunk.strip()
            if chunk:
                steps.append(chunk)
        out.append(RawRecipe(
            source="TheMealDB", title=title, cuisine=area.casefold() or "international",
            country_code=COUNTRY.get(area, None), category=cat, lang_code="en", text_dir="ltr",
            ingredients_raw=ings, steps_raw=steps, servings=4,
            difficulty="medium",
            summary=None, notes=f"mealdb:{mid}",
            diet_tags=[cat.casefold()] if cat else [],
        ))
    return out


WIKI_RECIPE_RE = re.compile(r"^\{\{recipe.*$", re.I)
WIKI_ING_RE = re.compile(r"==?\s*Ingredients\s*==?", re.I)
WIKI_STEP_RE = re.compile(r"==?\s*(?:Procedure|Directions|Instructions?|Method|Preparation)\s*==?", re.I)


def extract_wikibooks(path: Path) -> List[RawRecipe]:
    if not path.exists():
        return []
    wt: Dict[str, str] = json.loads(path.read_text(encoding="utf-8"))
    redirects: Dict[str, str] = {}
    rd = RAW_DIR / "wikibooks_redirects.json"
    if rd.exists():
        redirects = json.loads(rd.read_text(encoding="utf-8"))
    out: List[RawRecipe] = []
    cuisine_page = re.compile(r"\n\{\{cuisine\|([^}|]+)", re.I)
    ing_items: List[str]
    for title, txt in wt.items():
        if title.casefold() in {redirects.get(k, "").casefold() for k in redirects}:
            pass
        norm = _norm_space(title.replace("Cookbook:", "").replace("Recipes:", ""))
        if not norm or norm.casefold().startswith(("cuisine", "cuisines")):
            continue
        if not WIKI_ING_RE.search(txt):
            continue
        # cuisine from template
        m = cuisine_page.search(txt)
        cuisine = m.group(1).strip().casefold() if m else "international"
        cuisine_map = {
            "india": "indian", "italy": "italian", "france": "french", "mexico": "mexican",
            "china": "chinese", "japan": "japanese", "thailand": "thai", "vietnam": "vietnamese",
            "spain": "spanish", "germany": "german", "turkey": "turkish", "morocco": "moroccan",
            "egypt": "egyptian", "lebanon": "lebanese", "syria": "syrian", "iraq": "iraqi",
            "iran": "iranian", "pakistan": "pakistani", "indonesia": "indonesian",
            "philippines": "filipino", "greece": "greek", "portugal": "portuguese",
            "lebanese cuisine": "lebanese",
        }
        cuisine = cuisine_map.get(cuisine, cuisine)
        # arabic/levantine/gulf/maghrebian cuisine tag
        if cuisine in {"arab", "middle eastern", "middle eastern cuisine", "levantine"}:
            cuisine = "levantine"
        # --- ingredients ---
        ing_items = []
        ing_m = WIKI_ING_RE.search(txt)
        step_m = WIKI_STEP_RE.search(txt)
        if ing_m:
            start = ing_m.end()
            end = step_m.start() if step_m and step_m.start() > start else len(txt)
            ing_block = txt[start:end]
            # bullet lists
            for line in ing_block.splitlines():
                line = line.strip()
                line = re.sub(r"^\*+", "", line).strip()
                if not line:
                    continue
                line = re.sub(r"\[\[([^|\]]*\|)?([^\]]+)\]\]", r"\2", line)  # wiki links
                line = re.sub(r"''+([^']+)?''+", r"\1" if r"\1" else "", line)
                line = re.sub(r"''+", "", line)
                line = re.sub(r"\{\{[^}]*\}\}", "", line)
                line = re.sub(r"<ref[^>]*/?>.*?</ref>", "", line, flags=re.I)
                line = re.sub(r"<ref[^>]*/>", "", line, flags=re.I)
                if line.startswith(("==", "{{", "{")):
                    continue
                line = _norm_space(line)
                if len(line) < 2:
                    continue
                ing_items.append(line)
        # --- steps ---
        steps: List[str] = []
        if step_m:
            start = step_m.end()
            next_sec = re.search(r"==?[^=]+==?", txt[start:])
            end = start + next_sec.start() if next_sec else len(txt)
            step_block = txt[start:end]
            for line in step_block.splitlines():
                line = _norm_space(line.strip())
                if not line:
                    continue
                line = re.sub(r"#", "", line).strip()
                if not line or line.startswith("=="):
                    continue
                line = re.sub(r"\[\[([^|\]]*\|)?([^\]]+)\]\]", r"\2", line)
                line = re.sub(r"''+", "", line)
                line = re.sub(r"\{\{[^}]*\}\}", "", line)
                line = re.sub(r"<ref[^>]*/?>.*?</ref>", "", line, flags=re.I)
                # bold recipe-name references
                steps.append(line)
        if not ing_items:
            continue
        out.append(RawRecipe(
            source="Wikibooks", title=norm, cuisine=cuisine if cuisine != "cuisines" else "international",
            country_code=None, category=None, lang_code="en", text_dir="ltr",
            ingredients_raw=ing_items, steps_raw=steps,
            servings=None, difficulty="medium",
        ))
    return out


def extract_dpap(path: Path) -> List[RawRecipe]:
    """GitHub dpapathanasiou/recipes: epicurious mirror, JSONL filtered."""
    if not path.exists():
        return []
    out: List[RawRecipe] = []
    CUISINE_TAGS = {
        "chinese": "chinese", "japanese": "japanese", "thai": "thai", "vietnamese": "vietnamese",
        "indian": "indian", "italian": "italian", "french": "french", "mexican": "mexican",
        "spanish": "spanish", "greek": "greek", "moroccan": "moroccan", "middle eastern": "levantine",
        "turkish": "turkish", "german": "german", "korean": "korean", "indonesian": "indonesian",
        "malaysian": "malaysian", "vietnamese ": "vietnamese",
    }
    with path.open(encoding="utf-8") as f:
        for line in f:
            try:
                d = json.loads(line)
            except json.JSONDecodeError:
                continue
            title = _norm_space(d.get("title") or "")
            if not title or len(d.get("ingredients") or []) < 3:
                continue
            tags = [t.casefold() for t in (d.get("tags") or [])]
            cuisine = "international"
            for t in tags:
                if t in CUISINE_TAGS:
                    cuisine = CUISINE_TAGS[t]
                    break
            out.append(RawRecipe(
                source="EpicuriousMirror", title=title, cuisine=cuisine, country_code=None,
                category=None, lang_code="en", text_dir="ltr",
                ingredients_raw=[str(x) for x in d["ingredients"]],
                steps_raw=[str(x) for x in d.get("directions") or []],
                servings=None, difficulty="medium", diet_tags=tags[:8],
            ))
    return out


def extract_turkish(path: Path) -> List[RawRecipe]:
    if not path.exists():
        return []
    out: List[RawRecipe] = []
    with path.open(encoding="utf-8") as f:
        for line in f:
            try:
                d = json.loads(line)
            except json.JSONDecodeError:
                continue
            title = _norm_space(d.get("title") or "")
            if not title or not d.get("ingredients"):
                continue
            ing = [str(x) for x in d["ingredients"]]
            steps = [str(x) for x in d.get("instructions") or []]
            cat = (d.get("category") or "").strip() or None
            out.append(RawRecipe(
                source="TurkishCorpus", title=title, cuisine="turkish",
                country_code="TR", category=cat, lang_code="tr", text_dir="ltr",
                ingredients_raw=ing, steps_raw=steps,
                servings=None, difficulty="medium",
                summary=_norm_space(d.get("description") or "")[:400] or None,
                diet_tags=[str(t) for t in d.get("tags") or []][:5],
            ))
    return out


def extract_kerala(path: Path) -> List[RawRecipe]:
    if not path.exists():
        return []
    d = json.loads(path.read_text(encoding="utf-8"))
    out: List[RawRecipe] = []
    for dish in d.get("dishes", {}).values() if isinstance(d.get("dishes"), dict) else d.get("dishes", []):
        name = _norm_space(dish.get("name") or "")
        if not name:
            continue
        ing = []
        for i in dish.get("ingredients", []):
            if isinstance(i, dict):
                ing.append(f"{i.get('qty','')} {i.get('unit','')} {i.get('name','')}".strip())
            else:
                ing.append(str(i))
        steps = [str(s) for s in dish.get("steps") or dish.get("instructions") or []]
        ml_name = dish.get("name_ml")
        aliases = [("ml", ml_name)] if ml_name else []
        out.append(RawRecipe(
            source="KeralaCurated", title=name, cuisine="kerala", country_code="IN",
            category=(dish.get("course") or None), lang_code="en", text_dir="ltr",
            ingredients_raw=ing, steps_raw=steps, aliases=aliases,
            servings=1, prep_minutes=dish.get("prep_time_min"),
            cook_minutes=dish.get("cook_time_min"), difficulty="medium",
            summary=_norm_space(dish.get("description") or "")[:400] or None,
            diet_tags=["vegetarian"] if (dish.get("diet") == "vegetarian") else [],
        ))
    return out


def extract_italian(path: Path) -> List[RawRecipe]:
    if not path.exists():
        return []
    out: List[RawRecipe] = []
    with path.open(encoding="utf-8", newline="") as f:
        reader = csv.DictReader(f)
        for row in reader:
            nome = _norm_space(row.get("Nome") or "")
            if not nome:
                continue
            try:
                ing = eval(row.get("Ingredienti") or "[]")
            except SyntaxError:
                ing = []
            ing_lines = []
            for i in ing:
                if isinstance(i, (list, tuple)) and len(i) == 2:
                    ing_lines.append(f"{i[1]} {i[0]}".strip())
                elif isinstance(i, str):
                    ing_lines.append(i)
            steps = [s.strip() for s in re.split(r"(?<=[.!?])\s+(?=[A-ZÀ-ÿ])", row.get("Steps") or "") if s.strip()]
            pers = row.get("Persone/Pezzi") or None
            try:
                serv = int(float(pers)) if pers else None
            except ValueError:
                serv = None
            cat_map = {"Primi": "main", "Secondi": "main", "Dolci": "dessert", "Antipasti": "appetizer",
                       "Pane e Brioches": "bread", "Salse e sughi": "sauce", "Contorni": "side",
                       "Bevande": "beverage", "Pizza": "pizza", "Piatti Unici": "main"}
            out.append(RawRecipe(
                source="ItalianCurated", title=nome, cuisine="italian", country_code="IT",
                category=cat_map.get(row.get("Categoria") or "", row.get("Categoria")),
                lang_code="it", text_dir="ltr",
                ingredients_raw=ing_lines, steps_raw=steps, servings=serv,
                difficulty="medium",
            ))
    return out


def extract_curated_seed(path: Path) -> List[RawRecipe]:
    if not path.exists():
        return []
    data = json.loads(path.read_text(encoding="utf-8"))
    out: List[RawRecipe] = []
    for r in data:
        steps = [{"step": s["step"], "text": _norm_space(s["text"]), "timer_sec": s.get("timer_sec")}
                 for s in r.get("steps", [])]
        rec = RawRecipe(
            source=r.get("source_name", "curated_seed"), title=_norm_space(r["title"]),
            cuisine=r["cuisine"], country_code=r.get("country_code"),
            category=r.get("category"), lang_code="en", text_dir="ltr",
            ingredients_raw=[], steps_raw=[],
            aliases=[(v["lang"], v["alias"]) for v in r.get("titles_variants", [])],
            servings=r.get("servings", 4), prep_minutes=r.get("prep_minutes"),
            cook_minutes=r.get("cook_minutes"), difficulty=r.get("difficulty", "medium"),
            summary=r.get("summary"), diet_tags=r.get("diet_tags", []),
        )
        rec.ingredients = [dict(x, optional=bool(x.get("optional", False))) for x in r.get("ingredients", [])]
        rec.steps = steps
        out.append(rec)
    return out


# ---------------------------------------------------------------------------
# deduplication (after full download)
# ---------------------------------------------------------------------------

def jaccard(a: frozenset, b: frozenset) -> float:
    if not a or not b:
        return 0.0
    inter = len(a & b)
    union = len(a | b)
    return inter / union if union else 0.0


class UnionFind:
    def __init__(self, n: int) -> None:
        self.parent = list(range(n))

    def find(self, x: int) -> int:
        while self.parent[x] != x:
            self.parent[x] = self.parent[self.parent[x]]
            x = self.parent[x]
        return x

    def union(self, a: int, b: int) -> None:
        ra, rb = self.find(a), self.find(b)
        if ra != rb:
            self.parent[rb] = ra


def dedupe(recipes: List[RawRecipe], name_sim_thr: float = 0.82,
           ing_jaccard_thr: float = 0.7, summary_sim_thr: float = 0.9) -> Tuple[List[RawRecipe], Dict[str, int]]:
    """Cluster duplicates; merge each cluster into one canonical RawRecipe."""
    n = len(recipes)
    uf = UnionFind(n)
    # bucket by first 4 chars of normalized title to limit comparisons
    buckets: Dict[str, List[int]] = {}
    for i, r in enumerate(recipes):
        key = r.norm_title_key[:4]
        buckets.setdefault(key, []).append(i)
    key_by_name: Dict[str, int] = {}
    for i, r in enumerate(recipes):
        key_by_name.setdefault(r.norm_title_key, i)
    comparisons = 0
    for bucket in buckets.values():
        for a_i in range(len(bucket)):
            for b_i in range(a_i + 1, len(bucket)):
                i, j = bucket[a_i], bucket[b_i]
                if uf.find(i) == uf.find(j):
                    continue
                ri, rj = recipes[i], recipes[j]
                comparisons += 1
                name_key_i, name_key_j = ri.norm_title_key, rj.norm_title_key
                if not name_key_i or not name_key_j:
                    continue
                name_sim = jaccard(_token_set(name_key_i), _token_set(name_key_j))
                # fast accept: exact normalized name match
                if name_key_i == name_key_j or name_sim >= 0.92:
                    uf.union(i, j)
                    continue
                if name_sim < name_sim_thr:
                    continue
                # near-name match -> require ingredient overlap too
                ing_sim = jaccard(ri.ingredient_tokens, rj.ingredient_tokens)
                if ing_sim >= ing_jaccard_thr:
                    uf.union(i, j)
                    continue
                # description-only merge (very high similarity)
                si = _norm_text_for_match(ri.summary or "")
                sj = _norm_text_for_match(rj.summary or "")
                if si and sj and jaccard(_token_set(si), _token_set(sj)) >= summary_sim_thr:
                    uf.union(i, j)
    clusters: Dict[int, List[int]] = {}
    for i in range(n):
        clusters.setdefault(uf.find(i), []).append(i)
    # source canonical rank
    SRC_RANK = {"curated_seed": 5, "KeralaCurated": 4, "ItalianCurated": 4, "TheMealDB": 3,
                "Wikibooks": 2, "EpicuriousMirror": 1, "TurkishCorpus": 2}
    merged: List[RawRecipe] = []
    for root, members in clusters.items():
        if len(members) == 1:
            merged.append(recipes[members[0]])
            continue
        # pick best by (source rank, ingredients count, steps count)
        best = max(members, key=lambda m: (SRC_RANK.get(recipes[m].source, 0),
                                           len(recipes[m].ingredients), len(recipes[m].steps)))
        winner = recipes[best]
        others = [recipes[m] for m in members if m != best]
        # merge aliases
        seen_alias = {(winner.lang_code, winner.title.casefold())}
        winner.aliases = list(winner.aliases)
        winner.diet_tags = list(dict.fromkeys(winner.diet_tags))
        for o in others:
            # winner title itself becomes alias of winner (if different)
            for lang, alias in [(o.lang_code, o.title), *o.aliases]:
                akey = (lang, _norm_space(alias).casefold())
                if akey not in seen_alias and alias:
                    winner.aliases.append((lang, _norm_space(alias)))
                    seen_alias.add(akey)
            for tag in o.diet_tags:
                if tag not in winner.diet_tags:
                    winner.diet_tags.append(tag)
            if winner.country_code is None and o.country_code:
                winner.country_code = o.country_code
        merged.append(winner)
    stats = {
        "input": n,
        "merged_clusters": sum(1 for m in clusters.values() if len(m) > 1),
        "duplicates_removed": n - len(clusters),
        "output": len(clusters),
        "comparisons": comparisons,
    }
    return merged, stats


# ---------------------------------------------------------------------------
# DB build
# ---------------------------------------------------------------------------

def slugify(name: str) -> str:
    s = unicodedata.normalize("NFKD", name)
    s = "".join(c for c in s if not unicodedata.combining(c))
    s = re.sub(r"[^a-zA-Z0-9]+", "-", s).strip("-").casefold()
    return re.sub(r"-{2,}", "-", s) or "rezept"


TEXT_DIR_BY_LANG_PREFIX = {"ar": "rtl", "he": "rtl", "fa": "rtl", "ur": "rtl"}


def build_db(recipes: List[RawRecipe]) -> Dict[str, int]:
    OUT_DB.parent.mkdir(parents=True, exist_ok=True)
    if OUT_DB.exists():
        OUT_DB.unlink()
    # keep WAL pragma OFF for build (faster bulk insert); journal mode default delete
    conn = sqlite3.connect(str(OUT_DB))
    conn.execute("PRAGMA foreign_keys=ON")
    conn.execute("""CREATE TABLE recipes(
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
        updated_at TEXT NOT NULL)""")
    conn.execute("""CREATE TABLE recipe_aliases(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        recipe_id INTEGER NOT NULL REFERENCES recipes(id) ON DELETE CASCADE,
        lang_code TEXT NOT NULL,
        alias_title TEXT NOT NULL)""")
    conn.execute("CREATE UNIQUE INDEX idx_recipe_aliases ON recipe_aliases(recipe_id, alias_title)")
    conn.execute("""CREATE VIRTUAL TABLE recipes_fts USING fts5(
        recipe_id UNINDEXED, lang_code, cuisine, title, ingredients_text, diet_tags,
        tokenize='unicode61')""")
    conn.execute("""CREATE TABLE db_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)""")
    conn.execute("CREATE INDEX idx_recipes_cuisine ON recipes(cuisine)")
    conn.execute("CREATE INDEX idx_recipes_country ON recipes(country_code)")
    cur = conn.cursor()
    now = "2026-12-06T00:00:00Z"
    inserted = 0
    aliases = 0
    for r in recipes:
        slug = slugify(r.title)
        base = slug
        # slug collision: add cuisine suffix
        n = 2
        while True:
            row = cur.execute("SELECT 1 FROM recipes WHERE canonical_slug=?", (slug,)).fetchone()
            if not row:
                break
            slug = f"{base}-{r.cuisine[:20]}-{n}"
            n += 1
        lang = r.lang_code or "en"
        tdir = TEXT_DIR_BY_LANG_PREFIX.get(lang, "ltr")
        ingredients_json = json.dumps(r.ingredients, ensure_ascii=False)
        steps_json = json.dumps(r.steps, ensure_ascii=False)
        diet_json = json.dumps(sorted(set(t.lower() for t in r.diet_tags)), ensure_ascii=False)
        cur.execute("""INSERT INTO recipes(canonical_slug, lang_code, text_dir, country_code, cuisine,
                          category, prep_minutes, cook_minutes, servings, difficulty, title, summary,
                          ingredients_json, steps_json, nutrition_json, diet_tags, source_name,
                          is_user_created, created_at, updated_at)
                       VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,0,?,?)""",
                    (slug, lang, tdir, r.country_code, r.cuisine, r.category, r.prep_minutes,
                     r.cook_minutes, r.servings if r.servings else 2, r.difficulty, r.title,
                     r.summary, ingredients_json, steps_json, None, diet_json, r.source, now, now))
        recipe_id = cur.lastrowid
        inserted += 1
        # aliases: title variants incl. original title variant spellings + dialect names
        alias_set = set()
        title_fold = r.title.casefold()
        alias_set.add((lang, title_fold, r.title))
        for alang, aalias in r.aliases:
            alias_set.add((alang or "en", _norm_space(aalias).casefold(), _norm_space(aalias)))
        alang_code = lang
        for alang, afold, aorig in alias_set:
            if afold == title_fold and alang == lang:
                continue  # the title itself lives in recipes.title
            try:
                cur.execute("INSERT INTO recipe_aliases(recipe_id, lang_code, alias_title) VALUES(?,?,?)",
                            (recipe_id, alang, aorig))
                aliases += 1
            except sqlite3.IntegrityError:
                pass
        # FTS row
        ings_text = " ".join(i["name"] for i in r.ingredients)
        diet_text = " ".join(sorted(set(t.lower() for t in r.diet_tags)))
        cur.execute("""INSERT INTO recipes_fts(recipe_id, lang_code, cuisine, title, ingredients_text, diet_tags)
                       VALUES(?,?,?,?,?,?)""",
                    (recipe_id, lang, r.cuisine, r.title, ings_text, diet_text))
    conn.commit()
    conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    conn.execute("PRAGMA journal_mode=WAL")
    conn.execute("PRAGMA optimize")
    conn.commit()
    meta = {
        "db": "recipes",
        "version": "1.0.0",
        "built_with": "tools/build_recipes_db.py",
        "recipes": str(inserted),
        "aliases": str(aliases),
        "sources": json.dumps(sorted(set(r.source for r in recipes))),
        "built_at": now,
    }
    for k, v in meta.items():
        conn.execute("INSERT INTO db_meta(key, value) VALUES(?,?)", (k, v))
    conn.commit()
    stats: Dict[str,int] = {"recipes": inserted, "aliases": aliases}
    stats["cuisines"] = conn.execute("SELECT COUNT(DISTINCT cuisine) FROM recipes").fetchone()[0]
    stats["countries"] = conn.execute("SELECT COUNT(DISTINCT country_code) FROM recipes WHERE country_code IS NOT NULL").fetchone()[0]
    stats["size_bytes"] = OUT_DB.stat().st_size
    conn.close()
    return stats


def main() -> int:
    print("== LiveFlow recipes.db build pipeline ==")
    # 1) extract all sources
    all_recipes: List[RawRecipe] = []
    extractors = [
        ("TheMealDB", extract_themealdb(RAW_DIR / "themealdb_details.json")),
        ("Wikibooks", extract_wikibooks(RAW_DIR / "wikibooks_wikitext.json")),
        ("EpicuriousMirror", extract_dpap(RAW_DIR / "dpap_recipes_filtered.jsonl")),
        ("TurkishCorpus", extract_turkish(RAW_DIR / "turkish_validation.jsonl")),
        ("KeralaCurated", extract_kerala(RAW_DIR / "kerala_dishes.json")),
        ("ItalianCurated", extract_italian(RAW_DIR / "italian_recipes.csv")),
        ("curated_seed", extract_curated_seed(SEED_FILE)),
    ]
    for name, lst in extractors:
        print(f"  extract {name}: {len(lst)}")
        all_recipes.extend(lst)
    # per-source internal title dedup (same source, same title) BEFORE global dedup
    seen_src_title: set = set()
    pre: List[RawRecipe] = []
    for r in all_recipes:
        key = (r.source, r.norm_title_key)
        if key in seen_src_title:
            continue
        seen_src_title.add(key)
        pre.append(r)
    print(f"  total after per-source dedupe: {len(pre)} (dropped {len(all_recipes)-len(pre)})")
    # 2) normalize
    for r in pre:
        r.normalize()
    # 3) global dedup AFTER full download
    merged, dstat = dedupe(pre)
    print(f"  dedupe: {dstat}")
    # 4) build db
    stats = build_db(merged)
    print(f"  db: {stats}")
    print("DONE")
    return 0


if __name__ == "__main__":
    sys.exit(main())
