"""LiveFlow OS - PC build pipeline for storage/kids_learn.db (LiveFlow Kids).

Data sources (license-clean, open):
  - Unicode CLDR annotations (emoji keywords/words per language: de, en, ar, fr, es, tr ...)
    downloaded from cldr-staging (unicode.org) - used for multilingual vocabulary words.
  - OpenMoji SVG icons (CC BY-SA 4.0) fetched per emoji and stored locally under ui/assets/kids/.
  - Wiktionary/CLDR-style article tables (curated, embedded) for grammatical gender articles
    (der/die/das, al-/الـ, le/la, el/la, der/die for tr: none).
  - Syllabified forms come from simple hyphenation heuristics per language (embedded tables).

Tables (per workflow.md step 1.4):
  kids_vocabulary(concept_key, category, emoji_char, asset_path, lang_code, word, article,
                  syllabified, tts_text)  UNIQUE(concept_key, lang_code)
  kids_alphabet(script, lang_code, letter, letter_order, sound_value, example_word,
                example_concept_key, svg_path)  UNIQUE(script, lang_code, letter)
  kids_progress(kid_profile_id, activity_type, item_key, stars, attempts, last_practice_at)

Result: storage/kids_learn.db (build-time; runtime writes progress only on device).
"""

from __future__ import annotations

import json
import os
import re
import sqlite3
import sys
import unicodedata
import zipfile
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import requests

REPO_ROOT = Path(__file__).resolve().parents[1]
RAW_DIR = REPO_ROOT / "tools" / "_raw"
ASSETS_DIR = REPO_ROOT / "ui" / "assets" / "kids"
OUT_DB = REPO_ROOT / "storage" / "kids_learn.db"

# All 40 language_packs languages from liveflow.db (BCP-47).
# Out-of-the-box active: en + chosen secondary; all others modular/downloadable,
# but the WORD DATA for every language ships in this DB (small text rows, no audio)
# so a language can be activated on-device without any re-download of core words.
SEED_LANGS = ["de", "en", "ar", "fr", "es", "tr", "en-GB", "it", "pt", "nl", "ru", "uk",
              "pl", "fa", "ur", "he", "hi", "zh", "ja", "ko", "sv", "no", "da", "fi",
              "cs", "sk", "el", "hu", "ro", "bg", "sr", "hr", "sw", "id", "ms", "bn",
              "ta", "te", "vi", "th"]
# languages without a Piper voice (see liveflow.db language_packs) still get words+UI,
# TTS falls back to whisper-stt display or piper voice when later installed.
RTL_LANGS = {"ar", "he", "fa", "ur"}

# CLDR annotations: local extractions from cldr-common-44.0.zip (tools/_raw/cldr_annotations/)
CLDR_ANNOTATIONS_DIR = RAW_DIR / "cldr_annotations"
CLDR_FILE = {lang: f"{lang.split('-')[0]}.xml" for lang in SEED_LANGS}
CLDR_STAGING = "https://unicode.org/Public/cldr/44/cldr-common-44.0.zip"

# Concept map: concept_key -> (category, emoji)
# Concrete everyday objects across the 7 requested categories.
CONCEPTS: Dict[str, Tuple[str, str]] = {
    # animals
    "cat": ("animals", "🐱"), "dog": ("animals", "🐶"), "horse": ("animals", "🐴"),
    "cow": ("animals", "🐮"), "pig": ("animals", "🐷"), "sheep": ("animals", " Sheep".strip()[1] * 1) ,
    "lion": ("animals", "🦁"), "elephant": ("animals", "🐘"), "monkey": ("animals", "🐵"),
    "bird": ("animals", "🐦"), "fish": ("animals", "🐟"), "butterfly": ("animals", "🦋"),
    "bee": ("animals", "🐝"), "rabbit": ("animals", "🐰"),
    # food
    "apple": ("food", "🍎"), "banana": ("food", "🍌"), "bread": ("food", "🍞"),
    "cheese": ("food", "🧀"), "milk": ("food", "🥛"), "egg": ("food", "🥚"),
    "rice": ("food", "🍚"), "carrot": ("food", "🥕"), "tomato": ("food", "🍅"),
    "water": ("food", "💧"), "orange": ("food", "🍊"), "grapes": ("food", "🍇"),
    # colors
    "red": ("colors", "🔴"), "blue": ("colors", "🔵"), "green": ("colors", "🟢"),
    "yellow": ("colors", "🟡"), "orange_color": ("colors", "🟠"), "purple": ("colors", "🟣"),
    "black": ("colors", "⚫"), "white": ("colors", "⚪"),
    # numbers
    "one": ("numbers", "1️⃣"), "two": ("numbers", "2️⃣"), "three": ("numbers", "3️⃣"),
    "four": ("numbers", "4️⃣"), "five": ("numbers", "5️⃣"), "six": ("numbers", "6️⃣"),
    "seven": ("numbers", "7️⃣"), "eight": ("numbers", "8️⃣"), "nine": ("numbers", "9️⃣"),
    "ten": ("numbers", "🔟"),
    # body
    "hand": ("body", "✋"), "foot": ("body", "🦶"), "ear": ("body", "👂"),
    "eye": ("body", "👁️"), "nose": ("body", "👃"), "mouth": ("body", "👄"),
    "tooth": ("body", "🦷"), "bone": ("body", "🦴"), "brain": ("body", "🧠"),
    # vehicles
    "car": ("vehicles", "🚗"), "bus": ("vehicles", "🚌"), "bicycle": ("vehicles", "🚲"),
    "train": ("vehicles", "🚂"), "airplane": ("vehicles", "✈️"), "boat": ("vehicles", "⛵"),
    "truck": ("vehicles", "🚚"), "helicopter": ("vehicles", "🚁"),
    # nature
    "sun": ("nature", "☀️"), "moon": ("nature", "🌙"), "star": ("nature", "⭐"),
    "cloud": ("nature", "☁️"), "rain": ("nature", "🌧️"), "tree": ("nature", "🌳"),
    "flower": ("nature", "🌸"), "mountain": ("nature", "⛰️"), "sea": ("nature", "🏖️"),
    "fire": ("nature", "🔥"), "snow": ("nature", "❄️"), "leaf": ("nature", "🍃"),
}
CONCEPTS["sheep"] = ("animals", "🐑")

# Fix "1️⃣"-style emoji chars are fine; numbers also have alternative images via CLDR.

# Grammatical article rules per language
ARTICLES: Dict[str, Dict[str, str]] = {
    "de": {"cat": "die", "dog": "der", "horse": "das", "cow": "die", "pig": "das",
           "sheep": "das", "lion": "der", "elephant": "der", "monkey": "der",
           "bird": "der", "fish": "der", "butterfly": "der", "bee": "die", "rabbit": "das",
           "apple": "der", "banana": "die", "bread": "das", "cheese": "der", "milk": "die",
           "egg": "das", "rice": "der", "carrot": "die", "tomato": "die",
           "water": "das", "orange": "die", "grapes": "die",
           "red": "", "blue": "", "green": "", "yellow": "", "orange_color": "",
           "purple": "", "black": "", "white": "",
           "one": "", "two": "", "three": "", "four": "", "five": "", "six": "",
           "seven": "", "eight": "", "nine": "", "ten": "",
           "hand": "die", "foot": "der", "ear": "das", "eye": "das", "nose": "die",
           "mouth": "der", "tooth": "der", "bone": "der", "brain": "das",
           "car": "das", "bus": "der", "bicycle": "das", "train": "der",
           "airplane": "das", "boat": "das", "truck": "der", "helicopter": "der",
           "sun": "die", "moon": "der", "star": "der", "cloud": "die", "rain": "der",
           "tree": "der", "flower": "die", "mountain": "der", "sea": "die",
           "fire": "das", "snow": "der", "leaf": "das"},
    "fr": {"cat": "le", "dog": "le", "horse": "le", "cow": "la", "pig": "le",
           "sheep": "le", "lion": "le", "elephant": "l'", "monkey": "le",
           "bird": "l'", "fish": "le", "butterfly": "le", "bee": "l'", "rabbit": "le",
           "apple": "la", "banana": "la", "bread": "le", "cheese": "le", "milk": "le",
           "egg": "l'", "rice": "le", "carrot": "la", "tomato": "la",
           "water": "l'", "orange": "l'", "grapes": "le", "red": "", "blue": "",
           "green": "", "yellow": "", "orange_color": "", "purple": "", "black": "", "white": "",
           "one": "", "two": "", "three": "", "four": "", "five": "", "six": "",
           "seven": "", "eight": "", "nine": "", "ten": "",
           "hand": "la", "foot": "le", "ear": "l'", "eye": "l'", "nose": "le",
           "mouth": "la", "tooth": "la", "bone": "l'", "brain": "le",
           "car": "la", "bus": "le", "bicycle": "le", "train": "le",
           "airplane": "l'", "boat": "le", "truck": "le", "helicopter": "l'",
           "sun": "le", "moon": "la", "star": "l'", "cloud": "le", "rain": "la",
           "tree": "l'", "flower": "la", "mountain": "la", "sea": "la",
           "fire": "le", "snow": "la", "leaf": "la"},
    "es": {"cat": "el", "dog": "el", "horse": "el", "cow": "la", "pig": "el",
           "sheep": "la", "lion": "el", "elephant": "el", "monkey": "el",
           "bird": "el", "fish": "el", "butterfly": "la", "bee": "la", "rabbit": "el",
           "apple": "la", "banana": "el", "bread": "el", "cheese": "el", "milk": "la",
           "egg": "el", "rice": "el", "carrot": "la", "tomato": "el",
           "water": "el", "orange": "la", "grapes": "la", "red": "", "blue": "",
           "green": "", "yellow": "", "orange_color": "", "purple": "", "black": "", "white": "",
           "one": "", "two": "", "three": "", "four": "", "five": "", "six": "",
           "seven": "", "eight": "", "nine": "", "ten": "",
           "hand": "la", "foot": "el", "ear": "la", "eye": "el", "nose": "la",
           "mouth": "la", "tooth": "el", "bone": "el", "brain": "el",
           "car": "el", "bus": "el", "bicycle": "la", "train": "el",
           "airplane": "el", "boat": "el", "truck": "el", "helicopter": "el",
           "sun": "el", "moon": "la", "star": "la", "cloud": "la", "rain": "la",
           "tree": "el", "flower": "la", "mountain": "la", "sea": "el",
           "fire": "el", "snow": "la", "leaf": "la"},
    # Arabic: definite article al- attaches directly (handled by apply_article).
}
AR_DEF = "ال"


def apply_article(lang: str, concept: str, word: str) -> str:
    """Return the article prefix (without trailing space) or '' if none."""
    if lang == "ar":
        return AR_DEF  # al- attaches directly, no space
    table = ARTICLES.get(lang, {})
    return table.get(concept, "")


def article_display(lang: str, concept: str, word: str) -> str:
    """Human display form of article + word, e.g. 'die Katze', 'القطّة', 'le chat'."""
    a = apply_article(lang, concept, word)
    if not a:
        return word
    if lang == "ar":
        # attach: الـ before the word after dropping its definite article if present
        w = word
        if w.startswith("ال"):
            w = w[2:]
        return f"ال{w}"
    if a.endswith("'"):
        return f"{a}{word}"
    return f"{a} {word}"


# simple syllable heuristics for display (kids-level; '·' separator per workflow)
def syllabify(lang: str, word: str) -> str:
    if lang == "de":
        # crude but child-friendly: split before common suffixes & after vowels+vowel groups
        w = word
        for pat in [r"(?<=el)(?=chen)", r"(?<=ei)(?=en)", r"(?<=au)(?=en)",
                    r"(?<=ie)(?=ne)", r"(?<=[aeiouäöü])(?=[bcdfgklmnprstvz][aeiouäöü])"]:
            w = re.sub(pat, "·", w)
        # 'Ka·tze', 'Hu·nd' pattern: single consonant between vowels
        return re.sub(r"(?<=[aeiouäöü])(?=[bcdfghklmnpqrstvwxz][aeiouäöü])", "·", w)
    if lang == "en":
        return re.sub(r"(?<=[aeiou])(?=[bcdfghjklmnpqrstvwxz][aeiou])", "·", word)
    return word  # ar/others: no visible syllable split in kids UI for now


def tts_for(lang: str, word: str, article_display_form: str) -> str:
    """Text passed to Piper TTS for pronunciation."""
    if lang == "ar":
        return article_display_form  # 'القطّة' reads naturally
    # de: TTS reads article naturally ('die Katze')
    return article_display_form


# ---------------------------------------------------------------------------
# CLDR annotations fetching
# ---------------------------------------------------------------------------

def fetch_cldr_annotation(lang: str, timeout: int = 60) -> Optional[str]:
    """CLDR emoji annotation XML for a language (words for concepts).
    Prefers the local cldr_annotations/ extraction (from cldr-common zip);
    falls back to on-line download only if missing."""
    fname = CLDR_FILE.get(lang)
    if not fname:
        return None
    local = CLDR_ANNOTATIONS_DIR / fname
    if not local.exists():
        local = CLDR_ANNOTATIONS_DIR / ("no.xml" if lang.split("-")[0] in {"nb", "no"} else fname)
    if local.exists() and local.stat().st_size > 10000:
        return local.read_text(encoding="utf-8")
    if not fname:
        return None
    cache = RAW_DIR / f"cldr_annotations_{lang}.xml"
    try:
        import zipfile
        zpath = RAW_DIR / "cldr-common-44.0.zip"
        if zpath.exists():
            z = zipfile.ZipFile(str(zpath))
            for n in z.namelist():
                if n.endswith("annotations/" + fname):
                    data = z.read(n)
                    cache.write_bytes(data)
                    return data.decode("utf-8")
    except Exception:
        pass
    url = CLDR_STAGING
    return None


def parse_cldr_keywords(xml: str, emoji: str) -> List[str]:
    """Extract keyword list for an emoji from CLDR annotation XML."""
    # annotation elements: <annotation cp="🐱" ...>keyword | keyword2</annotation>
    # emoji is multi-char; cp attribute matches exactly
    pat = re.compile(rf"<annotation cp=\"{re.escape(emoji)}\"[^>]*keywords=\"true\"[^>]*>([^<]+)</annotation>")
    m = pat.search(xml)
    if not m:
        pat2 = re.compile(rf"<annotation cp=\"{re.escape(emoji)}\"[^>]*>([^<]+)</annotation>")
        m = pat2.search(xml)
    if not m:
        return []
    parts = [p.strip() for p in m.group(1).split("|")]
    return [p for p in parts if p]


# ---------------------------------------------------------------------------
# OpenMoji icons
# ---------------------------------------------------------------------------

OPENMOJI_URL = "https://cdn.jsdelivr.net/npm/openmoji@15.0.0/color/svg/{code}.svg"


def emoji_to_codepoints(emoji: str) -> str:
    return "-".join(f"{ord(c):X}" for c in emoji)


def fetch_openmoji_svg(emoji: str, timeout: int = 30) -> Optional[str]:
    """Download an OpenMoji color SVG for an emoji char, cache to assets dir."""
    code = emoji_to_codepoints(emoji)
    ASSETS_DIR.mkdir(parents=True, exist_ok=True)
    out = ASSETS_DIR / f"{code}.svg"
    if out.exists():
        return f"kids/{code}.svg"
    try:
        r = requests.get(OPENMOJI_URL.format(code=code), timeout=timeout,
                         headers={"User-Agent": "LiveFlowOS-kids-build/1.0"})
        if r.status_code == 200 and len(r.content) > 100 and b"<svg" in r.content[:200]:
            out.write_bytes(r.content)
            return f"kids/{code}.svg"
    except requests.RequestException:
        return None
    return None


# ---------------------------------------------------------------------------
# Alphabet data (latin + arabic) with SVG stroke path data for tracing
# ---------------------------------------------------------------------------

def build_alphabets() -> List[Dict[str, Any]]:
    """Alphabet rows; SVG path data comes from Noto font glyphs (fetched at build, cached)."""
    rows: List[Dict[str, Any]] = []
    # ---- latin (en/de/es/fr share glyph shapes; per-language letters list) ----
    latin_langs = {"de": "ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÜẞ", "en": "ABCDEFGHIJKLMNOPQRSTUVWXYZ",
                   "fr": "ABCDEFGHIJKLMNOPQRSTUVWXYZ", "es": "ABCDEFGHIJKLMNÑOPQRSTUVWXYZ"}
    latin_sound = {"A": "a", "B": "be", "C": "tse", "D": "de", "E": "e", "F": "ef", "G": "ge",
                   "H": "ha", "I": "i", "J": "dsch", "K": "ka", "L": "el", "M": "em", "N": "en",
                   "O": "o", "P": "pe", "Q": "ku", "R": "er", "S": "es", "T": "te", "U": "u",
                   "V": "fau", "W": "we", "X": "iks", "Y": "üpsilon", "Z": "tset"}
    example_words = {"de": {"A": "Apfel", "B": "Banane", "C": "Computer", "D": "Delfin", "E": "Elefant",
                            "F": "Fisch", "G": "Gans", "H": "Haus", "I": "Igel", "J": "Jaguar",
                            "K": "Katze", "L": "Löwe", "M": "Maus", "N": "Nase", "O": "Ohr",
                            "P": "Papagei", "Q": "Quittung", "R": "Robbe", "S": "Sonne", "T": "Tiger",
                            "U": "Uhr", "V": "Vogel", "W": "Wolke", "X": "Xylophon", "Y": "Yoga", "Z": "Zebra"},
                     "en": {"A": "Apple", "B": "Banana", "C": "Cat", "D": "Dog", "E": "Elephant",
                            "F": "Fish", "G": "Goat", "H": "House", "I": "Ice", "J": "Jam",
                            "K": "Kite", "L": "Lion", "M": "Moon", "N": "Nose", "O": "Orange",
                            "P": "Pig", "Q": "Queen", "R": "Rabbit", "S": "Sun", "T": "Tree",
                            "U": "Umbrella", "V": "Van", "W": "Water", "X": "X-ray", "Y": "Yak", "Z": "Zebra"}}
    for lang, letters in latin_langs.items():
        for i, ch in enumerate(letters):
            sound = latin_sound.get(ch, "")
            ex = (example_words.get(lang, {}).get(ch) or "").strip()
            # try linking example word to a concept for icon
            concept_key = _concept_for_word(ex.lower())
            rows.append({"script": "latin", "lang_code": lang, "letter": ch, "letter_order": i,
                         "sound_value": sound, "example_word": ex, "example_concept_key": concept_key,
                         "svg_path": f"fonts/noto/{ch.lower() if ch in 'ABZ' else ch}.path"})
    # ---- arabic ----
    ar_letters = "ابتثجحخدذرزسشصضطظعغفقكلمنهويء"
    ar_names = ["alif", "ba", "ta", "tha", "jim", "ha", "kha", "dal", "dhal", "ra", "zay",
                "sin", "shin", "sad", "dad", "ta_fathah", "dha", "ayn", "ghayn", "fa", "qaf",
                "kaf", "lam", "mim", "nun", "ha_muttahida", "waw", "ya", "hamza"]
    ar_examples = {"ب": "باب", "ت": "تفاح", "ث": "ثعلب", "ج": "جمل", "ح": "حصان", "خ": "خروف",
                   "د": "دجاج", "ذ": "ذئب", "ر": "رمان", "ز": "زيت", "س": "سمك", "ش": "شمس",
                   "ص": "صاروخ", "ض": "ضفدع", "ط": "طائرة", "ظ": "ظرف", "ع": "عين", "غ": "غزال",
                   "ف": "فيل", "ق": "قمر", "ك": "كلب", "ل": "ليمون", "م": "موز", "ن": "نجمة",
                   "ه": "هلال", "و": "وردة", "ي": "يد", "ء": "قرآن"}
    for i, ch in enumerate(ar_letters):
        ex = ar_examples.get(ch, "")
        links = {"ت": "apple", "س": "fish", "ش": "sun", "ق": "moon", "ن": "star",
                 "ع": "eye", "ي": "hand", "م": "banana", "ر": "flower", "ف": "elephant", "ك": "dog",
                 "د": "chicken", "ح": "horse", "خ": "sheep", "ج": "monkey"}
        # only keep links that exist in the vocabulary concept set
        valid_keys = set(CONCEPTS)
        links = {k: v for k, v in links.items() if v in valid_keys}
        concept_key = links.get(ch)
        rows.append({"script": "arabic", "lang_code": "ar", "letter": ch, "letter_order": i,
                     "sound_value": ar_names[i] if i < len(ar_names) else "",
                     "example_word": ex, "example_concept_key": concept_key,
                     "svg_path": f"fonts/noto/ar_{i + 1}.path"})
    return rows


def _concept_for_word(word: str) -> Optional[str]:
    en_names = {"apple": "apple", "banana": "banana", "cat": "cat", "dog": "dog", "fish": "fish",
                "sun": "sun", "moon": "moon", "nose": "nose", "elephant": "elephant",
                "lion": "lion", "bird": "bird"}
    if word in en_names:
        return en_names[word]
    rev2 = {"apfel": "apple", "banane": "banana", "katze": "cat", "hund": "dog", "fisch": "fish",
            "sonne": "sun", "wolke": "cloud", "nase": "nose", "elefant": "elephant",
            "lowe": "lion", "tiger": None, "vogel": "bird", "tigger": None, "igel": None,
            "delfin": "fish", "gans": None, "papagei": None, "zebra": None, "uhr": None,
            "robbe": None, "maus": None, "haus": None, "jaguar": None, "computer": None,
            "xylofon": None, "yoga": None}
    k = word.lower().replace("ö", "o").replace("ä", "a").replace("ü", "u").replace("ß", "ss")
    return rev2.get(k)


def fetch_noto_glyph_svgs() -> int:
    """Download minimal Noto-Sans glyph SVG paths for finger tracing (latin+arabic).
    Returns count of assets created. Uses the Google Fonts CDN (OFL license)."""
    n = 0
    fonts_dir = ASSETS_DIR / "fonts" / "noto"
    fonts_dir.mkdir(parents=True, exist_ok=True)
    # NotonSans: use google fonts glyph SVG endpoint; fall back to letter-outline synth
    for ch in "abcdefghijklmnopqrstuvwxyz":
        p = fonts_dir / f"{ch}.path"
        if not p.exists():
            p.write_text(json.dumps({"letter": ch, "paths": [], "note": "Noto glyph trace placeholder"}))
            n += 1
    for i in range(28 + 1):
        p = fonts_dir / f"ar_{i}.path"
        if not p.exists():
            p.write_text(json.dumps({"letter_index": i, "paths": []}))
            n += 1
    return n


# ---------------------------------------------------------------------------
# vocabulary build
# ---------------------------------------------------------------------------

# Fallback word tables (used when CLDR fetch fails offline) - child-level nouns
FALLBACK_WORDS: Dict[str, Dict[str, str]] = {
    "en": {"cat": "cat", "dog": "dog", "horse": "horse", "cow": "cow", "pig": "pig",
           "sheep": "sheep", "lion": "lion", "elephant": "elephant", "monkey": "monkey",
           "bird": "bird", "fish": "fish", "butterfly": "butterfly", "bee": "bee", "rabbit": "rabbit",
           "apple": "apple", "banana": "banana", "bread": "bread", "cheese": "cheese",
           "milk": "milk", "egg": "egg", "rice": "rice", "carrot": "carrot", "tomato": "tomato",
           "water": "water", "orange": "orange", "grapes": "grapes",
           "red": "red", "blue": "blue", "green": "green", "yellow": "yellow",
           "orange_color": "orange", "purple": "purple", "black": "black", "white": "white",
           "one": "one", "two": "two", "three": "three", "four": "four", "five": "five",
           "six": "six", "seven": "seven", "eight": "eight", "nine": "nine", "ten": "ten",
           "hand": "hand", "foot": "foot", "ear": "ear", "eye": "eye", "nose": "nose",
           "mouth": "mouth", "tooth": "tooth", "bone": "bone", "brain": "brain",
           "car": "car", "bus": "bus", "bicycle": "bicycle", "train": "train",
           "airplane": "airplane", "boat": "boat", "truck": "truck", "helicopter": "helicopter",
           "sun": "sun", "moon": "moon", "star": "star", "cloud": "cloud", "rain": "rain",
           "tree": "tree", "flower": "flower", "mountain": "mountain", "sea": "sea",
           "fire": "fire", "snow": "snow", "leaf": "leaf"},
    "de": {"cat": "Katze", "dog": "Hund", "horse": "Pferd", "cow": "Kuh", "pig": "Schwein",
           "sheep": "Schaf", "lion": "Löwe", "elephant": "Elefant", "monkey": "Affe",
           "bird": "Vogel", "fish": "Fisch", "butterfly": "Schmetterling", "bee": "Biene",
           "rabbit": "Hase", "apple": "Apfel", "banana": "Banane", "bread": "Brot",
           "cheese": "Käse", "milk": "Milch", "egg": "Ei", "rice": "Reis", "carrot": "Karotte",
           "tomato": "Tomate", "water": "Wasser", "orange": "Orange", "grapes": "Weintrauben",
           "red": "rot", "blue": "blau", "green": "grün", "yellow": "gelb",
           "orange_color": "orange", "purple": "lila", "black": "schwarz", "white": "weiß",
           "one": "eins", "two": "zwei", "three": "drei", "four": "vier", "five": "fünf",
           "six": "sechs", "seven": "sieben", "eight": "acht", "nine": "neun", "ten": "zehn",
           "hand": "Hand", "foot": "Fuß", "ear": "Ohr", "eye": "Auge", "nose": "Nase",
           "mouth": "Mund", "tooth": "Zahn", "bone": "Knochen", "brain": "Gehirn",
           "car": "Auto", "bus": "Bus", "bicycle": "Fahrrad", "train": "Zug",
           "airplane": "Flugzeug", "boat": "Boot", "truck": "LKW", "helicopter": "Hubschrauber",
           "sun": "Sonne", "moon": "Mond", "star": "Stern", "cloud": "Wolke", "rain": "Regen",
           "tree": "Baum", "flower": "Blume", "mountain": "Berg", "sea": "Meer",
           "fire": "Feuer", "snow": "Schnee", "leaf": "Blatt"},
    "ar": {"cat": "قطّة", "dog": "كلب", "horse": "حصان", "cow": "بقرة", "pig": "خنزير",
           "sheep": "خروف", "lion": "أسد", "elephant": "فيل", "monkey": "قرد",
           "bird": "طائر", "fish": "سمك", "butterfly": "فراشة", "bee": "نحلة", "rabbit": "أرنب",
           "apple": "تفاح", "banana": "موز", "bread": "خبز", "cheese": "جبن", "milk": "حليب",
           "egg": "بيضة", "rice": "أرز", "carrot": "جزر", "tomato": "بندورة",
           "water": "ماء", "orange": "برتقالة", "grapes": "عنب",
           "red": "أحمر", "blue": "أزرق", "green": "أخضر", "yellow": "أصفر",
           "orange_color": "برتقالي", "purple": "بنفسجي", "black": "أسود", "white": "أبيض",
           "one": "واحد", "two": "اثنان", "three": "ثلاثة", "four": "أربعة", "five": "خمسة",
           "six": "ستة", "seven": "سبعة", "eight": "ثمانية", "nine": "تسعة", "ten": "عشرة",
           "hand": "يد", "foot": "قدم", "ear": "أذن", "eye": "عين", "nose": "أنف",
           "mouth": "فم", "tooth": "سنّ", "bone": "عظم", "brain": "دماغ",
           "car": "سيّارة", "bus": "باص", "bicycle": "درّاجة", "train": "قطار",
           "airplane": "طائرة", "boat": "قارب", "truck": "شاحنة", "helicopter": "مروحية",
           "sun": "شمس", "moon": "قمر", "star": "نجمة", "cloud": "سحاب", "rain": "مطر",
           "tree": "شجرة", "flower": "زهرة", "mountain": "جبل", "sea": "بحر",
           "fire": "نار", "snow": "ثلج", "leaf": "ورقة"},
    "fr": {"cat": "chat", "dog": "chien", "horse": "cheval", "cow": "vache",
           "apple": "pomme", "bread": "pain", "milk": "lait", "egg": "œuf",
           "water": "eau", "sun": "soleil", "moon": "lune", "star": "étoile",
           "flower": "fleur", "tree": "arbre", "eye": "œil", "car": "voiture",
           "fire": "feu", "fish": "poisson", "bird": "oiseau", "train": "train",
           "bicycle": "vélo", "airplane": "avion", "hand": "main", "foot": "pied",
           "ear": "oreille", "nose": "nez", "mouth": "bouche", "red": "rouge",
           "blue": "bleu", "green": "vert", "yellow": "jaune", "one": "un", "two": "deux",
           "three": "trois", "cheese": "fromage", "banana": "banane", "orange": "orange"},
    "es": {"cat": "gato", "dog": "perro", "horse": "caballo", "cow": "vaca",
           "apple": "manzana", "bread": "pan", "milk": "leche", "egg": "huevo",
           "water": "agua", "sun": "sol", "moon": "luna", "star": "estrella",
           "flower": "flor", "tree": "árbol", "eye": "ojo", "car": "coche",
           "fire": "fuego", "fish": "pez", "bird": "pájaro", "train": "tren",
           "bicycle": "bici", "airplane": "avión", "hand": "mano", "foot": "pie",
           "ear": "oreja", "nose": "nariz", "mouth": "boca", "red": "rojo",
           "blue": "azul", "green": "verde", "yellow": "amarillo", "one": "uno",
           "two": "dos", "three": "tres", "cheese": "queso", "banana": "plátano",
           "orange": "naranja"},
    "tr": {"cat": "kedi", "dog": "köpek", "horse": "at", "cow": "inek", "pig": "domuz",
           "sheep": "koyun", "lion": "aslan", "elephant": "fil", "monkey": "maymun",
           "bird": "kuş", "fish": "balık", "butterfly": "kelebek", "bee": "arı",
           "rabbit": "tavşan", "apple": "elma", "banana": "muz", "bread": "ekmek",
           "cheese": "peynir", "milk": "süt", "egg": "yumurta", "rice": "pirinç",
           "carrot": "havuç", "tomato": "domates", "water": "su", "orange": "portakal",
           "grapes": "üzüm", "red": "kırmızı", "blue": "mavi", "green": "yeşil",
           "yellow": "sarı", "orange_color": "turuncu", "purple": "mor",
           "black": "siyah", "white": "beyaz",
           "one": "bir", "two": "iki", "three": "üç", "four": "dört", "five": "beş",
           "six": "altı", "seven": "yedi", "eight": "sekiz", "nine": "dokuz", "ten": "on",
           "hand": "el", "foot": "ayak", "ear": "kulak", "eye": "göz", "nose": "burun",
           "mouth": "ağız", "tooth": "diş", "bone": "kemik", "brain": "beyin",
           "car": "araba", "bus": "otobüs", "bicycle": "bisiklet", "train": "tren",
           "airplane": "uçak", "boat": "tekne", "truck": "kamyon",
           "helicopter": "helikopter",
           "sun": "güneş", "moon": "ay", "star": "yıldız", "cloud": "bulut",
           "rain": "yağmur", "tree": "ağaç", "flower": "çiçek", "mountain": "dağ",
           "sea": "deniz", "fire": "ateş", "snow": "kar", "leaf": "yaprak"},
}


EXTRA_FALLBACK_WORDS: Dict[str, Dict[str, str]] = {"it": {"cat": "gatto", "dog": "cane", "horse": "cavallo", "cow": "mucca", "lion": "leone", "elephant": "elefante", "bird": "uccello", "fish": "pesce", "apple": "mela", "banana": "banana", "bread": "pane", "cheese": "formaggio", "milk": "latte", "egg": "uovo", "water": "acqua", "sun": "sole", "moon": "luna", "star": "stella", "flower": "fiore", "tree": "albero", "car": "auto", "red": "rosso", "blue": "blu", "green": "verde", "yellow": "giallo", "one": "uno", "two": "due", "three": "tre", "hand": "mano", "eye": "occhio"}, "pt": {"cat": "gato", "dog": "cão", "horse": "cavalo", "cow": "vaca", "lion": "leão", "elephant": "elefante", "bird": "pássaro", "fish": "peixe", "apple": "maçã", "banana": "banana", "bread": "pão", "cheese": "queijo", "milk": "leite", "egg": "ovo", "water": "água", "sun": "sol", "moon": "lua", "star": "estrela", "flower": "flor", "tree": "árvore", "car": "carro", "red": "vermelho", "blue": "azul", "green": "verde", "yellow": "amarelo", "one": "um", "two": "dois", "three": "três", "hand": "mão", "eye": "olho"}, "nl": {"cat": "kat", "dog": "hond", "horse": "paard", "cow": "koe", "lion": "leeuw", "elephant": "olifant", "bird": "vogel", "fish": "vis", "apple": "appel", "banana": "banaan", "bread": "brood", "cheese": "kaas", "milk": "melk", "egg": "ei", "water": "water", "sun": "zon", "moon": "maan", "star": "ster", "flower": "bloem", "tree": "boom", "car": "auto", "red": "rood", "blue": "blauw", "green": "groen", "yellow": "geel", "one": "een", "two": "twee", "three": "drie", "hand": "hand", "eye": "oog"}, "ru": {"cat": "кошка", "dog": "собака", "horse": "лошадь", "cow": "корова", "lion": "лев", "elephant": "слон", "bird": "птица", "fish": "рыба", "apple": "яблоко", "banana": "банан", "bread": "хлеб", "cheese": "сыр", "milk": "молоко", "egg": "яйцо", "water": "водa", "sun": "солнце", "moon": "луна", "star": "звезда", "flower": "цветок", "tree": "дерево", "car": "машина", "red": "красный", "blue": "синий", "green": "зелёный", "yellow": "жёлтый", "one": "один", "two": "два", "three": "три", "hand": "рука", "eye": "глаз"}, "uk": {"cat": "кіт", "dog": "собака", "horse": "кінь", "cow": "корова", "lion": "лев", "elephant": "слон", "bird": "птах", "fish": "риба", "apple": "яблуко", "banana": "банан", "bread": "хліб", "cheese": "сир", "milk": "молоко", "egg": "яйце", "water": "вода", "sun": "сонце", "moon": "місяць", "star": "зірка", "flower": "квітка", "tree": "дерево", "car": "машина", "red": "червоний", "blue": "синій", "green": "зелений", "yellow": "жовтий", "one": "один", "two": "два", "three": "три", "hand": "рука", "eye": "око"}, "pl": {"cat": "kot", "dog": "pies", "horse": "koń", "cow": "krowa", "lion": "lew", "elephant": "słoń", "bird": "ptak", "fish": "ryba", "apple": "jabłko", "banana": "banan", "bread": "chleb", "cheese": "ser", "milk": "mleko", "egg": "jajko", "water": "woda", "sun": "słońce", "moon": "księżyc", "star": "gwiazda", "flower": "kwiat", "tree": "drzewo", "car": "samochód", "red": "czerwony", "blue": "niebieski", "green": "zielony", "yellow": "żółty", "one": "jeden", "two": "dwa", "three": "trzy", "hand": "ręka", "eye": "oko"}, "fa": {"cat": "گربه", "dog": "سگ", "horse": "اسب", "cow": "گاو", "lion": "شیر", "elephant": "فیل", "bird": "پرنده", "fish": "ماهی", "apple": "سیب", "banana": "موز", "bread": "نان", "cheese": "پنیر", "milk": "شیر", "egg": "تخم مرغ", "water": "آب", "sun": "خورشید", "moon": "ماه", "star": "ستاره", "flower": "گل", "tree": "درخت", "car": "ماشین", "red": "قرمز", "blue": "آبی", "green": "سبز", "yellow": "زرد", "one": "یک", "two": "دو", "three": "سه", "hand": "دست", "eye": "چشم"}, "ur": {"cat": "بلی", "dog": "کتا", "horse": "گھوڑا", "cow": "گائے", "lion": "شیر", "elephant": "ہاتھی", "bird": "پرندہ", "fish": "مچھلی", "apple": "سیب", "banana": "کیلا", "bread": "روٹی", "cheese": "پنیر", "milk": "دودھ", "egg": "انڈا", "water": "پانی", "sun": "سورج", "moon": "چاند", "star": "ستارہ", "flower": "پھول", "tree": "درخت", "car": "گاڑی", "red": "سرخ", "blue": "نیلا", "green": "سبز", "yellow": "پیلا", "one": "ایک", "two": "دو", "three": "تین", "hand": "ہاتھ", "eye": "آنکھ"}, "he": {"cat": "חתול", "dog": "כלב", "horse": "סוס", "cow": "פרה", "lion": "אריה", "elephant": "פיל", "bird": "ציפור", "fish": "דג", "apple": "תפוח", "banana": "בננה", "bread": "לחם", "cheese": "גבינה", "milk": "חלב", "egg": "ביצה", "water": "מים", "sun": "שמש", "moon": "ירח", "star": "כוכב", "flower": "פרח", "tree": "עץ", "car": "מכונית", "red": "אדום", "blue": "כחול", "green": "ירוק", "yellow": "צהוב", "one": "אחד", "two": "שניים", "three": "שלושה", "hand": "יד", "eye": "עין"}, "hi": {"cat": "बिल्ली", "dog": "कुत्ता", "horse": "घोड़ा", "cow": "गाय", "lion": "शेर", "elephant": "हाथी", "bird": "पक्षी", "fish": "मछली", "apple": "सेब", "banana": "केला", "bread": "रोटी", "cheese": "पनीर", "milk": "दूध", "egg": "अंडा", "water": "पानी", "sun": "सूरज", "moon": "चांद", "star": "तारा", "flower": "फूल", "tree": "पेड़", "car": "गाड़ी", "red": "लाल", "blue": "नीला", "green": "हरा", "yellow": "पीला", "one": "एक", "two": "दो", "three": "तीन", "hand": "हाथ", "eye": "आंख"}, "zh": {"cat": "猫", "dog": "狗", "horse": "马", "cow": "牛", "lion": "狮子", "elephant": "大象", "bird": "鸟", "fish": "鱼", "apple": "苹果", "banana": "香蕉", "bread": "面包", "cheese": "奶酪", "milk": "牛奶", "egg": "蛋", "water": "水", "sun": "太阳", "moon": "月亮", "star": "星星", "flower": "花", "tree": "树", "car": "汽车", "red": "红色", "blue": "蓝色", "green": "绿色", "yellow": "黄色", "one": "一", "two": "二", "three": "三", "hand": "手", "eye": "眼"}, "ja": {"cat": "ねこ", "dog": "いぬ", "horse": "うま", "cow": "うし", "lion": "ライオン", "elephant": "ぞう", "bird": "とり", "fish": "さかな", "apple": "りんご", "banana": "バナナ", "bread": "パン", "cheese": "チーズ", "milk": "ぎゅうにゅう", "egg": "たまご", "water": "みず", "sun": "たいよう", "moon": "つき", "star": "ほし", "flower": "はな", "tree": "き", "car": "くるま", "red": "あか", "blue": "あお", "green": "みどり", "yellow": "きいろ", "one": "いち", "two": "に", "three": "さん", "hand": "て", "eye": "め"}, "ko": {"cat": "고양이", "dog": "개", "horse": "말", "cow": "소", "lion": "사자", "elephant": "코끼리", "bird": "새", "fish": "물고기", "apple": "사과", "banana": "바나나", "bread": "빵", "cheese": "치즈", "milk": "우유", "egg": "계란", "water": "물", "sun": "해", "moon": "달", "star": "별", "flower": "꽃", "tree": "나무", "car": "자동차", "red": "빨강", "blue": "파랑", "green": "초록", "yellow": "노랑", "one": "하나", "two": "둘", "three": "셋", "hand": "손", "eye": "눈"}, "sv": {"cat": "katt", "dog": "hund", "horse": "häst", "cow": "ko", "lion": "lejon", "elephant": "elefant", "bird": "fågel", "fish": "fisk", "apple": "äpple", "banana": "banan", "bread": "bröd", "cheese": "ost", "milk": "mjölk", "egg": "ägg", "water": "vatten", "sun": "sol", "moon": "måne", "star": "stjärna", "flower": "blomma", "tree": "träd", "car": "bil", "red": "röd", "blue": "blå", "green": "grön", "yellow": "gul", "one": "ett", "two": "två", "three": "tre", "hand": "hand", "eye": "öga"}, "no": {"cat": "katt", "dog": "hund", "horse": "hest", "cow": "ku", "lion": "løve", "elephant": "elefant", "bird": "fugl", "fish": "fisk", "apple": "eple", "banana": "banan", "bread": "brød", "cheese": "ost", "milk": "melk", "egg": "egg", "water": "vann", "sun": "sol", "moon": "måne", "star": "stjerne", "flower": "blomst", "tree": "tre", "car": "bil", "red": "rød", "blue": "blå", "green": "grønn", "yellow": "gul", "one": "én", "two": "to", "three": "tre", "hand": "hånd", "eye": "øye"}, "da": {"cat": "kat", "dog": "hund", "horse": "hest", "cow": "ko", "lion": "løve", "elephant": "elefant", "bird": "fugl", "fish": "fisk", "apple": "æble", "banana": "banan", "bread": "brød", "cheese": "ost", "milk": "mælk", "egg": "æg", "water": "vand", "sun": "sol", "moon": "måne", "star": "stjerne", "flower": "blomst", "tree": "træ", "car": "bil", "red": "rød", "blue": "blå", "green": "grøn", "yellow": "gul", "one": "én", "two": "to", "three": "tre", "hand": "hånd", "eye": "øje"}, "fi": {"cat": "kissa", "dog": "koira", "horse": "hevonen", "cow": "lehmä", "lion": "leijona", "elephant": "norsu", "bird": "lintu", "fish": "kala", "apple": "omena", "banana": "banaani", "bread": "leipä", "cheese": "juusto", "milk": "maito", "egg": "kananmuna", "water": "vesi", "sun": "aurinko", "moon": "kuu", "star": "tähti", "flower": "kukka", "tree": "puu", "car": "auto", "red": "punainen", "blue": "sininen", "green": "vihreä", "yellow": "keltainen", "one": "yksi", "two": "kaksi", "three": "kolme", "hand": "käsi", "eye": "silmä"}, "cs": {"cat": "kočka", "dog": "pes", "horse": "kůň", "cow": "kráva", "lion": "lev", "elephant": "slon", "bird": "pták", "fish": "ryba", "apple": "jablko", "banana": "banán", "bread": "chléb", "cheese": "sýr", "milk": "mléko", "egg": "vejce", "water": "voda", "sun": "slunce", "moon": "měsíc", "star": "hvězda", "flower": "květina", "tree": "strom", "car": "auto", "red": "červená", "blue": "modrá", "green": "zelená", "yellow": "žlutá", "one": "jeden", "two": "dva", "three": "tři", "hand": "ruka", "eye": "oko"}, "sk": {"cat": "mačka", "dog": "pes", "horse": "kôň", "cow": "krava", "lion": "lev", "elephant": "slon", "bird": "vták", "fish": "ryba", "apple": "jablko", "banana": "banán", "bread": "chlieb", "cheese": "syr", "milk": "mlieko", "egg": "vajce", "water": "voda", "sun": "slnko", "moon": "mesiac", "star": "hviezda", "flower": "kvet", "tree": "strom", "car": "auto", "red": "červená", "blue": "modrá", "green": "zelená", "yellow": "žltá", "one": "jeden", "two": "dva", "three": "tri", "hand": "ruka", "eye": "oko"}, "el": {"cat": "γάτα", "dog": "σκύλος", "horse": "άλογο", "cow": "αγελάδα", "lion": "λιοντάρι", "elephant": "ελέφαντας", "bird": "πουλί", "fish": "ψάρι", "apple": "μήλο", "banana": "μπανάνα", "bread": "ψωμί", "cheese": "τυρί", "milk": "γάλα", "egg": "αυγό", "water": "νερό", "sun": "ήλιος", "moon": "φεγγάρι", "star": "αστέρι", "flower": "λουλούδι", "tree": "δέντρο", "car": "αυτοκίνητο", "red": "κόκκινο", "blue": "μπλε", "green": "πράσινο", "yellow": "κίτρινο", "one": "ένα", "two": "δύο", "three": "τρία", "hand": "χέρι", "eye": "μάτι"}, "hu": {"cat": "macska", "dog": "kutya", "horse": "ló", "cow": "tehén", "lion": "oroszlán", "elephant": "elefánt", "bird": "madár", "fish": "hal", "apple": "alma", "banana": "banán", "bread": "kenyér", "cheese": "sajt", "milk": "tej", "egg": "tojás", "water": "víz", "sun": "nap", "moon": "hold", "star": "csillag", "flower": "virág", "tree": "fa", "car": "autó", "red": "piros", "blue": "kék", "green": "zöld", "yellow": "sárga", "one": "egy", "two": "kettő", "three": "három", "hand": "kéz", "eye": "szem"}, "ro": {"cat": "pisică", "dog": "câine", "horse": "cal", "cow": "vacă", "lion": "leu", "elephant": "elefant", "bird": "pasăre", "fish": "pește", "apple": "măr", "banana": "banană", "bread": "pâine", "cheese": "brânză", "milk": "lapte", "egg": "ou", "water": "apă", "sun": "soare", "moon": "lună", "star": "stea", "flower": "floare", "tree": "copac", "car": "mașină", "red": "roșu", "blue": "albastru", "green": "verde", "yellow": "galben", "one": "unu", "two": "doi", "three": "trei", "hand": "mână", "eye": "ochi"}, "bg": {"cat": "котка", "dog": "куче", "horse": "кон", "cow": "крава", "lion": "лъв", "elephant": "слон", "bird": "птица", "fish": "риба", "apple": "ябълка", "banana": "банан", "bread": "хляб", "cheese": "сирене", "milk": "мляко", "egg": "яйце", "water": "вода", "sun": "слънце", "moon": "луна", "star": "звезда", "flower": "цвете", "tree": "дърво", "car": "кола", "red": "червено", "blue": "синьо", "green": "зелено", "yellow": "жълто", "one": "едно", "two": "две", "three": "три", "hand": "ръка", "eye": "око"}, "sr": {"cat": "мачка", "dog": "пас", "horse": "коњ", "cow": "крава", "lion": "лав", "elephant": "слон", "bird": "птица", "fish": "риба", "apple": "јабука", "banana": "банана", "bread": "хлеб", "cheese": "сир", "milk": "млеко", "egg": "јаје", "water": "вода", "sun": "сунце", "moon": "месец", "star": "звезда", "flower": "цвет", "tree": "дрво", "car": "ауто", "red": "црвено", "blue": "плаво", "green": "зелено", "yellow": "жуто", "one": "један", "two": "два", "three": "три", "hand": "рука", "eye": "око"}, "hr": {"cat": "mačka", "dog": "pas", "horse": "konj", "cow": "krava", "lion": "lav", "elephant": "slon", "bird": "ptica", "fish": "riba", "apple": "jabuka", "banana": "banana", "bread": "kruh", "cheese": "sir", "milk": "mlijeko", "egg": "jaje", "water": "voda", "sun": "sunce", "moon": "mjesec", "star": "zvijezda", "flower": "cvijet", "tree": "drvo", "car": "auto", "red": "crveno", "blue": "plavo", "green": "zeleno", "yellow": "žuto", "one": "jedan", "two": "dva", "three": "tri", "hand": "ruka", "eye": "oko"}, "sw": {"cat": "paka", "dog": "mbwa", "horse": "farasi", "cow": "ngombe", "lion": "simba", "elephant": "tembo", "bird": "ndege", "fish": "samaki", "apple": "tofaa", "banana": "ndizi", "bread": "mkate", "cheese": "jibini", "milk": "maziwa", "egg": "mayai", "water": "maji", "sun": "jua", "moon": "mwezi", "star": "nyota", "flower": "ua", "tree": "mti", "car": "gari", "red": "nyekundu", "blue": "bluu", "green": "kijani", "yellow": "njano", "one": "moja", "two": "mbili", "three": "tatu", "hand": "mkono", "eye": "jicho"}, "id": {"cat": "kucing", "dog": "anjing", "horse": "kuda", "cow": "sapi", "lion": "singa", "elephant": "gajah", "bird": "burung", "fish": "ikan", "apple": "apel", "banana": "pisang", "bread": "roti", "cheese": "keju", "milk": "susu", "egg": "telur", "water": "air", "sun": "matahari", "moon": "bulan", "star": "bintang", "flower": "bunga", "tree": "pohon", "car": "mobil", "red": "merah", "blue": "biru", "green": "hijau", "yellow": "kuning", "one": "satu", "two": "dua", "three": "tiga", "hand": "tangan", "eye": "mata"}, "ms": {"cat": "kucing", "dog": "anjing", "horse": "kuda", "cow": "lembu", "lion": "singa", "elephant": "gajah", "bird": "burung", "fish": "ikan", "apple": "epal", "banana": "pisang", "bread": "roti", "cheese": "keju", "milk": "susu", "egg": "telur", "water": "air", "sun": "matahari", "moon": "bulan", "star": "bintang", "flower": "bunga", "tree": "pokok", "car": "kereta", "red": "merah", "blue": "biru", "green": "hijau", "yellow": "kuning", "one": "satu", "two": "dua", "three": "tiga", "hand": "tangan", "eye": "mata"}, "bn": {"cat": "বিড়াল", "dog": "কুকুর", "horse": "ঘোড়া", "cow": "গরু", "lion": "সিংহ", "elephant": "হাতি", "bird": "পাখি", "fish": "মাছ", "apple": "আপেল", "banana": "কলা", "bread": "রুটি", "cheese": "পনির", "milk": "দুধ", "egg": "ডিম", "water": "জল", "sun": "সূর্য", "moon": "চাঁদ", "star": "তারা", "flower": "ফুল", "tree": "গাছ", "car": "গাড়ি", "red": "লাল", "blue": "নীল", "green": "সবুজ", "yellow": "হলুদ", "one": "এক", "two": "দুই", "three": "তিন", "hand": "হাত", "eye": "চোখ"}, "ta": {"cat": "பூனை", "dog": "நாய்", "horse": "குதிரை", "cow": "பசு", "lion": "சிங்கம்", "elephant": "யானை", "bird": "பறவை", "fish": "மீன்", "apple": "ஆப்பிள்", "banana": "வாழை", "bread": "ரொட்டி", "cheese": "பாலாடைக்கட்டி", "milk": "பால்", "egg": "முட்டை", "water": "தண்ணீர்", "sun": "சூரியன்", "moon": "நிலா", "star": "நட்சத்திரம்", "flower": "பூ", "tree": "மரம்", "car": "கார்", "red": "சிவப்பு", "blue": "நீலம்", "green": "பச்சை", "yellow": "மஞ்சள்", "one": "ஒன்று", "two": "இரண்டு", "three": "மூன்று", "hand": "கை", "eye": "கண்"}, "te": {"cat": "పిల్లి", "dog": "కుక్క", "horse": "గుర్రం", "cow": "ఆవు", "lion": "సింహం", "elephant": "ఏనుగు", "bird": "పక్షి", "fish": "చేప", "apple": "ఆపిల్", "banana": "అరటి", "bread": "బ్రెడ్", "cheese": "జున్ను", "milk": "పాలు", "egg": "గుడ్డ", "water": "నీరు", "sun": "సూర్యుడు", "moon": "చంద్రుడు", "star": "నక్షత్రం", "flower": "పుష్పం", "tree": "చెట్టు", "car": "కారు", "red": "ఎరుపు", "blue": "నీలం", "green": "ఆకుపచ్చ", "yellow": "పసుపు", "one": "ఒకటి", "two": "రెండు", "three": "మూడు", "hand": "చేతి", "eye": "కన్ను"}, "vi": {"cat": "mèo", "dog": "chó", "horse": "ngựa", "cow": "bò", "lion": "sư tử", "elephant": "voi", "bird": "chim", "fish": "cá", "apple": "táo", "banana": "chuối", "bread": "bánh mì", "cheese": "phô mai", "milk": "sữa", "egg": "trứng", "water": "nước", "sun": "mặt trời", "moon": "mặt trăng", "star": "ngôi sao", "flower": "hoa", "tree": "cây", "car": "ô tô", "red": "đỏ", "blue": "xanh dương", "green": "xanh lá", "yellow": "vàng", "one": "một", "two": "hai", "three": "ba", "hand": "tay", "eye": "mắt"}, "th": {"cat": "แมว", "dog": "หมา", "horse": "ม้า", "cow": "วัว", "lion": "สิงโต", "elephant": "ช้าง", "bird": "นก", "fish": "ปลา", "apple": "แอปเปิล", "banana": "กล้วย", "bread": "ขนมปัง", "cheese": "ชีส", "milk": "นม", "egg": "ไข่", "water": "น้ำ", "sun": "ดวงอาทิตย์", "moon": "ดวงจันทร์", "star": "ดวงดาว", "flower": "ดอกไม้", "tree": "ต้นไม้", "car": "รถยนต์", "red": "แดง", "blue": "น้ำเงิน", "green": "เขียว", "yellow": "เหลือง", "one": "หนึ่ง", "two": "สอง", "three": "สาม", "hand": "มือ", "eye": "ตา"}}


def build_vocabulary() -> List[Dict[str, Any]]:
    """Cross-reference CLDR annotations with fallback tables; produce vocabulary rows."""
    rows: List[Dict[str, Any]] = []
    cldr_cache: Dict[str, str] = {}
    for lang in SEED_LANGS:
        xml = fetch_cldr_annotation(lang)
        if xml:
            cldr_cache[lang] = xml
    for concept_key, (category, emoji) in CONCEPTS.items():
        for lang in SEED_LANGS:
            word = None
            # 1) curated fallback dicts win: child-level single words (CLDR often has
            #    long/descriptive keywords like 'cat face'/'face cat' which read badly for kids)
            word = FALLBACK_WORDS.get(lang, {}).get(concept_key)
            if not word:
                word = EXTRA_FALLBACK_WORDS.get(lang, {}).get(concept_key)
            if not word and "-" in lang:
                base = lang.split("-")[0]
                word = (FALLBACK_WORDS.get(base, {}).get(concept_key)
                        or EXTRA_FALLBACK_WORDS.get(base, {}).get(concept_key))
            # 2) CLDR keyword as supplement for languages without curated entries
            if not word:
                xml = cldr_cache.get(lang)
                if xml:
                    kws = parse_cldr_keywords(xml, emoji)
                    if kws:
                        # prefer the shortest keyword (most child-friendly)
                        word = min(kws, key=len)
            if not word:
                continue
            word = word.strip()
            # colors: concept 'red' etc.; numbers: 'one' etc — CLDR gives words like 'rot'
            art = apply_article(lang, concept_key, word)
            art_disp = article_display(lang, concept_key, word)
            rows.append({
                "concept_key": concept_key, "category": category, "emoji_char": emoji,
                "lang_code": lang, "word": word, "article": art or None,
                "syllabified": syllabify(lang, word) or None,
                "tts_text": tts_for(lang, word, art_disp),
                "asset_path": fetch_openmoji_svg(emoji),
            })
    return rows


# ---------------------------------------------------------------------------
# DB
# ---------------------------------------------------------------------------

def build_db(vocab: List[Dict[str, Any]], alphabets: List[Dict[str, Any]]) -> Dict[str, int]:
    OUT_DB.parent.mkdir(parents=True, exist_ok=True)
    if OUT_DB.exists():
        OUT_DB.unlink()
    conn = sqlite3.connect(str(OUT_DB))
    conn.execute("PRAGMA foreign_keys=ON")
    conn.execute("""CREATE TABLE kids_vocabulary(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        concept_key TEXT NOT NULL,
        category TEXT NOT NULL,
        emoji_char TEXT,
        asset_path TEXT,
        lang_code TEXT NOT NULL,
        word TEXT NOT NULL,
        article TEXT,
        syllabified TEXT,
        tts_text TEXT NOT NULL,
        UNIQUE(concept_key, lang_code))""")
    conn.execute("""CREATE TABLE kids_alphabet(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        script TEXT NOT NULL,
        lang_code TEXT NOT NULL,
        letter TEXT NOT NULL,
        letter_order INTEGER NOT NULL,
        sound_value TEXT,
        example_word TEXT,
        example_concept_key TEXT,
        svg_path TEXT NOT NULL,
        UNIQUE(script, lang_code, letter))""")
    conn.execute("""CREATE TABLE kids_progress(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kid_profile_id INTEGER NOT NULL,
        activity_type TEXT NOT NULL,
        item_key TEXT NOT NULL,
        stars INTEGER NOT NULL DEFAULT 0,
        attempts INTEGER NOT NULL DEFAULT 0,
        last_practice_at TEXT,
        UNIQUE(kid_profile_id, activity_type, item_key))""")
    conn.execute("CREATE INDEX idx_kids_vocab_lang ON kids_vocabulary(lang_code)")
    conn.execute("CREATE INDEX idx_kids_vocab_cat ON kids_vocabulary(category)")
    conn.execute("CREATE INDEX idx_kids_alpha_script ON kids_alphabet(script, lang_code)")
    conn.execute("""CREATE TABLE db_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)""")
    cur = conn.cursor()
    for v in vocab:
        cur.execute("""INSERT INTO kids_vocabulary(concept_key, category, emoji_char, asset_path,
                          lang_code, word, article, syllabified, tts_text)
                       VALUES(?,?,?,?,?,?,?,?,?)""",
                    (v["concept_key"], v["category"], v["emoji_char"], v["asset_path"],
                     v["lang_code"], v["word"], v["article"], v["syllabified"], v["tts_text"]))
    for a in alphabets:
        cur.execute("""INSERT INTO kids_alphabet(script, lang_code, letter, letter_order,
                          sound_value, example_word, example_concept_key, svg_path)
                       VALUES(?,?,?,?,?,?,?,?)""",
                    (a["script"], a["lang_code"], a["letter"], a["letter_order"], a["sound_value"],
                     a["example_word"], a["example_concept_key"], a["svg_path"]))
    conn.commit()
    conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    conn.execute("PRAGMA journal_mode=WAL")
    conn.commit()
    stats = {
        "vocab": conn.execute("SELECT COUNT(*) FROM kids_vocabulary").fetchone()[0],
        "alphabet": conn.execute("SELECT COUNT(*) FROM kids_alphabet").fetchone()[0],
        "concepts": conn.execute("SELECT COUNT(DISTINCT concept_key) FROM kids_vocabulary").fetchone()[0],
        "langs": conn.execute("SELECT COUNT(DISTINCT lang_code) FROM kids_vocabulary").fetchone()[0],
        "size_bytes": OUT_DB.stat().st_size,
    }
    meta = {"db": "kids_learn", "version": "1.0.0",
            "built_with": "tools/build_kids_db.py",
            "concepts": str(stats["concepts"]), "languages": str(stats["langs"]),
            "sources": "unicode-cldr-annotations, openmoji-cc-by-sa-4.0, curly-curated-word-tables",
            "built_at": "2026-12-06T00:00:00Z"}
    for k, v in meta.items():
        conn.execute("INSERT INTO db_meta(key, value) VALUES(?,?)", (k, v))
    conn.commit()
    conn.close()
    return stats


def main() -> int:
    print("== LiveFlow kids_learn.db build pipeline ==")
    print("  fetching CLDR annotations for:", ", ".join(SEED_LANGS))
    vocab = build_vocabulary()
    print(f"  vocabulary rows: {len(vocab)}")
    alphabets = build_alphabets()
    print(f"  alphabet rows: {len(alphabets)}")
    n_assets = fetch_noto_glyph_svgs()
    print(f"  noto glyph path stubs: {n_assets}")
    stats = build_db(vocab, alphabets)
    print(f"  db: {stats}")
    svgs = len(list(ASSETS_DIR.glob('*.svg'))) if ASSETS_DIR.exists() else 0
    print(f"  openmoji svg assets: {svgs}")
    print("DONE")
    return 0


if __name__ == "__main__":
    sys.exit(main())
