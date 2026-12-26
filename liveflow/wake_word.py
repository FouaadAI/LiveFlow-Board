"""Wake word gate: transcript fuzzy matching + optional GPIO push-to-talk."""
from __future__ import annotations

import difflib
import logging
import time

log = logging.getLogger("liveflow.wake")

_UMLAUT_MAP = str.maketrans({
    "ä": "a", "ö": "o", "ü": "u", "ß": "s",
    "Ä": "a", "Ö": "o", "Ü": "u",
})


def normalize(text: str) -> str:
    if not text:
        return ""
    lower = text.lower()
    no_umlaut = lower.translate(_UMLAUT_MAP)
    return " ".join(no_umlaut.split())


def wake_matches(text: str, phrase: str = "hey liveflow", min_ratio: float = 0.62) -> bool:
    """Fuzzy transcript match: 'he live flow', 'hey life flow' etc. count."""
    normalized = normalize(text)
    target = normalize(phrase)
    if not normalized or not target:
        return False
    ratio = difflib.SequenceMatcher(None, normalized, target).ratio()
    if ratio >= min_ratio:
        return True
    # substring for exact multiword match robustness
    return target in normalized


class WakeGate:
    """Open gate after hearing the wake phrase; stays open for a window."""

    def __init__(self, phrase: str = "hey liveflow", fuzzy: float = 0.62, window_s: int = 120):
        if window_s <= 0:
            raise ValueError("window_s must be positive")
        self.phrase = phrase
        self.fuzzy = fuzzy
        self.window_s = window_s
        self._open_until: float = 0.0

    @property
    def is_open(self) -> bool:
        return time.monotonic() < self._open_until

    def check(self, transcript: str, now: float | None = None) -> bool:
        """True = dispatch this transcript (wake heard now or gate already open)."""
        now = time.monotonic() if now is None else now
        if self.is_open:
            # gate open: refresh and dispatch
            self._open_until = now + self.window_s
            return True
        if wake_matches(transcript, self.phrase, self.fuzzy):
            self._open_until = now + self.window_s
            log.info("Wake-Wort erkannt: %r", transcript)
            return True
        return False

    def close(self) -> None:
        self._open_until = 0.0


class ButtonListener:
    """Optional GPIO push-to-talk (mode 'button'). Requires gpiozero on the Pi."""

    def __init__(self, pin: int = 17):
        self.pin = pin
        self._pressed: bool = False
        self._listener = None

    def start(self) -> bool:
        try:
            from gpiozero import Button
            self._listener = Button(self.pin, hold_time=0.1, pull_up=True)
            self._listener.when_pressed = self._press
            self._listener.when_released = self._release
            return True
        except Exception as exc:  # ImportError on dev machine OR PermissionError on Pi
            log.warning("GPIO button nicht verfügbar (%s) – Modus 'button' ohne Button", exc)
            return False

    def _press(self) -> None:
        self._pressed = True

    def _release(self) -> None:
        self._pressed = False

    @property
    def pressed(self) -> bool:
        return self._pressed

    def stop(self) -> None:
        if self._listener is not None:
            try:
                self._listener.close()
            except Exception:
                pass
            self._listener = None
