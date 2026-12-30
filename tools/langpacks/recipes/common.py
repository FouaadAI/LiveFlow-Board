"""Shared helpers for the LiveFlow recipe language-pack pipeline (Phase 3).

Contract (architecture doc liveflow-sprachpacks-architektur.md §5):
- Structural fields (amount, timer_sec, optional, step numbers) NEVER reach
  a translation engine; they are copied verbatim from source to target.
- Free text (title, ingredient name, step text) is protected by numbered
  placeholders ⟦n⟧ for every number/measure/time/temperature span before
  translation; after translation the placeholder multiset of the target
  must equal the source exactly, then original spans are restored verbatim.
- `unit` is handled only through a closed dictionary (units.json) built
  from the corpus; an unknown unit is a hard error, never a guess.
"""
import hashlib, html, json, os, re, tempfile

SHARD_SIZE = 2500

# --- placeholder protection -------------------------------------------------
_FRAC = "½¼¾⅓⅔⅛⅜⅝⅞"
_NUM = r"(?:\d{1,3}(?:[.,\s]\d{3})+(?:[.,]\d+)?|\d+[.,]\d+|\d+/\d+|\d+)"
_UNITWORDS = (r"(?:°\s?[CF]|degrees?\s*(?:Celsius|Fahrenheit|C|F)|"
              r"kg|g|mg|ml|l|cl|tbsp|tsp|tablespoons?|teaspoons?|cups?|"
              r"minutes?|mins?|hours?|hrs?|seconds?|secs?|"
              r"cm|mm|inches|inch|oz|lbs?|pounds?|%|percent|"
              r"EL|TL|Gramm|Kilo(?:gramm)?|Milliliter|Liter|Minuten|Stunden|Sekunden)")
_SPAN_RE = re.compile(
    rf"(?:{_NUM}\s*[-–—]\s*{_NUM}(?:\s*{_UNITWORDS})?"          # range 2-3 / 2-3 tbsp
    rf"|{_NUM}\s*{_UNITWORDS}"                                  # measure/time/temp 200 g, 5 min, 180 °C
    rf"|{_NUM}"                                                 # bare number
    rf"|[{_FRAC}](?:\s*{_UNITWORDS})?)"                         # unicode fraction
)
PH_RE = re.compile(r"⟦(\d+)⟧")

def protect(text):
    """Return (protected_text, spans). spans[i] is restored for ⟦i+1⟧."""
    spans = []
    def repl(m):
        spans.append(m.group(0))
        return f"⟦{len(spans)}⟧"
    return _SPAN_RE.sub(repl, text or ""), spans

def placeholders(text):
    return PH_RE.findall(text or "")

def validate_placeholders(src_protected, tgt_protected):
    """Exact multiset equality: every ID exactly as often as in source."""
    from collections import Counter
    return Counter(placeholders(src_protected)) == Counter(placeholders(tgt_protected))

def restore(text, spans):
    def repl(m):
        i = int(m.group(1)) - 1
        return spans[i] if 0 <= i < len(spans) else m.group(0)
    return PH_RE.sub(repl, text or "")

# --- canonicalisation -------------------------------------------------------
def unescape(obj):
    if isinstance(obj, str):
        return html.unescape(obj)
    if isinstance(obj, list):
        return [unescape(x) for x in obj]
    if isinstance(obj, dict):
        return {k: unescape(v) for k, v in obj.items()}
    return obj

def recipe_from_row(row):
    """row: sqlite3.Row/dict with the recipes-table columns. Returns the
    canonical recipe dict (HTML entities unescaped, JSON fields parsed)."""
    r = dict(row)
    for f in ("ingredients_json", "steps_json", "nutrition_json"):
        r[f[:-5]] = json.loads(r.pop(f)) if r.get(f) else None
    return unescape(r)

def canonical_json(recipe):
    return json.dumps(recipe, ensure_ascii=False, sort_keys=True, separators=(",", ":"))

def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()

def atomic_write(path, data_bytes):
    d = os.path.dirname(os.path.abspath(path))
    os.makedirs(d, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=d, prefix=".tmp-")
    with os.fdopen(fd, "wb") as f:
        f.write(data_bytes)
    os.replace(tmp, path)

def atomic_write_json(path, obj):
    atomic_write(path, (json.dumps(obj, ensure_ascii=False, indent=1, sort_keys=True) + "\n").encode("utf-8"))

def free_text_segments(recipe):
    """Yield (kind, index, text) for every translatable free-text field."""
    yield ("title", None, recipe.get("title") or "")
    if recipe.get("summary"):
        yield ("summary", None, recipe["summary"])
    for i, ing in enumerate(recipe.get("ingredients") or []):
        yield ("ingredient_name", i, ing.get("name") or "")
    for i, st in enumerate(recipe.get("steps") or []):
        yield ("step_text", i, st.get("text") or "")
