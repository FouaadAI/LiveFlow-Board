"""LiveFlow OS - ui/theme.py

Theme engine (Phase 2b, item 1 + Phase 4 extension): light/dark/auto/high_
contrast design modes with eye-friendly Mushaf reading variants (parchment
"paper" tones by day, warm-amber on near-black at night) and the three
font-scale accessibility sets (16 / 20 / 25.6 px base) per
liveflow_os_reference.md §3b/§3d.

Contract:
  - LIGHT / DARK / THEME_HIGH_CONTRAST ThemeSpec instances describe every
    color surface the UI needs.
  - resolve_theme(mode, now_time, light_sensor_lux) -> 'light' | 'dark' |
    'high_contrast'
    ('auto' follows the clock: dark before 08:00 / after 19:00; an ambient
    lux reading can override, but a dark night scene only yields to a
    genuinely bright room; 'high_contrast' always resolves to itself -
    accessibility overrides the clock).
  - css_font_scale(scale) / css_font_scale_set() emit the font-size CSS
    variable sets for 'normal' (16 px), 'large' (20 px) and 'xl' (25.6 px).
  - Themes are persistable as a plain string (to_persistable/from_persistable)
    so user_profile.theme_mode / snapshots can store them without extra files.
  - apply_to_css_vars() emits a CSS custom-property block for the Phase-4
    web UI. No file persistence happens at this layer.
"""

from __future__ import annotations

import json
from dataclasses import asdict, dataclass, field
from typing import Dict, Optional

AUTO = "auto"
LIGHT = "light"
DARK = "dark"
HIGH_CONTRAST = "high_contrast"
VALID_MODES = (LIGHT, DARK, AUTO)

# font-scale base px sizes (Phase 4 XL accessibility mode)
FONT_SCALE_NORMAL = 16.0
FONT_SCALE_LARGE = 20.0
FONT_SCALE_XL = 25.6
FONT_SCALE_BASE_PX = {"normal": FONT_SCALE_NORMAL,
                      "large": FONT_SCALE_LARGE,
                      "xl": FONT_SCALE_XL}

# Auto-switching day window (local device hours)
DAY_START_HOUR = 8    # dark until 08:00
DAY_END_HOUR = 19     # dark again from 19:00

# Ambient-light overrides for 'auto' (lux).
# Night stays dark unless the room is really bright (screen glare).
NIGHT_BRIGHT_LUX = 400.0
# Day stays light unless the room is really dim (screen glare).
DAY_DIM_LUX = 50.0

CODE_FONT_STACK_LIGHT = "'JetBrains Mono', 'Cascadia Mono', 'DejaVu Sans Mono', monospace"
CODE_FONT_STACK_DARK = "'JetBrains Mono', 'Fira Code', 'DejaVu Sans Mono', monospace"


@dataclass(frozen=True)
class ThemeSpec:
    """Complete color specification for one design mode."""
    name: str
    bg: str
    surface: str
    text: str
    muted: str
    accent: str
    # Mushaf/Quran reading variants (never tinted by the global theme by
    # default: paper tones are the standard, night variant only on user choice)
    mushaf_paper: Dict[str, str] = field(default_factory=dict)
    mushaf_night: Dict[str, str] = field(default_factory=dict)
    code_font_stack: str = CODE_FONT_STACK_LIGHT
    # optional per-theme extras (e.g. thick focus outlines on high contrast);
    # safe to round-trip because every value is a plain string
    extras: Dict[str, str] = field(default_factory=dict)

    def to_persistable(self) -> str:
        """Serialize the whole spec to a compact JSON string (DB-safe)."""
        return json.dumps({"theme": asdict(self)}, ensure_ascii=False,
                          separators=(",", ":"), sort_keys=True)

    @classmethod
    def from_persistable(cls, raw: str) -> "ThemeSpec":
        """Rebuild a ThemeSpec from to_persistable() output.

        Raises ValueError on malformed input (never silently half-builds).
        """
        if not isinstance(raw, str) or not raw.strip():
            raise ValueError("theme payload must be a non-empty string")
        try:
            data = json.loads(raw)
        except json.JSONDecodeError as exc:
            raise ValueError(f"malformed theme payload: {exc}") from exc
        spec = data.get("theme") if isinstance(data, dict) else None
        if not isinstance(spec, dict):
            raise ValueError("theme payload missing 'theme' object")
        required = ("name", "bg", "surface", "text", "muted", "accent")
        for key in required:
            if not isinstance(spec.get(key), str):
                raise ValueError(f"theme field '{key}' missing or wrong type")
        for key in ("mushaf_paper", "mushaf_night"):
            val = spec.get(key) or {}
            if not isinstance(val, dict) or not all(
                    isinstance(k, str) and isinstance(v, str) for k, v in val.items()):
                raise ValueError(f"theme field '{key}' must map strings to strings")
        # forward-compat: optional extras (high-contrast focus outlines, ...)
        extras = spec.get("extras") or {}
        if not isinstance(extras, dict) or not all(
                isinstance(k, str) and isinstance(v, str) for k, v in extras.items()):
            raise ValueError("theme field 'extras' must map strings to strings")
        return cls(
            name=spec["name"], bg=spec["bg"], surface=spec["surface"],
            text=spec["text"], muted=spec["muted"], accent=spec["accent"],
            mushaf_paper=dict(spec.get("mushaf_paper") or {}),
            mushaf_night=dict(spec.get("mushaf_night") or {}),
            code_font_stack=str(spec.get("code_font_stack")
                                or CODE_FONT_STACK_LIGHT),
            extras=dict(extras),
        )

    def apply_to_css_vars(self) -> str:
        """Render the spec as a :root CSS custom-property block."""
        lines = [
            ":root {",
            f"  --bg: {self.bg};",
            f"  --surface: {self.surface};",
            f"  --text: {self.text};",
            f"  --muted: {self.muted};",
            f"  --accent: {self.accent};",
        ]
        for key, val in sorted(self.mushaf_paper.items()):
            lines.append(f"  --mushaf-paper-{key.replace('_', '-')}: {val};")
        for key, val in sorted(self.mushaf_night.items()):
            lines.append(f"  --mushaf-night-{key.replace('_', '-')}: {val};")
        lines.append(f"  --code-font-stack: {self.code_font_stack};")
        lines.append("}")
        return "\n".join(lines)


THEME_LIGHT = ThemeSpec(
    name="light",
    bg="#faf6ec",        # warm parchment-tinted page
    surface="#ffffff",
    text="#2c2620",
    muted="#8a8177",
    accent="#b4842e",    # restrained amber accent
    mushaf_paper={
        "bg": "#f5ecd7",
        "ink": "#3b2f1e",
        "accent": "#8a6d3b",
        "muted": "#a08b62",
        "border": "#e3d5b3",
    },
    mushaf_night={
        "bg": "#0d0b08",
        "ink": "#ffb547",   # warm amber on near-black
        "accent": "#ffd28f",
        "muted": "#8a6d3b",
        "border": "#2a231a",
    },
    code_font_stack=CODE_FONT_STACK_LIGHT,
)

THEME_DARK = ThemeSpec(
    name="dark",
    bg="#14161a",
    surface="#1e2126",
    text="#e8e4dd",
    muted="#9a958c",
    accent="#d9a441",
    mushaf_paper={
        "bg": "#f5ecd7",
        "ink": "#3b2f1e",
        "accent": "#8a6d3b",
        "muted": "#a08b62",
        "border": "#e3d5b3",
    },
    mushaf_night={
        "bg": "#0d0b08",
        "ink": "#ffb547",
        "accent": "#ffd28f",
        "muted": "#8a6d3b",
        "border": "#2a231a",
    },
    code_font_stack=CODE_FONT_STACK_DARK,
)


def _parse_hour(now_time: Optional[str]) -> int:
    """Extract the hour-of-day from 'HH:MM', 'HH:MM:SS' or an ISO string."""
    if now_time is None:
        from datetime import datetime
        return datetime.now().hour
    text = str(now_time).strip()
    if not text:
        raise ValueError("now_time must be a non-empty time string or None")
    # ISO timestamps: take the time part after 'T' if present
    candidate = text.split("T", 1)[-1].split("Z", 1)[0] if "T" in text else text
    parts = candidate.split(":")
    if len(parts) < 2:
        raise ValueError(f"cannot parse time '{text}' (expected HH:MM)")
    try:
        return int(parts[0])
    except ValueError as exc:
        raise ValueError(f"cannot parse hour from '{text}'") from exc


# ---------------------------------------------------------------------------
# Phase 4: high-contrast accessibility theme + font scales
# ---------------------------------------------------------------------------

THEME_HIGH_CONTRAST = ThemeSpec(
    name="high_contrast",
    bg="#000000",                 # pure black background (max contrast)
    surface="#111111",
    text="#ffffff",               # pure white text
    muted="#e6e6e6",
    accent="#ffe600",             # yellow accent (WCAG AAA on black)
    mushaf_paper={                 # unchanged: sacred text stays paper-toned
        "bg": "#f5ecd8",
        "ink": "#4a3b1a",
        "accent": "#8a6d3b",
        "muted": "#a08b62",
        "border": "#e3d5b3",
    },
    mushaf_night={
        "bg": "#0d1210",
        "ink": "#d8c690",
        "accent": "#ffe600",
        "muted": "#8a6d3b",
        "border": "#2a231a",
    },
    code_font_stack=CODE_FONT_STACK_DARK,
    extras={
        "focus-outline-width": "3px",      # thick focus outline everywhere
        "focus-outline-color": "#ffe600",
        "focus-outline-style": "solid",
        "focus-outline-offset": "2px",
    },
)

THEMES: Dict[str, ThemeSpec] = {"light": THEME_LIGHT, "dark": THEME_DARK,
                                "high_contrast": THEME_HIGH_CONTRAST}


def resolve_theme(mode: str,
                  now_time: Optional[str] = None,
                  light_sensor_lux: Optional[float] = None) -> str:
    """Map a user-selected mode onto a concrete theme name.

    mode: 'light' | 'dark' | 'auto' | 'high_contrast'
    now_time: optional 'HH:MM[:SS]' or ISO timestamp; defaults to "now".
    light_sensor_lux: optional ambient reading in lux.

    Auto rules: before 08:00 / after 19:00 it is night -> dark unless the
    lux sensor reports a genuinely bright room (>= NIGHT_BRIGHT_LUX), in
    which case light wins so the screen stays legible in daylight. During
    the day window -> light unless the room is really dark (<= DAY_DIM_LUX).
    'high_contrast' is an accessibility override: it always resolves to
    itself without consulting the clock/sensor.
    Missing sensor data behaves like "no override".
    """
    if not isinstance(mode, str):
        raise ValueError(f"theme mode must be a string, got {type(mode).__name__}")
    mode = mode.strip().lower().replace("-", "_").replace(" ", "_")
    if mode == HIGH_CONTRAST:
        return HIGH_CONTRAST
    if mode not in VALID_MODES:
        raise ValueError(f"unknown theme mode '{mode}', "
                         f"expected one of {VALID_MODES + (HIGH_CONTRAST,)}")
    if mode != AUTO:
        return mode

    hour = _parse_hour(now_time)
    is_night = (hour < DAY_START_HOUR) or (hour >= DAY_END_HOUR)

    lux: Optional[float] = None
    if light_sensor_lux is not None:
        lux = float(light_sensor_lux)
        if lux < 0:
            raise ValueError("light_sensor_lux must be >= 0")

    if is_night:
        if lux is not None and lux >= NIGHT_BRIGHT_LUX:
            return "light"
        return "dark"
    if lux is not None and lux <= DAY_DIM_LUX:
        return "dark"
    return "light"


def css_font_scale(scale: str) -> Dict[str, object]:
    """CSS variable set for one named font scale (Phase 4 accessibility).

    scale: 'normal' -> 16 px base, 'large' -> 20 px, 'xl' -> 25.6 px.
    Derived sizes: body x1.0625, heading x1.25, pill x0.875.
    Raises ValueError for unknown names (never silently coerces).
    """
    if not isinstance(scale, str):
        raise ValueError(f"font scale must be a string, got {type(scale).__name__}")
    normalized = scale.strip().lower()
    if normalized not in FONT_SCALE_BASE_PX:
        raise ValueError(f"unknown font scale '{scale}', "
                         f"expected one of {sorted(FONT_SCALE_BASE_PX)}")
    base = FONT_SCALE_BASE_PX[normalized]
    return {
        "scale": normalized,
        "base_px": base,
        "vars": {
            "font-base": f"{base:g}px",
            "font-body": f"{round(base * 1.0625, 2):g}px",
            "font-heading": f"{round(base * 1.25, 2):g}px",
            "font-control": f"{round(base * 1.0625, 2):g}px",
            "font-pill": f"{round(base * 0.875, 2):g}px",
        },
    }


def css_font_scale_set() -> Dict[str, Dict[str, object]]:
    """All three font scales in one dict (kiosk-shell CSS emission)."""
    return {name: css_font_scale(name)
            for name in ("normal", "large", "xl")}
