"""LiveFlow OS - audio/accessibility_voice.py

Accessibility core ("Blind-First Mode"): a blind user can unpack, set up and use
LiveFlow OS from first power-on without any sighted help.

Capabilities (Phase 3a, liveflow_os_reference.md §3d / workflow Phase 3a):
  - Spoken first-boot greeting loop + blind-mode activation by voice command
    ("Blindenmodus", "Blind mode", "وضع المكفوفين", "mode aveugle", ...) or by the
    3-second two-finger touch gesture.
  - Earcon generator: distinct short signature tones (MIC_OPEN, PROCESSING,
    CONFIRM, ERROR, LIST_END, NAV_TOP, NAV_BOTTOM) synthesized without any
    external asset files, playable through an injected audio backend.
  - Touch-Explore announcer: single tap announces element, double tap activates,
    swipe gestures navigate - focus cycle state with position memory.
  - Spell-input assistant: character-by-character entry for WLAN passwords/PINs
    with per-character announcement, correction ("zurück") and "fertig" commit.
  - Voice-parity layer: every domain module announces results through this engine
    (announce/say), fully operable without a display.
"""

from __future__ import annotations

import math
import secrets
import threading
import time
from dataclasses import dataclass, field
from typing import Any, Callable, Dict, List, Optional

# ---------------------------------------------------------------------------
# blind-mode voice triggers (multilingual) + gesture constants
# ---------------------------------------------------------------------------

BLIND_MODE_TRIGGERS: Dict[str, tuple] = {
    "de": ("blindenmodus", "blinde modus", "blinden Unterstützung".casefold()),
    "en": ("blind mode", "accessibility mode", "screenreader mode"),
    "ar": ("وضع المكفوفين", "توضع المكفوفين"),
    "fr": ("mode aveugle", "mode non-voyant"),
    "es": ("modo ciego", "modo para ciegos"),
    "tr": ("körler modu", "görme engelli modu"),
}

# gesture: two fingers held down >= 3.0 s
BLIND_GESTURE_HOLD_S = 3.0

FIRST_BOOT_GREETING = {
    "de": ("Willkommen bei LiveFlow. Für den Blindenmodus sagen Sie: Blindenmodus.",
           "Blindenmodus aktiviert. Ich führe Sie Schritt für Schritt durch die Einrichtung."),
    "en": ("Welcome to LiveFlow. To enable blind mode say: Blind mode.",
           "Blind mode enabled. I will guide you through the setup step by step."),
    "ar": ("مرحبًا بك في LiveFlow. لتمكين وضع المكفوفين قل: وضع المكفوفين.",
           "تم تنشيط وضع المكفوفين. سأرافقك خطوة بخطوة في الإعداد."),
}


# ---------------------------------------------------------------------------
# earcon synthesizer (no external files)
# ---------------------------------------------------------------------------

SAMPLE_RATE = 22050

EARCON_SPECS: Dict[str, Dict[str, Any]] = {
    # name: freqs (Hz tuples), tone durations (s), waveform, total gain
    "MIC_OPEN":  {"freqs": (660.0,), "durs": (0.12,), "wave": "sine", "gain": 0.5},
    "PROCESSING": {"freqs": (520.0, 620.0), "durs": (0.09, 0.09), "wave": "sine", "gain": 0.4},
    "CONFIRM":  {"freqs": (523.25, 659.25, 783.99), "durs": (0.07, 0.07, 0.14), "wave": "sine", "gain": 0.55},
    "ERROR":    {"freqs": (300.0, 240.0), "durs": (0.16, 0.2), "wave": "square", "gain": 0.35},
    "LIST_END": {"freqs": (880.0, 440.0), "durs": (0.08, 0.16), "wave": "sine", "gain": 0.45},
    "NAV_TOP":  {"freqs": (392.0, 523.25), "durs": (0.08, 0.12), "wave": "sine", "gain": 0.45},
    "NAV_BOTTOM": {"freqs": (523.25, 392.0), "durs": (0.08, 0.12), "wave": "sine", "gain": 0.45},
}


def synthesize_earcon(name: str, sample_rate: int = SAMPLE_RATE) -> List[float]:
    """Generate earcon samples (-1.0..1.0) fully synthetically (distinct per name)."""
    if name not in EARCON_SPECS:
        raise KeyError(f"unknown earcon: {name}")
    spec = EARCON_SPECS[name]
    samples: List[float] = []
    freqs, durs, wave, gain = spec["freqs"], spec["durs"], spec["wave"], spec["gain"]
    for i, (f, dur) in enumerate(zip(freqs, durs)):
        n = int(sample_rate * dur)
        for k in range(n):
            t = k / sample_rate
            phase = 2.0 * math.pi * f * t
            if wave == "square":
                base = 1.0 if math.sin(phase) >= 0 else -1.0
            else:
                base = math.sin(phase)
            # per-segment fade in/out to avoid clicks
            edge = min(1.0, k / (sample_rate * 0.005), (n - k) / (sample_rate * 0.005))
            samples.append(base * gain * edge * (0.85 + 0.15 * i % 2))
    return samples


class EarconLibrary:
    """Pre-rendered earcon cache + playback through injected backend."""

    def __init__(self, player: Optional[Any] = None, sample_rate: int = SAMPLE_RATE,
                 channel: str = "system_tts", volume_provider: Optional[Any] = None) -> None:
        self.player = player            # callable(samples: List[float], gain: float) -> None
        self.sample_rate = sample_rate
        self.channel = channel
        self.volume_provider = volume_provider   # audio/volume_profiles.VolumeManager
        self._cache: Dict[str, List[float]] = {}

    def ensure(self, name: str) -> List[float]:
        if name not in self._cache:
            self._cache[name] = synthesize_earcon(name, self.sample_rate)
        return self._cache[name]

    def play(self, name: str) -> bool:
        samples = self.ensure(name)
        gain = 0.95
        if self.volume_provider is not None:
            try:
                gain = self.volume_provider.get_effective_gain(self.channel)
            except Exception:
                gain = 0.95
        if self.player is not None:
            try:
                self.player(samples, gain)
                return True
            except Exception:
                return False
        return False  # dry (no backend): signal still defined

    def distinctness_report(self) -> Dict[str, float]:
        """Verify earcons are pairwise distinct (correlation distance)."""
        names = list(EARCON_SPECS)
        out: Dict[str, float] = {}
        for a in names:
            for b in names:
                if a >= b:
                    continue
                sa, sb = self.ensure(a), self.ensure(b)
                la, lb = len(sa), len(sb)
                # compare by resampling both to common length
                n = min(la, lb)
                dot = sum(sa[i] * sb[i] for i in range(n))
                na = math.sqrt(sum(x * x for x in sa[:n])) or 1.0
                nb = math.sqrt(sum(x * x for x in sb[:n])) or 1.0
                corr = abs(dot / (na * nb))
                out[f"{a}|{b}"] = round(corr, 3)
        return out


# ---------------------------------------------------------------------------
# touch-explorer (focus cycle)
# ---------------------------------------------------------------------------

@dataclass
class AccessElement:
    """An announced element: name plus action hint."""
    name: str
    action_hint: str = ""
    activate: Optional[Callable[[], Any]] = None

    def spoken(self) -> str:
        if self.action_hint:
            return f"{self.name}. {self.action_hint}"
        return self.name


class TouchExplorer:
    """Focus cycle over elements. Visual layer drives it; announcements flow
    through AccessibilityVoiceEngine so blind users get the same interaction."""

    def __init__(self, engine: "AccessibilityVoiceEngine", elements: Optional[List[AccessElement]] = None) -> None:
        self.engine = engine
        self.elements: List[AccessElement] = elements or []
        self.focus = 0
        self.pos_saved: Optional[int] = None

    def set_elements(self, elements: List[AccessElement]) -> None:
        self.elements = elements
        self.focus = min(self.focus, max(0, len(elements) - 1))

    def current(self) -> Optional[AccessElement]:
        if not self.elements:
            return None
        return self.elements[min(self.focus, len(self.elements) - 1)]

    # --- gestures ---------------------------------------------------------
    def tap_announce(self) -> Optional[str]:
        el = self.current()
        if el is None:
            self.engine.earcon("ERROR")
            return None
        text = el.spoken()
        self.engine.announce(text)
        return text

    def double_tap_activate(self) -> Any:
        el = self.current()
        if el is None:
            self.engine.earcon("ERROR")
            return None
        if el.activate is None:
            self.engine.earcon("ERROR")
            self.engine.announce(f"{el.name}: keine Aktion")
            return None
        self.engine.earcon("CONFIRM")
        return el.activate()

    def swipe_next(self) -> Optional[str]:
        if not self.elements:
            return None
        if self.focus >= len(self.elements) - 1:
            self.engine.earcon("LIST_END")
            self.engine.announce("Ende der Liste")
            return None
        self.focus += 1
        self.engine.earcon("PROCESSING")
        return self.tap_announce()

    def swipe_prev(self) -> Optional[str]:
        if self.focus <= 0:
            self.engine.earcon("NAV_TOP")
            self.engine.announce("Anfang der Liste")
            return None
        self.focus -= 1
        return self.tap_announce()

    def two_finger_swipe_back(self) -> None:
        self.engine.earcon("NAV_BOTTOM")
        self.engine.announce("Zurück")


# ---------------------------------------------------------------------------
# spell input assistant (WLAN pass / PIN)
# ---------------------------------------------------------------------------

SPELL_ALPHABET_EN = {"a": "alpha", "b": "bravo", "c": "charlie", "d": "delta", "e": "echo",
                     "f": "foxtrott", "g": "golf", "h": "hotel", "i": "india", "j": "juliett",
                     "k": "kilo", "l": "lima", "m": "mike", "n": "november", "o": "oscar",
                     "p": "papa", "q": "quebec", "r": "romeo", "s": "sierra", "t": "tango",
                     "u": "uniform", "v": "victor", "w": "whiskey", "x": "x-ray", "y": "yankee",
                     "z": "zulu", "0": "null", "1": "eins", "2": "zwei", "3": "drei",
                     "4": "vier", "5": "fünf", "6": "sechs", "7": "sieben", "8": "acht",
                     "9": "neun"}


class SpellInputSession:
    """Character-by-character entry for WLAN passwords / PINs via STT (injected).

    stt_fn(text) -> transcribed string (or None)
    The session announces each received character, supports correction with
    'zurück'/'delete'/'remove'/'احذف' and commits with 'fertig'/'done'/'تم'.
    """

    COMMIT_WORDS = {"fertig", "done", "commit", "تم", "منتهى"}
    DELETE_WORDS = {"zurück", "back", "delete", "remove", "loeschen", "löschen", "احذف"}
    REPEAT_WORDS = {"wiederholen", "repeat", "announce", "أعد"}
    # number words -> single digit (PIN/spelled-entry support: "eins" -> '1')
    DIGIT_WORDS = {"null": "0", "eins": "1", "zwei": "2", "drei": "3", "vier": "4",
                   "fünf": "5", "sechs": "6", "sieben": "7", "acht": "8", "neun": "9",
                   "nul": "0", "one": "1", "two": "2", "three": "3", "four": "4",
                   "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9",
                   "واحد": "1", "اثنان": "2", "ثلاثة": "3", "أربعة": "4", "خمسة": "5",
                   "ستة": "6", "سبعة": "7", "ثمانية": "8", "تسعة": "9", "صفر": "0"}

    def __init__(self, engine: "AccessibilityVoiceEngine", stt_fn: Callable[[str], Optional[str]],
                 max_len: int = 64) -> None:
        self.engine = engine
        self.stt_fn = stt_fn
        self.max_len = max_len
        self.buffer: List[str] = []
        self.done = False

    def announce_alphabet_hint(self) -> None:
        self.engine.announce("Buchstabieren Sie Zeichen einzeln. Sagen Sie 'fertig' zum Abschließen, "
                             "'zurück' zum Korrigieren.")
        self.engine.earcon("MIC_OPEN")

    def _spoken_char(self, ch: str) -> str:
        low = ch.casefold()
        if low in SPELL_ALPHABET_EN:
            return SPELL_ALPHABET_EN[low]
        return ch

    def feed(self, prompt: str) -> Optional[str]:
        """One STT round: transcribe prompt, update buffer or command; returns None
        until committed. Announces each accepted character."""
        if self.done:
            return "".join(self.buffer)
        heard = self.stt_fn(prompt)
        if heard is None:
            self.engine.earcon("ERROR")
            self.engine.announce("Nicht verstanden, bitte wiederholen.")
            return None
        word = heard.strip().casefold()
        if word in self.COMMIT_WORDS:
            self.done = True
            self.engine.earcon("CONFIRM")
            self.engine.announce(f"Eingabe abgeschlossen, {len(self.buffer)} Zeichen.")
            return "".join(self.buffer)
        if word in self.DELETE_WORDS:
            if self.buffer:
                removed = self.buffer.pop()
                self.engine.earcon("PROCESSING")
                self.engine.announce(f"Gelöscht {self._spoken_char(removed)}. "
                                     f"Noch {len(self.buffer)} Zeichen.")
            else:
                self.engine.earcon("ERROR")
            return None
        if word in self.REPEAT_WORDS:
            self.engine.announce("Aktueller Stand: " + ("".join(self.buffer) or "leer"))
            return None
        # word-level digit mapping first (PIN entry: 'eins' -> '1', 'two' -> '2')
        if word in self.DIGIT_WORDS:
            chars = [self.DIGIT_WORDS[word]]
        else:
            chars = [self.DIGIT_WORDS.get(c, c) for c in word if c.isalnum()]
        if not chars:
            self.engine.earcon("ERROR")
            return None
        for c in chars:
            if len(self.buffer) >= self.max_len:
                self.engine.earcon("ERROR")
                return None
            self.buffer.append(c)
            self.engine.announce(self._spoken_char(c))
        return None

    def run(self, prompts: Optional[List[str]] = None, attempts: int = 40) -> str:
        """Blocking-ish loop until commit (for non-UI backend use)."""
        self.announce_alphabet_hint()
        base_prompts = prompts or ["Bitte ein Zeichen buchstabieren."]
        i = 0
        while not self.done and i < attempts:
            result = self.feed(base_prompts[i % len(base_prompts)])
            if result is not None:
                return result
            i += 1
        return "".join(self.buffer)


# ---------------------------------------------------------------------------
# engine
# ---------------------------------------------------------------------------

class AccessibilityVoiceEngine:
    """Central blind-first voice/earcon engine.

    tts_fn(text, lang_code) -> None            (injected, e.g. audio/tts_piper)
    player_fn(samples, gain) -> None           (injected, e.g. audio/media_player)
    stt_fn(prompt) -> text|None                (injected, e.g. audio/stt_whisper)
    """

    def __init__(self,
                 tts_fn: Optional[Callable[..., Any]] = None,
                 player_fn: Optional[Callable[..., Any]] = None,
                 stt_fn: Optional[Callable[[str], Optional[str]]] = None,
                 volume_provider: Optional[Any] = None,
                 lang_code: str = "de") -> None:
        self.tts_fn = tts_fn
        self.stt_fn = stt_fn
        self.lang_code = lang_code
        self.volume_provider = volume_provider
        self.earcons = EarconLibrary(player=player_fn, volume_provider=volume_provider)
        self.speech_queue: List[str] = []
        self.announce_log: List[str] = []
        self.blind_mode: bool = False
        self.accessibility_settings: Dict[str, Any] = {
            "blind_mode": False, "theme_mode": "auto", "font_scale": "normal",
            "voice_rate": 1.0, "earcons_enabled": True, "verbosity": "normal",
        }
        self._lock = threading.Lock()
        self._greeting_thread: Optional[threading.Thread] = None
        self._greeting_stop = threading.Event()

    # ------------------------------------------------------------------
    # voice output
    # ------------------------------------------------------------------
    def announce(self, text: str, lang_code: Optional[str] = None, earcon: Optional[str] = None,
                 interrupt: bool = False) -> str:
        """Queue + speak a short feedback sentence. Returns the spoken text."""
        with self._lock:
            if interrupt:
                self.speech_queue.clear()
            self.speech_queue.append(text)
            self.announce_log.append(text)
        if earcon and self.accessibility_settings.get("earcons_enabled", True):
            self.earcons.play(earcon)
        if self.tts_fn is not None:
            try:
                self.tts_fn(text, lang_code or self.lang_code)
            except TypeError:
                self.tts_fn(text)
        return text

    def announce_list(self, items: List[str]) -> str:
        joined = "; ".join(items)
        self.earcons.play("LIST_END")
        return self.announce(joined, earcon=None)

    # ------------------------------------------------------------------
    # blind mode & first-boot greeting
    # ------------------------------------------------------------------
    def start_first_boot_greeting(self, lang_code: str = "de", cycle_sec: float = 60.0) -> None:
        """Speak the first-boot greeting in a loop until blind mode activates or
        a user interaction stops it (visual users: greeting stops automatically)."""
        self._greeting_stop.clear()
        line = FIRST_BOOT_GREETING.get(lang_code, FIRST_BOOT_GREETING["en"])[0]

        def _loop() -> None:  # pragma: no cover - thread body
            while not self._greeting_stop.is_set():
                self.announce(line, lang_code=lang_code, earcon="MIC_OPEN")
                self._greeting_stop.wait(cycle_sec)

        self._greeting_thread = threading.Thread(target=_loop, daemon=True)
        self._greeting_thread.start()

    def stop_first_boot_greeting(self) -> None:
        self._greeting_stop.set()

    def detect_blind_mode_command(self, utterance: str) -> bool:
        low = (utterance or "").casefold().strip()
        for _, triggers in BLIND_MODE_TRIGGERS.items():
            for t in triggers:
                if t and t in low:
                    return self.enable_blind_mode()
        return False

    def enable_blind_mode(self) -> bool:
        self.blind_mode = True
        self.accessibility_settings["blind_mode"] = True
        self.stop_first_boot_greeting()
        line = FIRST_BOOT_GREETING.get(self.lang_code, FIRST_BOOT_GREETING["en"])[1]
        self.announce(line, earcon="CONFIRM")
        return True

    def gesture_blind_mode(self, hold_seconds: float, fingers: int = 2) -> bool:
        """3-second two-finger touch activates blind mode."""
        if fingers >= 2 and hold_seconds >= BLIND_GESTURE_HOLD_S:
            return self.enable_blind_mode()
        return False

    # ------------------------------------------------------------------
    # low-vision settings (contract with ui/theme.py)
    # ------------------------------------------------------------------
    def set_accessibility_setting(self, key: str, value: Any) -> Dict[str, Any]:
        if key not in ("theme_mode", "font_scale", "voice_rate", "earcons_enabled", "verbosity"):
            raise ValueError(f"unknown accessibility setting: {key}")
        if key == "font_scale" and value not in ("normal", "large", "xl"):
            raise ValueError("font_scale must be normal|large|xl")
        if key == "theme_mode" and value not in ("light", "dark", "auto", "high_contrast"):
            raise ValueError("theme_mode must be light|dark|auto|high_contrast")
        self.accessibility_settings[key] = value
        self.announce(f"{key} auf {value}", earcon="CONFIRM")
        return dict(self.accessibility_settings)

    # ------------------------------------------------------------------
    # helpers used by domain modules (voice parity)
    # ------------------------------------------------------------------
    def spell_input(self, stt_fn: Optional[Callable[[str], Optional[str]]] = None,
                    max_len: int = 64) -> SpellInputSession:
        return SpellInputSession(self, stt_fn or self.stt_fn, max_len=max_len)

    def touch_explorer(self, elements: Optional[List[AccessElement]] = None) -> TouchExplorer:
        return TouchExplorer(self, elements)

    def recent_announcements(self, n: int = 10) -> List[str]:
        return list(self.announce_log[-n:])

    def earcon(self, name: str) -> bool:
        """Play an earcon by name (shortcut honoring the earcons_enabled setting)."""
        if not self.accessibility_settings.get("earcons_enabled", True):
            return False
        return self.earcons.play(name)


__all__ = [
    "AccessibilityVoiceEngine", "AccessElement", "TouchExplorer", "SpellInputSession",
    "EarconLibrary", "synthesize_earcon", "EARCON_SPECS", "BLIND_MODE_TRIGGERS",
    "BLIND_GESTURE_HOLD_S", "FIRST_BOOT_GREETING",
]
