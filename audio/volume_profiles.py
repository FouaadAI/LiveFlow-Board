"""LiveFlow OS - audio/volume_profiles.py

Per-channel volume profiles (Phase 2b, item 3) + flexible comfort control
(Phase 11: relative/absolute voice+touch volume without extra hardware keys).

Three exactly-named channels (workflow.md §2b / ptompt.md §2b):
  system_tts        - voice output / Piper
  media_quran_books - recitation, e-books, clips
  alarm_prayer      - alarms, adhan, prayer times, timer end signal

VolumeManager keeps a 0-100 level per channel (persistable via
to_dict()/from_dict()); get_effective_gain(channel, context) converts a
level to a float gain [0..1], applies context damping (e.g. TTS at 60%
while media plays) and clamps everything to the MASTER_GAIN_CAP hard
ceiling of 0.95 protecting the 2x 1 W/8 Ohm speakers from clipping.

Phase 11 additions (voice/touch comfort, all deterministic and clamped):
  - step_channel / set_channel_level: relative (coarse +5, fine +2) and
    absolute 0..100 changes with hard clamping; a muted channel stores its
    previous level and reports level 0 until unmuted
  - mute / unmute / toggle_mute / is_muted: per-channel mute switch that
    NEVER loses the underlying level (restore-on-unmute)
  - active_channel: context-driven default target when a voice command
    does not name a channel (media playing -> media, else system_tts)
  - adjust: one-call voice-command surface returning a quiet, caption-
    friendly report (spoken feedback is rendered by the caller via i18n)
"""

from __future__ import annotations
import threading
from typing import Any, Callable, Dict, Optional

CHANNELS = ("system_tts", "media_quran_books", "alarm_prayer")

SYSTEM_TTS = "system_tts"
MEDIA_QURAN_BOOKS = "media_quran_books"
ALARM_PRAYER = "alarm_prayer"

# Hard ceiling for every computed gain (95%)
MASTER_GAIN_CAP = 0.95

# Step widths (Phase 11): fine = "ein bisschen", coarse = standard/deutlich
STEP_FINE = 2
STEP_COARSE = 15

# soft boundary: a muted channel reports level 0 in gains;
# the stored level survives unmute (restore-on-unmute)

# Context damping factors: channel -> damping while context flag is active
# Example contract: TTS is dipped to 60% while media is playing.
CONTEXT_DAMPING: Dict[str, Dict[str, float]] = {
    SYSTEM_TTS: {"media_active": 0.60},
}

_VALID_LEVEL_RANGE = range(0, 101)


class VolumeManager:
    """Per-channel 0-100 volume levels with context-aware effective gains."""

    def __init__(self, levels: Optional[Dict[str, int]] = None,
                 master_enabled: bool = True,
                 clock: Optional[Callable[[], float]] = None) -> None:
        self._lock = threading.Lock()
        self._levels: Dict[str, int] = dict(CHANNEL_DEFAULTS)
        self.master_enabled = bool(master_enabled)
        self._muted: Dict[str, bool] = {c: False for c in CHANNELS}
        self._last_change: Dict[str, float] = {c: 0.0 for c in CHANNELS}
        self._clock = clock or (lambda: 0.0)
        if levels:
            self.set_levels(levels)

    # ------------------------------------------------------------------
    # level handling
    # ------------------------------------------------------------------
    def set_level(self, channel: str, level: int) -> None:
        """Set one channel level; validates channel AND range 0-100."""
        self.set_channel_level(channel, int(level))

    def set_channel_level(self, channel: str, level: int) -> Dict[str, Any]:
        """Absolute level set (clamped 0..100, mute-aware)."""
        if channel not in CHANNELS:
            raise ValueError(f"unknown channel '{channel}', expected one of {CHANNELS}")
        if not isinstance(level, int) or isinstance(level, bool):
            raise ValueError(f"level must be int 0-100, got {type(level).__name__}")
        if level not in _VALID_LEVEL_RANGE:
            raise ValueError(f"level must be 0-100, got {level}")
        with self._lock:
            self._levels[channel] = level
            self._last_change[channel] = self._clock()
        return {"ok": True, "channel": channel, "level": self.get_channel_level(channel)}

    def set_levels(self, levels: Dict[str, int]) -> None:
        """Bulk-set; validates each entry (all-or-nothing, atomic)."""
        if not isinstance(levels, dict):
            raise ValueError("levels must be a dict")
        validated: Dict[str, int] = {}
        for channel, level in levels.items():
            if channel not in CHANNELS:
                raise ValueError(f"unknown channel '{channel}', expected one of {CHANNELS}")
            if not isinstance(level, int) or isinstance(level, bool):
                raise ValueError(f"level for '{channel}' must be int 0-100")
            if level not in _VALID_LEVEL_RANGE:
                raise ValueError(f"level for '{channel}' must be 0-100, got {level}")
            validated[channel] = level
        with self._lock:
            self._levels.update(validated)
            for channel in validated:
                self._last_change[channel] = self._clock()

    def get_level(self, channel: str) -> int:
        return self.get_channel_level(channel)

    def get_channel_level(self, channel: str) -> int:
        """Reported level: 0 while muted, stored level otherwise."""
        if channel not in CHANNELS:
            raise ValueError(f"unknown channel '{channel}', expected one of {CHANNELS}")
        with self._lock:
            if self._muted[channel]:
                return 0
            return self._levels[channel]

    # ------------------------------------------------------------------
    # Phase 11: relative steps + mute + active channel
    # ------------------------------------------------------------------
    def step_channel(self, channel: str, direction: str,
                     strength: str = "coarse") -> Dict[str, Any]:
        """Relative step: direction up|down, strength fine|coarse|strong
        (strong = 3 coarse steps, still clamped 0..100; works while muted,
        an up-step revives sound)."""
        if channel not in CHANNELS:
            raise ValueError(f"unknown channel '{channel}', expected one of {CHANNELS}")
        direction_n = (direction or "").strip().casefold()
        if direction_n not in ("up", "down"):
            raise ValueError("direction must be 'up' or 'down'")
        strength_n = (strength or "coarse").strip().casefold()
        if strength_n not in ("fine", "coarse", "strong"):
            raise ValueError("strength must be 'fine', 'coarse' or 'strong'")
        if strength_n == "fine":
            steps, one_step = 1, STEP_FINE
        elif strength_n == "strong":
            steps, one_step = 3, STEP_COARSE
        else:
            steps, one_step = 1, STEP_COARSE
        with self._lock:
            current = self._levels[channel]
            muted = self._muted[channel]
            delta = one_step * steps
            if direction_n == "up":
                new = min(100, current + delta)
                if muted and new > 0:
                    self._muted[channel] = False       # up-step revives sound
            else:
                new = max(0, current - delta)
            self._levels[channel] = new
            self._last_change[channel] = self._clock()
        return {"ok": True, "channel": channel, "level": self.get_channel_level(channel),
                "direction": direction_n, "strength": strength_n,
                "changed_by": delta}

    def mute(self, channel: str) -> Dict[str, Any]:
        """Mute one channel (level stored, reported 0)."""
        if channel not in CHANNELS:
            raise ValueError(f"unknown channel '{channel}', expected one of {CHANNELS}")
        with self._lock:
            self._muted[channel] = True
            self._last_change[channel] = self._clock()
        return {"ok": True, "channel": channel, "muted": True,
                "level": self.get_channel_level(channel)}

    def unmute(self, channel: str) -> Dict[str, Any]:
        if channel not in CHANNELS:
            raise ValueError(f"unknown channel '{channel}', expected one of {CHANNELS}")
        with self._lock:
            self._muted[channel] = False
            self._last_change[channel] = self._clock()
        return {"ok": True, "channel": channel, "muted": False,
                "level": self.get_channel_level(channel)}

    def toggle_mute(self, channel: str) -> Dict[str, Any]:
        return self.unmute(channel) if self.is_muted(channel) else self.mute(channel)

    def is_muted(self, channel: str) -> bool:
        if channel not in CHANNELS:
            raise ValueError(f"unknown channel '{channel}', expected one of {CHANNELS}")
        with self._lock:
            return self._muted[channel]

    def active_channel(self, context: Optional[Dict[str, Any]] = None) -> str:
        """Default target for un-targeted voice commands: media while media
        is playing, otherwise system_tts. alarm_prayer is NEVER auto-
        targeted (alarm volume is deliberate, not 'lauter/leiser')."""
        context = context or {}
        if context.get("media_active"):
            return MEDIA_QURAN_BOOKS
        return SYSTEM_TTS

    def adjust(self, channel: str, action: str,
               value: Optional[int] = None, strength: str = "coarse",
               context: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
        """One-call voice surface: action set|up|down|mute|unmute|toggle.
        Returns a quiet report for caption/dezent-UI rendering."""
        if channel not in CHANNELS:
            raise ValueError(f"unknown channel '{channel}', expected one of {CHANNELS}")
        action_n = (action or "").strip().casefold()
        if action_n == "set":
            if not isinstance(value, int) or isinstance(value, bool):
                raise ValueError("action 'set' requires int 0..100")
            res = self.set_channel_level(channel, value)
        elif action_n in ("up", "down"):
            res = self.step_channel(channel, action_n, strength)
        elif action_n == "mute":
            res = self.mute(channel)
        elif action_n == "unmute":
            res = self.unmute(channel)
        elif action_n == "toggle":
            res = self.toggle_mute(channel)
        else:
            raise ValueError("action must be set|up|down|mute|unmute|toggle")
        res["action"] = action_n
        res["muted"] = self.is_muted(channel)
        return res

    def all_levels(self) -> Dict[str, Any]:
        with self._lock:
            out = {}
            for c in CHANNELS:
                out[c] = {"level": 0 if self._muted[c] else self._levels[c],
                          "muted": self._muted[c]}
        return out

    def get_effective_gain(self, channel: str,
                           context: Optional[Dict[str, Any]] = None) -> float:
        """Compute the effective linear gain [0..0.95] for one channel.

        context: optional flags dict, e.g. {'media_active': True} dips TTS.
        Unknown context flags are ignored (forward compatible).
        """
        if channel not in CHANNELS:
            raise ValueError(f"unknown channel '{channel}', expected one of {CHANNELS}")
        context = context or {}
        if not isinstance(context, dict):
            raise ValueError("context must be a dict or None")
        with self._lock:
            level = self._levels[channel]
            muted = self._muted[channel]
        if muted:
            return 0.0
        gain = level / 100.0
        for flag, factor in CONTEXT_DAMPING.get(channel, {}).items():
            if context.get(flag):
                gain *= factor
        if not self.master_enabled:
            gain = 0.0
        # master hard cap on every computed gain, never above 0.95
        return min(gain, MASTER_GAIN_CAP)

    # ------------------------------------------------------------------
    # persistence
    # ------------------------------------------------------------------
    def to_dict(self) -> Dict[str, int]:
        with self._lock:
            return dict(self._levels)

    def to_persistable(self) -> str:
        """Compact JSON string for user_profile / settings storage."""
        import json
        return json.dumps(self.to_dict(), sort_keys=True,
                          separators=(",", ":"))

    @classmethod
    def from_dict(cls, data: Optional[Dict[str, int]],
                  **kwargs: Any) -> "VolumeManager":
        """Build a manager from a stored dict; invalid entries raise ValueError."""
        return cls(levels=data, **kwargs)

    def describe(self) -> Dict[str, Any]:
        return {"channels": self.all_levels(),
                "master_cap": MASTER_GAIN_CAP,
                "master_enabled": self.master_enabled}


# Default levels: speech clearly audible, media comfortable, alarms full
CHANNEL_DEFAULTS: Dict[str, int] = {
    SYSTEM_TTS: 80,
    MEDIA_QURAN_BOOKS: 70,
    ALARM_PRAYER: 100,
}
