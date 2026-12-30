"""(c1) Pluggable translation-engine adapters for translate_shard.py.

Engine interface: an object with
    name: str
    route: str                      # e.g. "direct" or "pivot:en"
    translate(text, src, tgt) -> str
    translate_units(mapping_texts, src, tgt) -> list[str]  (optional)

Adapters:
- ArgosEngine: Argos Translate (CTranslate2, offline after package
  download from argos-net). Direct pair if installed, else pivot via en.
  Packages are installed into the venv's argos data dir by
  `argospm` / argostranslate.package.
- NullEngine: identity passthrough. FOR PIPELINE TESTS ONLY — output is
  marked engine=null and must never be packed as a real translation.
- CommandEngine: shells out to an external command receiving JSONL
  {text,src,tgt} on stdin and returning JSONL {text} — the integration
  point for a future local LLM / hosted MT service (Fouaad's own
  infrastructure, decided later). No engine in this file invents
  translations: every adapter delegates to a real MT model/process.
"""
import json, subprocess

class NullEngine:
    name = "null"; route = "direct"
    def translate(self, text, src, tgt):
        return text

class CommandEngine:
    def __init__(self, cmd, name="command"):
        self.cmd = cmd; self.name = name; self.route = "direct"
    def translate(self, text, src, tgt):
        p = subprocess.run(self.cmd, input=json.dumps({"text": text, "src": src, "tgt": tgt}) + "\n",
                           capture_output=True, text=True, timeout=300)
        if p.returncode != 0:
            raise RuntimeError(f"command engine failed: {p.stderr[:200]}")
        return json.loads(p.stdout.strip().splitlines()[-1])["text"]

class ArgosEngine:
    name = "argos"; route = "direct"
    def __init__(self):
        import argostranslate.package, argostranslate.translate  # noqa
        import argostranslate.settings as _settings
        # MiniSBD sentence splitting: stanza would download its resources
        # index from GitHub on first use (fragile through proxies and not
        # needed -- pipeline segments are single sentences / short texts).
        _settings.chunk_type = _settings.ChunkType.MINISBD
        self._pkg = argostranslate.package
        self._tr = argostranslate.translate
    def _installed(self):
        return {(p.from_code, p.to_code) for p in self._pkg.get_installed_packages()}
    def ensure_package(self, src, tgt):
        """Install src->tgt (or src->en + en->tgt pivot) from argos-net."""
        have = self._installed()
        if (src, tgt) in have:
            self.route = "direct"; return "direct"
        if src != "en" and tgt != "en" and (src, "en") in have and ("en", tgt) in have:
            self.route = "pivot:en"; return self.route
        avail = self._pkg.get_available_packages()
        def find(f, t):
            return next((p for p in avail if p.from_code == f and p.to_code == t), None)
        need = []
        if (src, tgt) in have or find(src, tgt):
            if (src, tgt) not in have: need.append(find(src, tgt))
            route = "direct"
        else:
            for pair in ((src, "en"), ("en", tgt)):
                if pair not in have:
                    p = find(*pair)
                    if p is None: raise RuntimeError(f"no argos package {pair[0]}->{pair[1]}")
                    need.append(p)
            route = "pivot:en"
        for p in need:
            path = p.download()
            self._pkg.install_from_path(path)
        self.route = route
        return route
    def translate(self, text, src, tgt):
        if not text.strip():
            return text
        # The underlying CTranslate2 model is deterministic: memoise so
        # pipeline retries of an identical segment are free (the retry /
        # quarantine logic in translate_shard is unaffected).
        cache = getattr(self, "_cache", None)
        if cache is None:
            cache = self._cache = {}
        key = (text, src, tgt)
        if key not in cache:
            cache[key] = self._tr.translate(text, src, tgt)
        return cache[key]

def make_engine(name, **kw):
    if name == "argos": return ArgosEngine()
    if name == "null": return NullEngine()
    if name == "command": return CommandEngine(kw["cmd"])
    raise ValueError(f"unknown engine {name}")
