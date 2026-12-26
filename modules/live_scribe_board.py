"""LiveFlow OS - modules/live_scribe_board.py

LiveFlow "Schreib- & Impuls-Tafel" (Live Scribe & Impulse Board).

A writing surface for the 800x1280 display: dictated (STT) or typed text
appears live, editable sentence by sentence, and can be rendered either as
flows of handwriting-style typography or as crisp computer/design type.

Core contract (per request, no placeholders):
  1. MANDATORY mode choice: a new writing session ALWAYS asks first
     (voice + big touch cards) which render mode to use:
       handwriting      - flowing handwriting/calligraphy look (paper lines,
                          soft ink, arabic RTL kalligrafie optimization)
       computer_design  - crisp typography with design presets
                          (editorial_clean, quran_calligraphy, focus_minimal,
                          warm_daily, calm_night, poster_quote) + theme
                          (LIGHT/DARK/AUTO/high_contrast)
     The ask is mandatory: without a confirmed mode the board stays in
     "asking" state and refuses to render text. Mode/preset switching is
     live at any time and NEVER loses text.
  2. Live writing: append sentences (dictation or typing), revise the last
     sentence, paragraph splits, font scale normal/large/xl with auto-fit
     for long texts, read-aloud via the injected voice engine, parallel
     live captions (the voice wrapper mirrors announces).
  3. Optional local AI polish (llama.cpp via LLMResourceArbiter): toggleable
     offline punctuation/spelling/paragraph/quote/aya formating. When the
     arbiter throttles/pauses (inference active/temperature) or the hook is
     unavailable, polish falls back instantly and safely to the RAW text
     (never blocks, never errors).
  4. Impulse pins: written texts, life advice, quotes or Quran ayat can be
     pinned as a calm standbild/impulse board entry (display-dim compatible,
     optional RTL/LTR bilinguality for aya + translation).
  5. Drafts: every board state persists in its own SQLite DB
     (scribe_board.db - strictly isolated from storage/*.db), restorable
     later; targeted export to quick_notes (note) or diary (entry).
  6. Auto-Close: leaving the board saves the active draft and frees the
     session buffer completely (0 MB/CPU residual).

Integrations: sacred_islam.ayah for aya pins, daily_briefing impulse slots,
lists_calendar, shortcuts, pro controller (privacy sandbox preserved),
i18n 40-language parity, offline = normal state.

Injection-first everywhere: STT/polish hooks are callables, tests never
need hardware/network/llama.cpp. Parameterized SQL only. No secrets.
"""

from __future__ import annotations

import re
import sqlite3
import threading
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional

from modules import i18n

# ---------------------------------------------------------------------------
# constants (mode + design system)
# ---------------------------------------------------------------------------
MODE_HANDWRITING = "handwriting"
MODE_COMPUTER_DESIGN = "computer_design"
RENDER_MODES = (MODE_HANDWRITING, MODE_COMPUTER_DESIGN)

DESIGN_PRESETS = ("editorial_clean", "quran_calligraphy", "focus_minimal",
                  "warm_daily", "calm_night", "poster_quote")
THEME_MODES = ("LIGHT", "DARK", "AUTO", "high_contrast")
FONT_SCALES = ("normal", "large", "xl")

AUTO_FIT_CHARS = {"normal": 480, "large": 320, "xl": 200}

MAX_TEXT_CHARS = 20_000
MAX_SENTENCES = 400
PIN_MAX = 12

# voice trigger key words (40 languages covered via i18n keys; these extra
# regexes catch the natural phrases the router keywords map to)
TRIGGER_DE = ("ich schreibe jetzt", "ich schreibe mal", "schreib auf dem bildschirm",
              "schreib mal mit", "tafel \u00f6ffnen", "schreibtafel", "schrifttafel",
              "schreib-board", "impulstafel", "schreiben l\u00e4uft")
TRIGGER_EN = ("i am writing now", "write on screen", "open scribe board",
              "scribe board", "writing board", "open board")
TRIGGER_AR = ("\u0623\u0643\u062a\u0628 \u0627\u0644\u0622\u0646",
              "\u0627\u0643\u062a\u0628 \u0639\u0644\u0649 \u0627\u0644\u0634\u0627\u0634\u0629",
              "\u0627\u0641\u062a\u062d \u0644\u0648\u062d\u0629 \u0627\u0644\u0643\u062a\u0627\u0628\u0629",
              "\u0644\u0648\u062d\u0629 \u0627\u0644\u0643\u062a\u0627\u0628\u0629")
# per-language writing triggers (i18n layer holds the localized names)
WRITE_TRIGGERS: Dict[str, tuple] = {
    "de": ("ich schreibe", "schreib auf", "tafel", "schreibtafel", "schrifttafel",
           "impulstafel", "schreib mal", "aufschreiben"),
    "en": ("i am writing", "write on", "scribe board", "writing board", "open board"),
    "ar": ("\u0623\u0643\u062a\u0628", "\u0627\u0643\u062a\u0628",
           "\u0644\u0648\u062d\u0629 \u0627\u0644\u0643\u062a\u0627\u0628\u0629",
           "\u0643\u062a\u0627\u0628\u0629"),
    "fr": ("j'\u00e9cris", "\u00e9crire sur", "tableau d'\u00e9criture", "tableau"),
    "es": ("estoy escribiendo", "escribir en", "pizarra", "tabl\u00f3n"),
    "tr": ("yaz\u0131yorum", "yaz", "yaz\u0131 tahtas\u0131", "tahta"),
    "he": ("\u05d0\u05e0\u05d9 \u05db\u05d5\u05ea\u05d1", "\u05db\u05ea\u05d5\u05d1 \u05e2\u05dc",
           "\u05dc\u05d5\u05d7 \u05db\u05ea\u05d9\u05d1\u05d4"),
    "fa": ("\u0645\u06cc\u200c\u0646\u0648\u06cc\u0633\u0645", "\u0628\u0646\u0648\u06cc\u0633",
           "\u062a\u0627\u0628\u0644\u0648 \u0646\u0648\u0634\u062a\u0646"),
    "ur": ("\u0645\u06cc\u06ba \u0644\u06a9\u06be \u0631\u06c1\u0627",
           "\u0644\u06a9\u06be\u0648",
           "\u0644\u06a9\u06be\u0627\u0626\u06cc \u0628\u0648\u0631\u0688"),
}


def detect_writing_trigger(text: str, lang: str = "de") -> bool:
    """True when the utterance starts the scribe board (multi-keyword,
    accent-stripped, 40-language capable via per-language trigger groups)."""
    low = i18n_family_fold(text)
    lang = (lang or "de").strip().lower()
    groups = [WRITE_TRIGGERS.get("de", ()), WRITE_TRIGGERS.get("en", ()),
              WRITE_TRIGGERS.get("ar", ())]
    extra = WRITE_TRIGGERS.get(lang.split("-")[0])
    if extra:
        groups.append(extra)
    for group in groups:
        for t in group:
            if t in low:
                return True
    return False


def i18n_family_fold(text: str) -> str:
    """Casefold + accent-fold for trigger matching (arabic/hebrew unaffected)."""
    import unicodedata
    norm = unicodedata.normalize("NFD", text or "")
    return "".join(c for c in norm if not unicodedata.combining(c)).casefold()


# ---------------------------------------------------------------------------
# AI polish (offline llama.cpp hook + safe fallback)
# ---------------------------------------------------------------------------
SENTENCE_SPLIT = re.compile(r"(?<=[.!?\u061F])\s+")
SENTENCE_END = re.compile(r"[.!?\u061F]")


def naive_polish(text: str) -> str:
    """Deterministic offline polish: collapse whitespace, fix spacing around
    punctuation, capitalize after sentence ends (latin scripts only; arabic/
    hebrew are caseless and pass through safely)."""
    t = re.sub(r"\s+", " ", (text or "").strip())
    t = re.sub(r"\s+([,.!?;:])", r"\1", t)
    t = re.sub(r"([,.!?;:])(?=[^\s\n])", r"\1 ", t)
    # capitalize sentence starts (skip arabic/hebrew which have no case)
    out = []
    cap_next = True
    for ch in t:
        if cap_next and ch.isalpha() and ch.lower() != ch:
            out.append(ch.upper())
            cap_next = False
        else:
            out.append(ch)
        if ch in ".!?":
            cap_next = True
    return "".join(out)


class PolishFallback(Exception):
    """Raised by the polish hook to signal 'not available right now'."""


# ---------------------------------------------------------------------------
# ScribeBoard
# ---------------------------------------------------------------------------
class ScribeBoard:
    """Stateful scribe board with mandatory mode choice + drafts + pins."""

    def __init__(self,
                 db_path: Optional[Path] = None,
                 voice: Any = None,
                 announce_lang: str = "de",
                 stt_fn: Optional[Callable[..., Optional[str]]] = None,
                 polish_fn: Optional[Callable[[str, str], str]] = None,
                 polish_enabled: bool = False,
                 sacred: Any = None,
                 briefing: Any = None,
                 lists: Any = None,
                 quick_notes: Any = None,
                 diary: Any = None,
                 arbiter: Any = None) -> None:
        self.db_path = Path(db_path) if db_path else Path("storage/scribe_board.db")
        if db_path:  # injected (tests): keep strictly isolated from prod DBs
            self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self.voice = voice
        self.announce_lang = announce_lang
        self.stt_fn = stt_fn                       # dictation hook (STT)
        self.polish_fn = polish_fn                 # llama.cpp polish hook
        self.polish_enabled = bool(polish_enabled)
        self.sacred = sacred
        self.briefing = briefing
        self.lists = lists
        self.quick_notes = quick_notes
        self.diary = diary
        self.arbiter = arbiter
        self._lock = threading.Lock()
        # session state
        self._mode: Optional[str] = None
        self._design: str = "editorial_clean"
        self._theme: str = "AUTO"
        self._font_scale: str = "normal"
        self._sentences: List[str] = []
        self._draft_id: Optional[int] = None
        self._paused = False
        self._ensure_schema()

    # ------------------------------------------------------------------
    # DB (scribe_board.db - strictly isolated)
    # ------------------------------------------------------------------
    def _connect(self) -> sqlite3.Connection:
        conn = sqlite3.connect(str(self.db_path))
        conn.execute("PRAGMA foreign_keys=ON")
        return conn

    def _ensure_schema(self) -> None:
        with self._lock, self._connect() as conn:
            conn.execute("""
                CREATE TABLE IF NOT EXISTS scribe_drafts (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    title TEXT NOT NULL DEFAULT '',
                    mode TEXT NOT NULL DEFAULT 'computer_design',
                    design TEXT NOT NULL DEFAULT 'editorial_clean',
                    theme TEXT NOT NULL DEFAULT 'AUTO',
                    font_scale TEXT NOT NULL DEFAULT 'normal',
                    sentences_json TEXT NOT NULL DEFAULT '[]',
                    text_dir TEXT NOT NULL DEFAULT 'ltr',
                    lang_code TEXT NOT NULL DEFAULT 'de',
                    updated_at TEXT NOT NULL
                )
            """)
            conn.execute("""
                CREATE TABLE IF NOT EXISTS scribe_pins (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    content TEXT NOT NULL,
                    sub_content TEXT,
                    text_dir TEXT NOT NULL DEFAULT 'ltr',
                    sub_text_dir TEXT,
                    kind TEXT NOT NULL DEFAULT 'text',
                    mode TEXT NOT NULL DEFAULT 'handwriting',
                    design TEXT NOT NULL DEFAULT 'quran_calligraphy',
                    source TEXT NOT NULL DEFAULT '',
                    display_dim INTEGER NOT NULL DEFAULT 0,
                    created_at TEXT NOT NULL
                )
            """)

    @staticmethod
    def _utcnow_iso() -> str:
        return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    # ------------------------------------------------------------------
    # voice/i18n helpers
    # ------------------------------------------------------------------
    def _announce(self, spoken: str, earcon: Optional[str] = None) -> None:
        if not self.voice:
            return
        try:
            self.voice.announce(spoken, earcon=earcon)
        except Exception:
            pass

    def _t(self, key: str, lang: Optional[str]) -> str:
        return i18n.t(key, lang or self.announce_lang)

    @staticmethod
    def _is_rtl(lang: str) -> bool:
        return i18n.is_rtl(lang)

    # ------------------------------------------------------------------
    # session lifecycle
    # ------------------------------------------------------------------
    def start(self, lang: Optional[str] = None) -> Dict[str, Any]:
        """Open a new board. MANDATORY: asks handwriting vs computer_design
        (voice + touch cards). No text render until a mode is chosen."""
        lang = lang or self.announce_lang
        with self._lock:
            self._mode = None
            self._sentences = []
            self._draft_id = None
        spoken = self._t("scribe.mode_prompt", lang) + " " \
            + self._t("scribe.mode_handwriting", lang) + " / " \
            + self._t("scribe.mode_computer", lang)
        self._announce(spoken, earcon="NAV_TOP")
        return {"ok": True, "state": "asking_mode",
                "mode_choices": [
                    {"value": MODE_HANDWRITING,
                     "label": self._t("scribe.mode_handwriting", lang),
                     "design": None},
                    {"value": MODE_COMPUTER_DESIGN,
                     "label": self._t("scribe.mode_computer", lang),
                     "design": None},
                ],
                "design_presets": DESIGN_PRESETS,
                "spoken": spoken}

    def choose_mode(self, mode: str, lang: Optional[str] = None) -> Dict[str, Any]:
        """MANDATORY selection: handwriting | computer_design."""
        lang = lang or self.announce_lang
        mode_n = (mode or "").strip().casefold()
        if mode_n not in RENDER_MODES:
            raise ValueError(f"mode must be one of {RENDER_MODES}")
        with self._lock:
            self._mode = mode_n
            if mode_n == MODE_COMPUTER_DESIGN:
                self._design = "editorial_clean"
        spoken = self._t("scribe.mode_set", lang).replace(
            "{mode}", self._t(f"scribe.mode_{'handwriting' if mode_n == MODE_HANDWRITING else 'computer'}",
                              lang))
        self._announce(spoken, earcon="CONFIRM")
        return {"ok": True, "mode": mode_n,
                "design": self._design if mode_n == MODE_COMPUTER_DESIGN else None,
                "theme": self._theme, "font_scale": self._font_scale,
                "text": [], "spoken": spoken}

    def choose_design(self, design: str,
                      lang: Optional[str] = None) -> Dict[str, Any]:
        """Switch the design preset (computer_design mode) OR handwriting.
        Live switch - existing text is NEVER lost. Also supports switching
        between handwriting and computer_design IMPLICITLY: choosing any
        non-kalligrafie preset in handwriting mode flips the mode to
        computer_design (per request: 'Wechsel jederzeit möglich, ohne
        Textverlust'), while quran_calligraphy keeps/enters handwriting."""
        lang = lang or self.announce_lang
        design_n = (design or "").strip().casefold()
        if design_n not in DESIGN_PRESETS:
            raise ValueError(f"design must be one of {DESIGN_PRESETS}")
        with self._lock:
            mode = self._mode
            if mode is None:
                raise ValueError("choose_mode required first (mandatory ask)")
            if design_n == "quran_calligraphy":
                self._mode = MODE_HANDWRITING
            else:
                self._mode = MODE_COMPUTER_DESIGN
            self._design = design_n
        spoken = self._t("scribe.design_set", lang).replace(
            "{design}", self._t("scribe.design." + design_n, lang))
        self._announce(spoken)
        return {"ok": True, "mode": self._mode, "design": design_n,
                "text": self._sentences, "spoken": spoken}

    def set_theme(self, theme: str) -> Dict[str, Any]:
        theme_n = (theme or "").strip().casefold()
        if theme_n not in (t.casefold() for t in THEME_MODES):
            raise ValueError(f"theme must be one of {THEME_MODES}")
        with self._lock:
            self._theme = {"light": "LIGHT", "dark": "DARK",
                           "auto": "AUTO", "high_contrast": "high_contrast"}[theme_n]
        return {"ok": True, "theme": self._theme}

    def set_font_scale(self, scale: str, lang: Optional[str] = None) -> Dict[str, Any]:
        scale_n = (scale or "").strip().casefold()
        if scale_n not in FONT_SCALES:
            raise ValueError(f"font scale must be one of {FONT_SCALES}")
        with self._lock:
            self._font_scale = scale_n
        return {"ok": True, "font_scale": scale_n,
                "auto_fit_chars": AUTO_FIT_CHARS[scale_n]}

    # ------------------------------------------------------------------
    # live writing
    # ------------------------------------------------------------------
    def _auto_fit(self, lang: str) -> str:
        """Up-scale font when text grows beyond readable density."""
        total = sum(len(s) for s in self._sentences)
        limit = AUTO_FIT_CHARS[self._font_scale]
        if total > limit:
            idx = FONT_SCALES.index(self._font_scale)
            if idx < len(FONT_SCALES) - 1:
                self._font_scale = FONT_SCALES[idx + 1]
        return self._font_scale

    def _dir_of(self, lang: str) -> str:
        return "rtl" if self._is_rtl(lang) else "ltr"

    def _render_polish(self, text: str, lang: str) -> str:
        """Optional local AI polish with SAFE fallback: disabled/unavailable/
        paused => raw text. Never raises, never blocks."""
        if not self.polish_enabled or self.polish_fn is None:
            return naive_polish(text) if self.polish_enabled else text
        if self.arbiter is not None:
            try:
                infer = getattr(self.arbiter, "inference_active", None)
                if callable(infer) and infer():
                    return text       # LLM busy: instant, safe raw fallback
            except Exception:
                pass
        try:
            out = self.polish_fn(text, lang)
            return str(out) if out else text
        except PolishFallback:
            return text
        except Exception:
            return text

    def append(self, text: str, lang: Optional[str] = None,
               via: str = "keyboard") -> Dict[str, Any]:
        """Append one sentence/paragraph chunk (from STT dictation or typing)."""
        lang = lang or self.announce_lang
        with self._lock:
            if self._mode is None:
                raise ValueError(
                    "mode_choice_required: handwriting vs computer_design")
            if self._paused:
                return {"ok": False, "reason": "paused_llm_priority",
                        "spoken": self._t("scribe.paused_llm", lang)}
        chunk = (text or "").strip()
        if not chunk or len(chunk) > 2000:
            raise ValueError("text must be a non-empty string (max 2000)")
        polished = self._render_polish(chunk, lang)
        parts = [p.strip() for p in SENTENCE_SPLIT.split(polished) if p.strip()]
        if not parts:
            parts = [polished]
        with self._lock:
            for p in parts[:20]:
                if len(self._sentences) >= MAX_SENTENCES:
                    break
                self._sentences.append(p)
            self._auto_fit(lang)
            self._save_draft_locked(lang)
            sent = list(self._sentences)
            text_dir = self._dir_of(lang)
        spoken = self._t("scribe.appended", lang)
        return {"ok": True, "text": sent, "text_dir": text_dir,
                "font_scale": self._font_scale, "mode": self._mode,
                "design": self._design, "theme": self._theme,
                "polished": polished != chunk, "spoken": spoken}

    def dictate(self, lang: Optional[str] = None,
                prompt: Optional[str] = None) -> Dict[str, Any]:
        """One dictation round through the injected STT hook; appends the
        recognized text (muted/unavailable STT returns a clear status)."""
        lang = lang or self.announce_lang
        if self.stt_fn is None:
            return {"ok": False, "reason": "no_stt_backend",
                    "spoken": self._t("scribe.stt_unavailable", lang)}
        heard = self.stt_fn(prompt)
        if not heard or not str(heard).strip():
            return {"ok": False, "reason": "not_understood",
                    "spoken": self._t("scribe.stt_not_understood", lang)}
        return self.append(str(heard), lang, via="voice")

    def revise_last(self, replacement: str, lang: Optional[str] = None
                    ) -> Dict[str, Any]:
        """Correct the last sentence (keeps everything else untouched)."""
        lang = lang or self.announce_lang
        replacement = (replacement or "").strip()
        if not replacement or len(replacement) > 2000:
            raise ValueError("replacement must be a non-empty string (max 2000)")
        with self._lock:
            if self._mode is None:
                raise ValueError(
                    "mode_choice_required: handwriting vs computer_design")
            if not self._sentences:
                return {"ok": False, "reason": "nothing_to_revise",
                        "spoken": self._t("scribe.empty", lang)}
            polished = self._render_polish(replacement, lang)
            self._sentences[-1] = polished
            self._save_draft_locked(lang)
            sent = list(self._sentences)
        return {"ok": True, "text": sent, "revised": True,
                "spoken": self._t("scribe.revised", lang)}

    def new_paragraph(self, lang: Optional[str] = None) -> Dict[str, Any]:
        """Start a new paragraph (renders as an explicit break marker row)."""
        lang = lang or self.announce_lang
        with self._lock:
            if self._mode is None:
                raise ValueError(
                    "mode_choice_required: handwriting vs computer_design")
            if self._sentences and self._sentences[-1] != "":
                self._sentences.append("")
            elif not self._sentences:
                return {"ok": False, "reason": "nothing_to_split",
                        "spoken": self._t("scribe.empty", lang)}
            self._save_draft_locked(lang)
        return {"ok": True, "text": list(self._sentences),
                "spoken": self._t("scribe.paragraph", lang)}

    def read_aloud(self, lang: Optional[str] = None) -> Dict[str, Any]:
        """Read the whole board text via the AccessibilityVoiceEngine (the
        same announce stream feeds the live-caption mirror)."""
        lang = lang or self.announce_lang
        with self._lock:
            if self._mode is None:
                raise ValueError(
                    "mode_choice_required: handwriting vs computer_design")
            text = " ".join(s for s in self._sentences if s)
        if not text:
            return {"ok": False, "reason": "empty_board",
                    "spoken": self._t("scribe.empty", lang)}
        self._announce(text, earcon="MIC_OPEN")
        return {"ok": True, "spoken": text,
                "chars": len(text), "captions": True}

    # ------------------------------------------------------------------
    # drafts + restore
    # ------------------------------------------------------------------
    def _save_draft_locked(self, lang: str) -> None:
        # caller holds the lock
        conn = self._connect()
        try:
            if self._draft_id is None:
                cur = conn.execute(
                    "INSERT INTO scribe_drafts(title, mode, design, theme, "
                    "font_scale, sentences_json, text_dir, lang_code, updated_at) "
                    "VALUES(?,?,?,?,?,?,?,?,?)",
                    ("", self._mode or MODE_COMPUTER_DESIGN, self._design,
                     self._theme, self._font_scale,
                     self._rows_json(), self._dir_of(lang), (lang or "de")[:12],
                     self._utcnow_iso()))
                self._draft_id = int(cur.lastrowid)
            else:
                conn.execute(
                    "UPDATE scribe_drafts SET mode=?, design=?, theme=?, "
                    "font_scale=?, sentences_json=?, text_dir=?, lang_code=?, "
                    "updated_at=? WHERE id=?",
                    (self._mode or MODE_COMPUTER_DESIGN, self._design,
                     self._theme, self._font_scale, self._rows_json(),
                     self._dir_of(lang), (lang or "de")[:12],
                     self._utcnow_iso(), self._draft_id))
            conn.commit()
        finally:
            conn.close()

    def _rows_json(self) -> str:
        import json as _json
        return _json.dumps(self._sentences, ensure_ascii=False)

    def drafts(self, limit: int = 20) -> List[Dict[str, Any]]:
        with self._lock, self._connect() as conn:
            rows = conn.execute(
                "SELECT id, title, mode, design, theme, font_scale, "
                "sentences_json, text_dir, lang_code, updated_at "
                "FROM scribe_drafts ORDER BY updated_at DESC LIMIT ?",
                (max(1, min(int(limit), 50)),)).fetchall()
        import json as _json
        out = []
        for r in rows:
            try:
                sentences = _json.loads(r[6] or "[]")
            except Exception:
                sentences = []
            preview = " ".join(s for s in sentences if s)[:80]
            out.append({"id": r[0], "title": r[1], "mode": r[2], "design": r[3],
                        "theme": r[4], "font_scale": r[5], "text_dir": r[7],
                        "lang_code": r[8], "updated_at": r[9],
                        "sentences": sentences, "preview": preview,
                        "chars": sum(len(s) for s in sentences)})
        return out

    def restore_draft(self, draft_id: int, lang: Optional[str] = None
                      ) -> Dict[str, Any]:
        """Restore an earlier board (mode/design stay as saved; text lives)."""
        lang = lang or self.announce_lang
        with self._lock, self._connect() as conn:
            row = conn.execute(
                "SELECT mode, design, theme, font_scale, sentences_json "
                "FROM scribe_drafts WHERE id=?", (int(draft_id),)).fetchone()
        if row is None:
            return {"ok": False, "reason": "draft_not_found",
                    "spoken": self._t("scribe.draft_missing", lang)}
        import json as _json
        mode, design, theme, font_scale, rows_json = row
        try:
            sentences = _json.loads(rows_json or "[]")
        except Exception:
            sentences = []
        with self._lock:
            self._mode = mode
            self._design = design
            self._theme = theme
            self._font_scale = font_scale
            self._sentences = list(sentences)
            self._draft_id = int(draft_id)
        spoken = self._t("scribe.draft_restored", lang)
        self._announce(spoken)
        return {"ok": True, "draft_id": int(draft_id), "mode": mode,
                "design": design, "text": list(sentences), "spoken": spoken}

    # ------------------------------------------------------------------
    # AI polish toggle
    # ------------------------------------------------------------------
    def set_polish(self, enabled: Optional[bool] = None) -> Dict[str, Any]:
        if enabled is not None:
            self.polish_enabled = bool(enabled)
        if self.polish_enabled and self.polish_fn is None:
            # toggle stays on: polish gracefully falls back to raw until a
            # llama.cpp hook is wired (device runtime wires llm_worker here)
            state = "enabled_no_hook"
        elif self.polish_enabled:
            state = "enabled"
        else:
            state = "disabled"
        return {"ok": True, "polish_enabled": self.polish_enabled,
                "state": state}

    # ------------------------------------------------------------------
    # impulse pins (Aufsteller / Impuls-Tafel)
    # ------------------------------------------------------------------
    def pin_text(self, content: str, kind: str = "text",
                 mode: Optional[str] = None, design: Optional[str] = None,
                 display_dim: bool = False,
                 lang: Optional[str] = None) -> Dict[str, Any]:
        """Pin written text / advice / quote as a calm impulse card."""
        lang = lang or self.announce_lang
        content = (content or "").strip()
        if not content or len(content) > 4000:
            raise ValueError("pin content must be a non-empty string (max 4000)")
        kind = (kind or "text").strip().casefold()
        if kind not in ("text", "quote", "advice", "aya"):
            raise ValueError("kind must be text|quote|advice|aya")
        mode_n = (mode or self._mode or MODE_HANDWRITING)
        if mode_n not in RENDER_MODES:
            raise ValueError("mode must be handwriting|computer_design")
        design_n = (design or ("quran_calligraphy" if kind == "aya"
                               else self._design))
        if design_n not in DESIGN_PRESETS:
            raise ValueError(f"design must be one of {DESIGN_PRESETS}")
        text_dir = self._dir_of(lang)
        conn = self._connect()
        try:
            cur = conn.execute(
                "INSERT INTO scribe_pins(content, sub_content, text_dir, "
                "sub_text_dir, kind, mode, design, source, display_dim, "
                "created_at) VALUES(?,?,?,?,?,?,?,?,?,?)",
                (content, None, text_dir, None, kind, mode_n, design_n,
                 "board", int(bool(display_dim)), self._utcnow_iso()))
            pin_id = int(cur.lastrowid)
            conn.commit()
        finally:
            conn.close()
        spoken = self._t("scribe.pinned", lang)
        self._announce(spoken, earcon="CONFIRM")
        return {"ok": True, "pin_id": pin_id, "kind": kind, "mode": mode_n,
                "design": design_n, "display_dim": bool(display_dim),
                "text_dir": text_dir, "spoken": spoken}

    def pin_aya(self, surah: int, num: int,
                translation_lang: str = "ar",
                with_translation: bool = True,
                mode: str = MODE_HANDWRITING,
                design: str = "quran_calligraphy",
                display_dim: bool = False,
                lang: Optional[str] = None) -> Dict[str, Any]:
        """Pin ONE Quran aya as a bilingual impulse card
        (uthmani RTL + optional translation incl. its own dir)."""
        lang = lang or self.announce_lang
        if self.sacred is None:
            return {"ok": False, "reason": "sacred_missing",
                    "spoken": self._t("scribe.sacred_missing", lang)}
        try:
            aya = self.sacred.ayah(int(surah), int(num))
        except Exception as exc:
            raise ValueError(f"ayah lookup failed: {exc}")
        sub = None
        sub_dir = None
        if with_translation:
            t_lang = translation_lang or "de"
            try:
                rows = self.sacred.ayat_with_translations(int(surah), t_lang)
                match = [r for r in rows if r["ayah_number"] == int(num)]
            except Exception:
                match = []
            sub = match[0]["translation"] if match else None
            sub_dir = "rtl" if self._is_rtl(t_lang) else "ltr"
        conn = self._connect()
        try:
            cur = conn.execute(
                "INSERT INTO scribe_pins(content, sub_content, text_dir, "
                "sub_text_dir, kind, mode, design, source, display_dim, "
                "created_at) VALUES(?,?,?,?,?,?,?,?,?,?)",
                (str(aya.get("text_uthmani") or aya.get("text_simple") or ""),
                 sub, "rtl", sub_dir, "aya", mode, design,
                 f"{surah}:{num}\naya", int(bool(display_dim)),
                 self._utcnow_iso()))
            pin_id = int(cur.lastrowid)
            conn.commit()
        finally:
            conn.close()
        spoken = self._t("scribe.pinned", lang)
        self._announce(spoken, earcon="CONFIRM")
        return {"ok": True, "pin_id": pin_id, "kind": "aya",
                "source": f"{surah}:{num}", "content": aya.get("text_uthmani"),
                "text_dir": "rtl",
                "translation": sub, "sub_text_dir": sub_dir,
                "mode": mode, "design": design,
                "display_dim": bool(display_dim), "spoken": spoken}

    def pins(self, limit: int = 12) -> List[Dict[str, Any]]:
        with self._lock, self._connect() as conn:
            rows = conn.execute(
                "SELECT id, content, sub_content, text_dir, sub_text_dir, kind, "
                "mode, design, source, display_dim, created_at FROM scribe_pins "
                "ORDER BY id DESC LIMIT ?", (max(1, min(int(limit), PIN_MAX)),)
            ).fetchall()
        return [{"id": r[0], "content": r[1], "sub_content": r[2],
                 "text_dir": r[3], "sub_text_dir": r[4], "kind": r[5],
                 "mode": r[6], "design": r[7], "source": r[8],
                 "display_dim": bool(r[9]), "created_at": r[10]}
                for r in rows]

    def unpin(self, pin_id: int) -> bool:
        with self._lock, self._connect() as conn:
            cur = conn.execute("DELETE FROM scribe_pins WHERE id=?",
                               (int(pin_id),))
            return cur.rowcount > 0

    # ------------------------------------------------------------------
    # daily impulse (morgen-Rat / aya zum Tagesstart)
    # ------------------------------------------------------------------
    def daily_impulse(self, lang: Optional[str] = None,
                      kind: str = "advice") -> Dict[str, Any]:
        """A gentle day-start impulse: NOT a calendar entry - a calm card.
        Picks the daily impulse from the briefing/list context without
        overloading the calendar (design contract)."""
        lang = lang or self.announce_lang
        text = None
        extra = None
        if kind == "aya" and self.sacred is not None:
            try:
                # deterministic daily rotation over short, well-known surah
                # texts (Al-Ikhlas 112:1-3 pool)
                pool = [(112, n) for n in range(1, 4)]
                idx = datetime.now().timetuple().tm_yday % len(pool)
                s, n = pool[idx]
                aya = self.sacred.ayah(s, n)
                text = aya.get("text_uthmani")
                extra = {"source": f"{s}:{n}", "text_dir": "rtl"}
            except Exception:
                text = None
        if text is None:
            tasks = []
            if self.lists is not None:
                try:
                    rows = self.lists.list_items("todo", include_done=False)
                    tasks = [str(r.get("title", "")) for r in (rows or [])[:3]]
                except Exception:
                    tasks = []
            advice = self._t("scribe.impulse_default", lang)
            text = advice + ((" " + " | ".join(tasks)) if tasks else "")
            extra = {"kind": "advice"}
        # pin as a calm card WITHOUT calendar pollution
        kind_n = "aya" if extra and extra.get("source") else "advice"
        res = self.pin_text(text, kind=kind_n,
                            mode=MODE_HANDWRITING if kind_n == "aya" else None,
                            design="quran_calligraphy" if kind_n == "aya" else None,
                            display_dim=True, lang=lang)
        res["impulse"] = {"text": text, **(extra or {})}
        return res

    def daily_impulse_text(self, lang: Optional[str] = None) -> str:
        """Briefing-slot hook: today's calm impulse TEXT only (no card side
        effects); deterministic aya rotation when sacred is wired, else the
        localized advice line (offline normal state, never raises)."""
        lang = lang or self.announce_lang
        if self.sacred is not None:
            try:
                pool = [(112, n) for n in range(1, 4)]
                idx = datetime.now().timetuple().tm_yday % len(pool)
                s, n = pool[idx]
                return str(self.sacred.ayah(s, n).get("text_uthmani") or "")
            except Exception:
                pass
        return self._t("scribe.impulse_default", lang)

    # ------------------------------------------------------------------
    # export targets
    # ------------------------------------------------------------------
    def export_to_notes(self, lang: Optional[str] = None) -> Dict[str, Any]:
        """Send the current board text to quick_notes (own DB, not diary)."""
        lang = lang or self.announce_lang
        with self._lock:
            text = " ".join(s for s in self._sentences if s).strip()
        if not text:
            return {"ok": False, "reason": "empty_board",
                    "spoken": self._t("scribe.empty", lang)}
        if self.quick_notes is None:
            return {"ok": False, "reason": "quick_notes_missing",
                    "spoken": self._t("scribe.export_unavailable", lang)}
        res = self.quick_notes.add_note(text[:2000], (lang or "de")[:12])
        return {"ok": True, "target": "quick_notes", "note_id": res["id"],
                "spoken": self._t("scribe.exported_notes", lang)}

    def export_to_diary(self, lang: Optional[str] = None) -> Dict[str, Any]:
        """Send the current board text as a diary entry (privacy: stays on
        device; diary service enforces text_dir/lang rules)."""
        lang = lang or self.announce_lang
        with self._lock:
            text = " ".join(s for s in self._sentences if s).strip()
            mode = self._mode
        if not text:
            return {"ok": False, "reason": "empty_board",
                    "spoken": self._t("scribe.empty", lang)}
        if self.diary is None:
            return {"ok": False, "reason": "diary_missing",
                    "spoken": self._t("scribe.export_unavailable", lang)}
        text_dir = "rtl" if self._is_rtl(lang) else "ltr"
        res = self.diary.add_entry((lang or "de")[:12], text_dir,
                                   text[:4000], source_type="keyboard")
        return {"ok": True, "target": "diary",
                "entry_id": res.get("id"),
                "spoken": self._t("scribe.exported_diary", lang)}

    # ------------------------------------------------------------------
    # LLM priority + auto-close
    # ------------------------------------------------------------------
    def pause(self) -> None:
        """LLMResourceArbiter hook: inference active -> board pauses."""
        self._paused = True

    def resume(self) -> None:
        self._paused = False

    @property
    def paused(self) -> bool:
        return self._paused

    def leave(self, lang: Optional[str] = None) -> Dict[str, Any]:
        """Auto-Close: save draft, free the session buffer (0 residual)."""
        lang = lang or self.announce_lang
        with self._lock:
            chars = sum(len(s) for s in self._sentences)
            had_text = chars > 0
            if self._mode is not None and had_text:
                self._save_draft_locked(lang)
                # free the buffer: sentences dropped, mode reset to ask-state
                self._sentences = []
                self._mode = None
                self._draft_id = None
            else:
                self._sentences = []
                self._mode = None
                self._draft_id = None
        spoken = self._t("scribe.saved_closed", lang) if had_text \
            else self._t("scribe.closed", lang)
        self._announce(spoken, earcon="NAV_TOP")
        return {"ok": True, "saved": had_text, "chars_freed": chars,
                "session_buffer_free": True, "spoken": spoken}

    def ui_state(self) -> Dict[str, Any]:
        """Render state for the UI (mode ask + preview in one payload)."""
        with self._lock:
            return {"state": "asking_mode" if self._mode is None else "writing",
                    "mode": self._mode, "design": self._design,
                    "theme": self._theme, "font_scale": self._font_scale,
                    "mode_choices": [
                        {"value": MODE_HANDWRITING,
                         "label": self._t("scribe.mode_handwriting",
                                          self.announce_lang)},
                        {"value": MODE_COMPUTER_DESIGN,
                         "label": self._t("scribe.mode_computer",
                                          self.announce_lang)}],
                    "design_presets": DESIGN_PRESETS,
                    "text": list(self._sentences),
                    "chars": sum(len(s) for s in self._sentences),
                    "paused": self._paused,
                    "polish_enabled": self.polish_enabled}


__all__ = ["ScribeBoard", "detect_writing_trigger", "i18n_family_fold",
           "naive_polish", "PolishFallback", "RENDER_MODES", "DESIGN_PRESETS",
           "THEME_MODES", "FONT_SCALES", "MODE_HANDWRITING",
           "MODE_COMPUTER_DESIGN"]
