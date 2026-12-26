"""LiveFlow OS - modules/reading_ruler.py

Phase 8: Lesehilfe & Reizarm-Modus (Reading Ruler & Low-Stimulation).

  - Toggleable reading ruler: line/sentence focus with darkened surroundings
    (position in percent of the 800x1280 viewport, step granularity).
  - Slow read-aloud mode in reader/recipes/notes: TTS rate 0.75x.
  - One-step low-stimulation focus mode: hide all non-essential UI.

Pure UI state (no DB); i18n parity; stdlib only.
"""

from __future__ import annotations

import threading
from typing import Any, Dict, Optional

SLOW_RATE = 0.75
NORMAL_RATE = 1.0
RULER_STEP_PCT = 5.0          # one ruler step = 5 % of viewport height
RULER_HEIGHT_PCT = 12.0       # visible focus window height


class ReadingRuler:
    """Ruler position + low-stimulation focus + slow-rate state."""

    def __init__(self, view_height_px: int = 1280) -> None:
        if not isinstance(view_height_px, int) or view_height_px <= 0:
            raise ValueError("view_height_px must be positive int")
        self.view_height_px = view_height_px
        self._lock = threading.Lock()
        self._enabled = False
        self._position_pct = 20.0          # top of the focus window
        self._slow_rate = False
        self._low_stimulation = False

    # ------------------------------------------------------------------
    @staticmethod
    def _clamp_pct(v: float) -> float:
        return max(0.0, min(100.0 - RULER_HEIGHT_PCT, v))

    def toggle(self) -> Dict[str, Any]:
        with self._lock:
            self._enabled = not self._enabled
            return {"enabled": self._enabled}

    @property
    def enabled(self) -> bool:
        with self._lock:
            return self._enabled

    def _ui_state_locked(self) -> Dict[str, Any]:
        # caller must hold self._lock
        top_px = round(self.view_height_px * self._position_pct / 100.0)
        h_px = round(self.view_height_px * RULER_HEIGHT_PCT / 100.0)
        return {"enabled": self._enabled, "top_px": top_px,
                "height_px": h_px, "position_pct": self._position_pct}

    def step(self, direction: Optional[str]) -> Dict[str, Any]:
        """Move the ruler one step up/down (voice: 'tiefer'/'hoeher')."""
        with self._lock:
            if not self._enabled:
                return {"ok": False, "reason": "ruler_disabled"}
            d = (direction or "").casefold()
            if d in ("down", "tiefer", "أدنى", "abajo"):
                self._position_pct = self._clamp_pct(
                    self._position_pct + RULER_STEP_PCT)
            elif d in ("up", "hoeher", "höher", "أعلى", "arriba"):
                self._position_pct = self._clamp_pct(
                    self._position_pct - RULER_STEP_PCT)
            else:
                raise ValueError("direction must be 'up'/'down'")
            return {"ok": True, **self._ui_state_locked()}

    def ui_state(self) -> Dict[str, Any]:
        with self._lock:
            return self._ui_state_locked()

    # ------------------------------------------------------------------
    def set_slow_rate(self, slow: Optional[bool] = None) -> Dict[str, Any]:
        with self._lock:
            self._slow_rate = (not self._slow_rate) if slow is None else bool(slow)
            return {"slow_rate": self._slow_rate,
                    "tts_rate": SLOW_RATE if self._slow_rate else NORMAL_RATE}

    @property
    def tts_rate(self) -> float:
        with self._lock:
            return SLOW_RATE if self._slow_rate else NORMAL_RATE

    # ------------------------------------------------------------------
    def set_low_stimulation(self, on: Optional[bool] = None) -> Dict[str, Any]:
        """One-step focus mode: hide decorations/animations/discoveries."""
        with self._lock:
            self._low_stimulation = (not self._low_stimulation) \
                if on is None else bool(on)
            return {"low_stimulation": self._low_stimulation}

    @property
    def low_stimulation(self) -> bool:
        with self._lock:
            return self._low_stimulation

    def css_overrides(self) -> Dict[str, Any]:
        """Style payload the kiosk shell injects when active."""
        st = self.ui_state()
        out: Dict[str, Any] = {
            "tts_rate": self.tts_rate,
        }
        if st["enabled"]:
            out["ruler"] = st
            out["dim_above_below"] = True
        if self.low_stimulation:
            out["hide_selectors"] = [".decor", ".animation", ".discovery",
                                     ".promo", ".extra-tiles"]
            out["static_ui"] = True
        return out
