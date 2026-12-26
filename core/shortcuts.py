"""LiveFlow OS - core/shortcuts.py

Phase 8: mic-mute + 3-stage power button + context-aware keyboard dispatcher.

Components:
  1. MicMuteController  - explicit mic_muted state machine wired to:
       - stt_whisper.SttWhisper (capture gating: muted => transcribe blocked,
         whisper engine unloaded immediately => "hoert nichts mehr")
       - optional ALSA hardware capture close (device runtime, injectable)
     Toggle via touch badge, Ctrl+M or power button; state is announced
     (Earcon + i18n spoken text) and rendered as a crossed-out mic badge.
  2. PowerButtonMachine - 3-stage press classification:
       short (< 0.6 s): wake mic/STT (auto-unmutes with confirmation)
       double (< 0.5 s gap): PanicStop ("Alles stoppen")
       long (>= 2.0 s): ordered shutdown confirmation flow
  3. ShortcutDispatcher - context-dependent keyboard routing:
       reader/mushaf: ArrowUp/Left/Right/Down + PageUp/PageDown are DEDICATED
         to page/scroll navigation (LTR vs RTL aware); plain character
         shortcuts are suppressed inside reading views.
       global shortcuts (outside text inputs): Esc/Ctrl+. panic, Ctrl+Space/F4
         mic, Ctrl+M mute toggle, Alt+Left back, Ctrl+H home, Ctrl+B blind
         mode, Ctrl+Shift+D display-off, Ctrl+L touch-lock, Ctrl+1..9 module
         launch, Ctrl+F quick-finder, Ctrl+N new note, Ctrl+S save,
         Ctrl+ +/- font scale, Ctrl+Shift+T theme cycle, F1/Ctrl+/ help.

  All actions resolve through i18n for spoken parity in ALL 40 languages,
  work entirely offline (no network), and never touch storage DBs.
"""

from __future__ import annotations

import threading
import time
from typing import Any, Callable, Dict, List, Optional, Tuple

from modules import i18n

# thresholds (seconds)
SHORT_PRESS_MAX_S = 0.6
DOUBLE_GAP_MAX_S = 0.5
LONG_PRESS_MIN_S = 2.0

# reading-context screens: arrows are dedicated to navigation
READING_CONTEXTS = ("reader", "mushaf")

# all dispatchable contexts (Phase 8 rule: every screen is known)
CONTEXTS = ("reader", "mushaf", "kids_canvas", "recipes", "diary", "notes_calc",
            "lists_calendar", "flashcards", "health_coach", "travel_emergency",
            "pro_controller", "home", "scribe_board")

# module launch map Ctrl+1..9 (user-facing order per workflow Phase 8)
MODULE_KEYS: Dict[str, str] = {
    "1": "mushaf", "2": "recipes", "3": "reader", "4": "diary",
    "5": "lists_calendar", "6": "flashcards", "7": "health_coach",
    "8": "kids_canvas", "9": "documents",
}
READ_ARROW_KEYS = ("ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown",
                   "PageUp", "PageDown")


# ---------------------------------------------------------------------------
# Mic mute
# ---------------------------------------------------------------------------
class MicMuteController:
    """Explicit mic mute state + runtime gating (thread-safe, injectable).

    mute hooks:
      close_hw_capture: fn() -> None   (device: close ALSA capture stream)
      unload_stt:       fn() -> None   (device: unload whisper immediately)
    Every state change announces via the injected voice hook (i18n text +
    earcon) and reports a display badge payload (crossed mic + label).
    """

    def __init__(self,
                 voice: Any = None,
                 close_hw_capture: Optional[Callable[[], None]] = None,
                 unload_stt: Optional[Callable[[], None]] = None,
                 announce_lang: str = "de") -> None:
        self.voice = voice
        self.close_hw_capture = close_hw_capture
        self.unload_stt = unload_stt
        self.announce_lang = announce_lang
        self._muted = False
        self._emergency_bypass = False      # Phase 9: scoped to emergency
        self._lock = threading.Lock()

    # ------------------------------------------------------------------
    @property
    def muted(self) -> bool:
        with self._lock:
            return self._muted

    def _announce(self, spoken: str, earcon: str) -> None:
        if not self.voice:
            return
        try:
            self.voice.announce(spoken, earcon=earcon)
        except Exception:
            pass

    def mute(self, lang: Optional[str] = None) -> Dict[str, Any]:
        """Full stop: flag ON, close hardware capture, unload whisper."""
        with self._lock:
            self._muted = True
        for hook in (self.close_hw_capture, self.unload_stt):
            if hook is not None:
                try:
                    hook()
                except Exception:
                    pass  # mute must never fail on a broken device handle
        spoken = i18n.t("mic.muted_on", lang or self.announce_lang)
        self._announce(spoken, "NAV_TOP")
        return {"mic_muted": True, "spoken": spoken,
                "badge": self.badge(lang or self.announce_lang)}

    def unmute(self, lang: Optional[str] = None) -> Dict[str, Any]:
        """Re-enable capture (hardware reopen happens lazily on next wake)."""
        with self._lock:
            self._muted = False
        spoken = i18n.t("mic.muted_off", lang or self.announce_lang)
        self._announce(spoken, "MIC_OPEN")
        return {"mic_muted": False, "spoken": spoken,
                "badge": self.badge(lang or self.announce_lang)}

    def toggle(self, lang: Optional[str] = None) -> Dict[str, Any]:
        return self.unmute(lang) if self.muted else self.mute(lang)

    def wake_ok(self) -> bool:
        """STT wake gate: False while muted (wake attempts are blocked)."""
        return not self._muted

    # ------------------------------------------------------------------
    # Phase 9: temporary EMERGENCY bypass (only during an actual emergency)
    # ------------------------------------------------------------------
    def emergency_bypass_begin(self) -> Optional[Callable[[], None]]:
        """Grant a temporary emergency bypass of the mute gate (STT/wake can
        run during the emergency flow only). The returned restorer callable
        must be invoked in a finally-block; it switches OFF the bypass but
        keeps the muted state unchanged. When not muted, no bypass exists
        and None is returned (normal mute logic untouched)."""
        if not self._muted:
            return None
        self._emergency_bypass = True
        return self._emergency_bypass_end

    def _emergency_bypass_end(self) -> None:
        with self._lock:
            self._emergency_bypass = False

    @property
    def emergency_bypass_active(self) -> bool:
        with self._lock:
            return self._emergency_bypass

    def wake_ok_during_emergency(self) -> bool:
        """Emergency-channel gate: the bypass allows capture while the
        emergency flow runs, EVEN when muted (temporary, scoped)."""
        return (not self._muted) or self._emergency_bypass

    def badge(self, lang: Optional[str] = None) -> Dict[str, Any]:
        lang = lang or self.announce_lang
        return {"mic_muted": self._muted,
                "label": i18n.t("mic.badge", lang) if self._muted else "",
                "icon": "mic_off" if self._muted else "mic_on"}


# ---------------------------------------------------------------------------
# Power button (3 stages)
# ---------------------------------------------------------------------------
class PowerButtonMachine:
    """Classify press sequences into short/double/long actions."""

    def __init__(self,
                 mic: MicMuteController,
                 panic: Any = None,
                 shutdown_request: Optional[Callable[[], Dict[str, Any]]] = None,
                 voice: Any = None,
                 announce_lang: str = "de") -> None:
        self.mic = mic
        self.panic = panic
        self.shutdown_request = shutdown_request   # returns shutdown plan/report
        self.voice = voice
        self.announce_lang = announce_lang
        self._lock = threading.Lock()

    def _announce(self, spoken: str, earcon: Optional[str] = None) -> None:
        if not self.voice:
            return
        try:
            if earcon:
                self.voice.announce(spoken, earcon=earcon)
            else:
                self.voice.announce(spoken)
        except Exception:
            pass

    def event(self, kind: str, lang: Optional[str] = None) -> Dict[str, Any]:
        """kind: 'short' | 'double' | 'long'. Runs the mapped action and
        returns a structured result (spoken text always resolved via i18n)."""
        lang = lang or self.announce_lang
        if kind == "short":
            # short press wakes mic/STT: un-mute when muted, then listen
            if self.mic.muted:
                res = self.mic.unmute(lang)
                return {"action": "short_press_wake_unmuted", **res}
            spoken = i18n.t("power.short_press", lang)
            self._announce(spoken, "MIC_OPEN")
            return {"action": "short_press_wake", "spoken": spoken}
        if kind == "double":
            report = None
            if self.panic is not None:
                try:
                    report = self.panic.stop_all()
                except Exception:
                    report = None
            spoken = i18n.t("power.double_press", lang)
            self._announce(spoken, "ERROR")
            return {"action": "double_press_panic", "spoken": spoken,
                    "panic_report": report}
        if kind == "long":
            plan = None
            if self.shutdown_request is not None:
                try:
                    plan = self.shutdown_request()
                except Exception:
                    plan = None
            spoken = i18n.t("power.long_press", lang)
            self._announce(spoken, "NAV_TOP")
            return {"action": "long_press_shutdown_overlay",
                    "spoken": spoken, "shutdown_plan": plan}
        raise ValueError("kind must be 'short' | 'double' | 'long'")

    def classify_event(self, down_at: float, up_at: float,
                       prior_up_at: Optional[float] = None) -> str:
        """Pure classifier (injectable clock in caller): returns the event
        kind for one press between down_at/up_at (monotonic seconds)."""
        hold = up_at - down_at
        if hold >= LONG_PRESS_MIN_S:
            return "long"
        if prior_up_at is not None and (down_at - prior_up_at) <= DOUBLE_GAP_MAX_S:
            return "double"
        return "short"


# ---------------------------------------------------------------------------
# Keyboard dispatcher
# ---------------------------------------------------------------------------
class ShortcutDispatcher:
    """Context-aware keyboard dispatch (pure; actions via injected hooks).

    dispatch(key, ctx, modifiers=None, in_text_input=False) -> result dict:
      - reading contexts hijack arrow/page keys for navigation (LTR/RTL)
      - plain char shortcuts are suppressed in reading contexts WITHOUT
        modifiers (they would disturb text placement)
      - global shortcuts run outside text inputs
    """

    GLOBAL_SHORTCUTS: Dict[Tuple[str, frozenset], str] = {
        # (key, modifiers frozenset-normalized) -> action id
        ("Escape", frozenset()): "panic",
        (".", frozenset({"ctrl"})): "panic",
        (" ", frozenset({"ctrl"})): "mic_mode",
        ("F4", frozenset()): "mic_mode",
        ("m", frozenset({"ctrl"})): "mic_toggle",
        ("Left", frozenset({"alt"})): "back",
        ("h", frozenset({"ctrl"})): "home",
        ("b", frozenset({"ctrl"})): "blind_mode",
        ("d", frozenset({"ctrl", "shift"})): "display_off",
        ("l", frozenset({"ctrl"})): "touch_lock",
        ("f", frozenset({"ctrl"})): "quick_finder",
        ("n", frozenset({"ctrl"})): "new_note",
        ("s", frozenset({"ctrl"})): "save",
        ("+", frozenset({"ctrl"})): "font_up",
        ("-", frozenset({"ctrl"})): "font_down",
        ("=", frozenset({"ctrl"})): "font_up",      # keyboard layout parity
        ("t", frozenset({"ctrl", "shift"})): "theme_cycle",
        # Phase 11: quick volume shortcuts (no extra hardware keys)
        ("ArrowUp", frozenset({"ctrl", "alt"})): "volume_up",
        ("ArrowDown", frozenset({"ctrl", "alt"})): "volume_down",
        ("F8", frozenset()): "volume_mute_toggle",
        ("F1", frozenset()): "help",
        ("/", frozenset({"ctrl"})): "help",
    }

    READER_ARROW_ACTIONS = {
        # LTR (reader) mapping
        ("ArrowRight", False): "page_next",
        ("ArrowLeft", False): "page_prev",
        ("ArrowDown", False): "scroll_down",
        ("ArrowUp", False): "scroll_up",
        ("PageDown", False): "page_next",
        ("PageUp", False): "page_prev",
        # RTL (mushaf): horizontal arrows invert, vertical unchanged
        ("ArrowRight", True): "page_prev",
        ("ArrowLeft", True): "page_next",
        ("ArrowDown", True): "scroll_down",
        ("ArrowUp", True): "scroll_up",
        ("PageDown", True): "page_next",
        ("PageUp", True): "page_prev",
    }

    def __init__(self,
                 actions: Optional[Dict[str, Callable[[Dict[str, Any]],
                                                      Dict[str, Any]]]] = None,
                 announce_lang: str = "de") -> None:
        self.actions = dict(actions or {})
        self.announce_lang = announce_lang

    def _run(self, action: str, ctx: Dict[str, Any]) -> Dict[str, Any]:
        fn = self.actions.get(action)
        if fn is None:
            return {"ok": False, "action": action, "reason": "no_action_bound"}
        try:
            res = fn(ctx)
        except Exception as exc:  # noqa: BLE001 - dispatcher survives handlers
            return {"ok": False, "action": action,
                    "reason": f"{type(exc).__name__}: {exc}"}
        if isinstance(res, dict):
            res.setdefault("action", action)
            res.setdefault("ok", True)
            return res
        return {"ok": True, "action": action, "result": res}

    # ------------------------------------------------------------------
    @staticmethod
    def _norm_mods(mods: Optional[List[str]]) -> frozenset:
        out = set()
        for m in (mods or []):
            mm = str(m).casefold()
            if mm in ("ctrl", "control"):
                out.add("ctrl")
            elif mm == "shift":
                out.add("shift")
            elif mm == "alt":
                out.add("alt")
        return frozenset(out)

    def dispatch(self, key: str, ctx: str,
                 modifiers: Optional[List[str]] = None,
                 in_text_input: bool = False) -> Dict[str, Any]:
        """Route one key event in the given context."""
        if not isinstance(key, str):
            return {"ok": False, "reason": "key_required"}
        if not key:                      # empty string refused
            return {"ok": False, "reason": "key_required"}
        if ctx not in CONTEXTS:
            return {"ok": False, "reason": f"unknown_context('{ctx}')"}
        mods = self._norm_mods(modifiers)
        ctrl = "ctrl" in mods
        shift = "shift" in mods
        key_val = key                    # NO strip: Space is a real key

        is_reading = ctx in READING_CONTEXTS

        if is_reading and not mods and (key_val in READ_ARROW_KEYS
                                        or key_val.startswith("Arrow")):
            rtl = ctx == "mushaf"
            action = self.READER_ARROW_ACTIONS.get((key_val, rtl))
            if action is None:
                return {"ok": False, "reason": "no_reader_action"}
            return self._run(action, {"context": ctx, "rtl": rtl, "key": key_val})

        if is_reading and not mods and len(key_val) == 1 and key_val != " ":
            # plain character shortcuts are OFF in reading views
            return {"ok": False, "reason": "reading_view_char_suppressed",
                    "context": ctx}

        if in_text_input and not mods:
            return {"ok": False, "reason": "text_input_passthrough"}

        # Ctrl+1..9 module launch
        if ctrl and not shift and key_val in MODULE_KEYS:
            return self._run("open_module",
                             {"module": MODULE_KEYS[key_val], "context": ctx,
                              "key": key_val})

        action = self.GLOBAL_SHORTCUTS.get((key_val, mods))
        if action is None:
            return {"ok": False, "reason": "unbound"}
        return self._run(action, {"context": ctx, "key": key_val, "mods": sorted(mods)})

    # ------------------------------------------------------------------
    def help_table(self, ctx: str, lang: Optional[str] = None) -> Dict[str, Any]:
        """F1 overview: readable + speakable shortcut list for the context."""
        lang = lang or self.announce_lang
        rows: List[Dict[str, str]] = []
        rows.append({"keys": "left/right/up/down/pageup/pagedown",
                     "desc": i18n.t("shortcuts.reader_hijack", lang)})
        for (key, mods), action in sorted(self.GLOBAL_SHORTCUTS.items(),
                                          key=lambda kv: kv[1]):
            mod_txt = "+".join(m.upper() for m in sorted(mods))
            rows.append({"keys": f"{mod_txt}+{key}" if mod_txt else key,
                         "desc": f"{action}"})
        title = i18n.t("shortcuts.title", lang)
        return {"context": ctx, "title": title, "rows": rows,
                "spoken": title}


# ---------------------------------------------------------------------------
# Phase 11: unobtrusive 2-finger gestures (volume + back)
# ---------------------------------------------------------------------------
class TwoFingerGestures:
    """Hardware-key-free comfort gestures on the 800x1280 touch panel.

    Contract (per request):
      - vertical (up/down) two-finger swipe  -> volume up/down (coarse step)
      - horizontal two-finger swipe (either direction) -> "back"
      - gestures are PURE: they map to dispatcher action ids; the caller
        binds the actions (volume manager, UI back) — no module reload,
        no state loss (existing screens keep their state).
    Direction from a drag vector; distance below MIN_SWIPE_PX is no-op.
    """

    MIN_SWIPE_PX = 24
    DIAGONAL_RATIO_MAX = 0.8      # |dx|/|dy| bounds decide vertical/horizontal

    VERTICAL_ACTIONS = up_down_volume = {
        "up": "volume_up", "down": "volume_down",
    }
    HORIZONTAL_ACTION = "back"

    @classmethod
    def classify(cls, dx: int, dy: int) -> Dict[str, Any]:
        """Map a two-finger drag vector onto a gesture action dict.
        Returns {"accepted": False, "reason": ...} for ambiguous/too-short
        swipes instead of guessing."""
        dx, dy = int(dx), int(dy)
        adx, ady = abs(dx), abs(dy)
        if adx < cls.MIN_SWIPE_PX and ady < cls.MIN_SWIPE_PX:
            return {"accepted": False, "reason": "too_short"}
        if ady >= 3 * adx:
            direction = "up" if dy < 0 else "down"
            return {"accepted": True, "gesture": "two_finger_swipe",
                    "axis": "vertical", "direction": direction,
                    "action": cls.VERTICAL_ACTIONS[direction]}
        if adx >= 3 * ady:
            return {"accepted": True, "gesture": "two_finger_swipe",
                    "axis": "horizontal", "direction":
                        "right" if dx > 0 else "left",
                    "action": cls.HORIZONTAL_ACTION}
        return {"accepted": False, "reason": "ambiguous_swipe"}
