"""LiveFlow OS - modules/visual_alerts.py

Phase 8: Gehörlosen- & Schwerhörigen-Schicht (Visual Alert & Live-Caption).

For deaf/hard-of-hearing users every audible signal becomes visual:
  - full-screen pulse alerts with clear icons for expiring timers, alarms,
    adhan/prayer times, errors
  - a persistent, large live-caption bar rendering every spoken system/TTS
    utterance (fed from the AccessibilityVoiceEngine announce stream)

Rules honored: audio-independent (visual only), i18n parity (40 langs via
modules/i18n), offline normal state, PanicStop-safe (pure state).
"""

from __future__ import annotations

import threading
import time
from typing import Any, Callable, Dict, List, Optional


# alert kinds -> icon + priority (higher = more intrusive)
ALERT_KINDS = {
    "timer_expired": ("timer-done", 3),
    "alarm": ("alarm", 3),
    "prayer_adhan": ("prayer", 2),
    "error": ("error", 2),
    "battery_low": ("battery", 1),
    "info": ("info", 1),
}


class VisualAlertEngine:
    """Alert state machine + live caption bar (pure UI state)."""

    def __init__(self, lang: str = "de") -> None:
        self.lang = lang
        self._lock = threading.Lock()
        self._active_alerts: List[Dict[str, Any]] = []
        self._captions: List[Dict[str, Any]] = []
        self._caption_seq = 0
        self._alert_seq = 0
        self._voice_bound = False

    # ------------------------------------------------------------------
    # live captions (all spoken TTS mirrored here)
    # ------------------------------------------------------------------
    def bind_voice(self, voice: Any) -> bool:
        """Wrap the injected AccessibilityVoiceEngine.announce so every
        spoken utterance also appears in the caption bar (idempotent)."""
        if voice is None or self._voice_bound:
            return False
        original = getattr(voice, "announce", None)
        if not callable(original):
            return False
        engine = self

        def captioning_announce(text: Any, *args: Any, **kwargs: Any) -> Any:
            text_str = str(text)
            engine.caption(text_str, earcon=kwargs.get("earcon"))
            return original(text, *args, **kwargs)

        voice.announce = captioning_announce  # type: ignore[method-assign]
        self._voice_bound = True
        return True

    def caption(self, text: str, earcon: Optional[str] = None) -> Dict[str, Any]:
        """Append one caption line (kept short, big-font rendering)."""
        with self._lock:
            self._caption_seq += 1
            entry = {"seq": self._caption_seq, "text": str(text)[:300],
                     "earcon": earcon, "ts": time.time()}
            self._captions.append(entry)
            # keep last 8 lines (screen-space discipline on 800x1280)
            self._captions = self._captions[-8:]
        return entry

    def captions(self, last_n: int = 8) -> List[Dict[str, Any]]:
        n = max(1, min(int(last_n), 8))
        with self._lock:
            return list(self._captions[-n:])

    # ------------------------------------------------------------------
    # full-screen alerts
    # ------------------------------------------------------------------
    def alert(self, kind: str, message: str,
              lang: Optional[str] = None) -> Dict[str, Any]:
        if kind not in ALERT_KINDS:
            raise ValueError(f"kind must be one of {sorted(ALERT_KINDS)}")
        icon, priority = ALERT_KINDS[kind]
        with self._lock:
            self._alert_seq += 1
            entry = {"seq": self._alert_seq, "kind": kind, "icon": icon,
                     "priority": priority, "message": str(message)[:200],
                     "lang": lang or self.lang, "ts": time.time(),
                     "pulse_fullscreen": priority >= 2}
            self._active_alerts.append(entry)
            self._active_alerts.sort(key=lambda a: (-a["priority"], -a["seq"]))
        return entry

    def dismiss(self, seq: int) -> bool:
        with self._lock:
            before = len(self._active_alerts)
            self._active_alerts = [a for a in self._active_alerts
                                   if a["seq"] != int(seq)]
            return len(self._active_alerts) < before

    def dismiss_all(self) -> int:
        with self._lock:
            n = len(self._active_alerts)
            self._active_alerts.clear()
            return n

    def active(self) -> List[Dict[str, Any]]:
        with self._lock:
            return list(self._active_alerts)

    def top_alert(self) -> Optional[Dict[str, Any]]:
        with self._lock:
            return self._active_alerts[0] if self._active_alerts else None

    # ------------------------------------------------------------------
    # UI payload for the kiosk shell
    # ------------------------------------------------------------------
    def ui_payload(self) -> Dict[str, Any]:
        from modules import i18n
        with self._lock:
            caps = list(self._captions[-6:])
        top = self.top_alert()
        return {
            "captions": caps,
            "caption_title": i18n.t("caption.speaking", self.lang),
            "top_alert": top,
            "alert_count": len(self.active()),
            "fullscreen_pulse": bool(top and top.get("pulse_fullscreen")),
        }
