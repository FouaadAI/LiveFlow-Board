"""LiveFlow OS - ui/svg_visuals.py

Phase 14: deterministische, rein lokale SVG-Grafik-Generierung (systemweite
visuelle Aufwertung "Visual Step-by-Step & Custom SVG Graphics").

Verbindliche Regeln:
  1. 100 % OFFLINE: every SVG is computed from pure Python (no assets, no
     network, no external image files); identical inputs -> identical
     output bytes (deterministic: key-sorted attributes, fixed precision).
  2. Optimised for the 800x1280 display; theme-aware for LIGHT / DARK /
     AUTO / high_contrast (resolved theme decides the palette) and font
     scales normal / large / xl (base px 16 / 20 / 25.6 like ui/theme.py).
  3. LTR/RTL: arrow/step direction mirrors via `flow_dir` (rtl flows
     right->left); text_dir is returned for the caller's dir= handling.
  4. Pure functions (stdlib only, no side effects); every generator takes
     plain dicts/lists - UI routes validate the input before calling.

Generators (all returning {"svg": str, "svg_kind": kind, ...}):
  - step_flow(): numbered step circles with arrows (health/cooking/scribe)
  - progress_ring(): donut progress ring + pct (timers, cook steps)
  - pictogram(): recipe/step pictograms (cut, heat, stir, rest, chill...)
  - timer_bar(): linear cooking timer bar with segments
  - exercise_frame(): exercise start/move/hold frames (stick-figure-ish
    geometry, joint-safety marker, breath marker, sit/stand variant)
  - trace_guide(): handwriting guide lines with start dot, arrows and
    numbered stroke order (latin + arabic aware, mirroring for RTL)
  - nutrition_badges(): calorie/protein badge pair (estimated marker)
  - compass_qibla(): prayer compass with qibla bearing needle
  - reward_progress(): kids star/reward progress row
  - alert_glyph(): visual-alert glyph blocks (timer/alarm/error...)
  - ruler_guide(): reading-ruler focus window on a viewport preview
  - quran_page_scaffold(): mushaf page scaffold frame (gate-gated)

Theme palettes are plain dicts; SVG is generated as a self-contained
<string>, escaped where user data flows in (html.escape for labels).
"""

from __future__ import annotations

import html as _html
import json
from typing import Any, Dict, List, Optional, Tuple

# ---------------------------------------------------------------------------
# constants
# ---------------------------------------------------------------------------
SVG_W, SVG_H = 720, 960           # content frame inside 800x1280 (padded)
VIEW_W, VIEW_H = 800, 1280

THEME_MODES = ("light", "dark", "auto", "high_contrast")
FONT_SCALES = {"normal": 16.0, "large": 20.0, "xl": 25.6}

PICTOGRAMS = (
    "cut", "heat", "stir", "rest", "chill", "mix", "boil", "oven", "plate",
    "timer", "protein", "calorie", "water", "steps", "breath", "chair",
    "stand", "balance", "stretch", "hold",
)

# deterministic color palettes per resolved theme
PALETTES: Dict[str, Dict[str, str]] = {
    "light": {
        "bg": "#ffffff", "surface": "#f5f5f5", "text": "#1b1b1b",
        "muted": "#6d6d6d", "accent": "#1a6fa8", "accent2": "#c9622f",
        "ok": "#2e7d32", "warn": "#b26a00", "paper": "#f5ecd8",
    },
    "dark": {
        "bg": "#101418", "surface": "#1b2129", "text": "#e8e6e0",
        "muted": "#9aa3ad", "accent": "#5fb0dd", "accent2": "#e08a55",
        "ok": "#7cc47f", "warn": "#e0a45f", "paper": "#0d1210",
    },
    "auto": {           # auto resolves to light at build time (caller may
        # pass resolved='dark'); same palette structure as light
        "bg": "#ffffff", "surface": "#f5f5f5", "text": "#1b1b1b",
        "muted": "#6d6d6d", "accent": "#1a6fa8", "accent2": "#c9622f",
        "ok": "#2e7d32", "warn": "#b26a00", "paper": "#f5ecd8",
    },
    "high_contrast": {
        "bg": "#000000", "surface": "#000000", "text": "#ffffff",
        "muted": "#dddddd", "accent": "#ffff00", "accent2": "#ffffff",
        "ok": "#00ff00", "warn": "#ffff00", "paper": "#000000",
    },
}


def _esc(text: Any) -> str:
    """html.escape for any label flowing into an SVG (XSS-safe by design)."""
    return _html.escape(str(text if text is not None else ""))


def resolve_palette(theme: str) -> str:
    """Resolve a theme mode to a concrete palette key (auto -> light)."""
    t = (theme or "light").strip().casefold()
    if t in ("high_contrast", "high-contrast"):
        return "high_contrast"
    if t == "dark":
        return "dark"
    if t == "auto":
        # the ui/theme engine decides by clock; SVG generation receives the
        # resolved mode; 'auto' falls back to the light palette deterministically
        return "light"
    return "light"


def resolve_font_px(scale: str) -> float:
    return FONT_SCALES.get((scale or "normal").strip().casefold(),
                           FONT_SCALES["normal"])


def _num(v: float) -> str:
    """Fixed 2-decimal float formatting (deterministic output)."""
    return f"{round(float(v), 2):g}"


def _svg_open(kind: str, w: int, h: int, pal_key: str, rtl: bool,
              extra: str = "") -> str:
    pal = PALETTES[pal_key]
    return (f'<svg xmlns="http://www.w3.org/2000/svg" '
            f'viewBox="0 0 {_num(w)} {_num(h)}" '
            f'role="img" data-svg-kind="{_esc(kind)}" '
            f'data-theme="{_esc(pal_key)}" data-dir="{"rtl" if rtl else "ltr"}"'
            f' data-offline="1"{(" " + extra) if extra else ""}>')


def _svg_close() -> str:
    return "</svg>"


def _text(x: float, y: float, content: str, pal: Dict[str, str],
          size: float, anchor: str = "middle", weight: str = "normal",
          fill: Optional[str] = None) -> str:
    return (f'<text x="{_num(x)}" y="{_num(y)}" text-anchor="{anchor}" '
            f'font-size="{_num(size)}" font-family="sans-serif" '
            f'font-weight="{weight}" '
            f'fill="{fill or pal["text"]}">{_esc(content)}</text>')


def _arrow(x1: float, y1: float, x2: float, y2: float,
           pal: Dict[str, str], color: Optional[str] = None) -> str:
    """Directional arrow line (mirrored by the caller for RTL)."""
    color = color or pal["muted"]
    head = 9
    dx, dy = x2 - x1, y2 - y1
    length = max(1e-6, (dx * dx + dy * dy) ** 0.5)
    ux, uy = dx / length, dy / length
    # arrowhead perpendicular
    px, py = -uy, ux
    bx, by = x2 - ux * head, y2 - uy * head
    p1 = f"{_num(bx + px * head * 0.6)},{_num(by + py * head * 0.6)}"
    p2 = f"{_num(bx - px * head * 0.6)},{_num(by - py * head * 0.6)}"
    return (f'<line x1="{_num(x1)}" y1="{_num(y1)}" x2="{_num(x2)}" '
            f'y2="{_num(y2)}" stroke="{color}" stroke-width="3" '
            f'stroke-linecap="round"/>'
            f'<polygon points="{_num(x2)},{_num(y2)} {p1} {p2}" '
            f'fill="{color}"/>')


def _circle(cx: float, cy: float, r: float, fill: str,
            stroke: str = "", width: float = 0) -> str:
    stroke_attr = f' stroke="{stroke}" stroke-width="{_num(width)}"' \
        if stroke and width else ""
    return (f'<circle cx="{_num(cx)}" cy="{_num(cy)}" r="{_num(r)}" '
            f'fill="{fill}"{stroke_attr}/>')


# ---------------------------------------------------------------------------
# generators
# ---------------------------------------------------------------------------
def step_flow(steps: List[Dict[str, Any]], theme: str = "light",
              font_scale: str = "normal", text_dir: str = "ltr",
              labels: Optional[Dict[str, str]] = None
              ) -> Dict[str, Any]:
    """Numbered step-flow diagram (horizontal band of circles + arrows).

    steps: [{"n": int, "label": str}, ...] (max 8 rendered; extra wrapped)
    labels: optional {"title": ..., "current": ...} surface texts.
    """
    pal_key = resolve_palette(theme)
    pal = PALETTES[pal_key]
    rtl = text_dir == "rtl"
    flow_dir = -1 if rtl else 1
    n = max(1, min(len(steps or []), 8))
    size = resolve_font_px(font_scale)
    y = SVG_H * 0.5
    r = 44.0
    gap = (SVG_W - 2 * 60 - 2 * r) / max(1, n - 1) if n > 1 else 0
    first_x = 60.0 + r
    parts = [_svg_open("step_flow", SVG_W, 240, pal_key, rtl)]
    title = (labels or {}).get("title", "")
    if title:
        parts.append(_text(SVG_W / 2, 46, title, pal, size * 1.25,
                           weight="bold"))
    for i, step in enumerate(steps[:8]):
        num = int(step.get("n") or i + 1)
        label = step.get("label") or ""
        x = first_x + flow_dir * i * gap
        active = bool(step.get("active"))
        circ = pal["accent"] if active else pal["surface"]
        stroke = pal["accent"] if not active else pal["text"]
        parts.append(_circle(x, y, r, circ, stroke, 3))
        parts.append(_text(x, y + size * 0.35, str(num), pal, size,
                           fill="#ffffff" if active else pal["text"],
                           weight="bold"))
        if label:
            parts.append(_text(x, y + r + size + 12, label, pal, size * 0.8,
                               fill=pal["muted"]))
        if i < n - 1:
            nx = first_x + flow_dir * (i + 1) * gap
            ax1 = x + flow_dir * r
            ax2 = nx - flow_dir * (r + 8)
            if rtl:
                ax1, ax2 = ax1, ax2   # arrow points at next (mirrored pos)
            parts.append(_arrow(ax1, y, ax2, y, pal, pal["muted"]))
    parts.append(_svg_close())
    svg = "\n".join(parts)
    return {"svg": svg, "svg_kind": "step_flow", "theme": pal_key,
            "text_dir": text_dir, "flow_dir": "rtl" if rtl else "ltr",
            "step_count": n}


def progress_ring(pct: float, theme: str = "light",
                  font_scale: str = "normal", text_dir: str = "ltr",
                  label: str = "", size_px: int = 220
                  ) -> Dict[str, Any]:
    """Donut progress ring (0..100 %) with centered pct text."""
    pal_key = resolve_palette(theme)
    pal = PALETTES[pal_key]
    size = resolve_font_px(font_scale)
    pct = max(0.0, min(100.0, float(pct)))
    w = size_px
    h = size_px
    cx = cy = w / 2.0
    r = w / 2.0 - 22
    circumference = 2 * 3.141592653589793 * r
    dash = circumference * pct / 100.0
    parts = [_svg_open("progress_ring", w, h, pal_key, text_dir == "rtl")]
    parts.append(_circle(cx, cy, r, "none", pal["surface"], 18))
    parts.append(
        f'<circle cx="{_num(cx)}" cy="{_num(cy)}" r="{_num(r)}" fill="none" '
        f'stroke="{pal["accent"]}" stroke-width="18" '
        f'stroke-linecap="round" stroke-dasharray="{_num(dash)} '
        f'{_num(circumference - dash)}" '
        f'transform="rotate(-90 {_num(cx)} {_num(cy)})"/>')
    parts.append(_text(cx, cy + size * 0.35, f"{round(pct)}%", pal,
                       size * 1.4, weight="bold"))
    if label:
        parts.append(_text(cx, cy + r + size + 14, label, pal, size * 0.85,
                           fill=pal["muted"]))
    parts.append(_svg_close())
    return {"svg": "\n".join(parts), "svg_kind": "progress_ring",
            "theme": pal_key, "text_dir": text_dir, "pct": round(pct, 1)}


def pictogram(kind: str, theme: str = "light", font_scale: str = "normal",
              text_dir: str = "ltr", label: str = "", size_px: int = 160
              ) -> Dict[str, Any]:
    """Deterministic kitchen/exercise pictogram (geometric glyph)."""
    pal_key = resolve_palette(theme)
    pal = PALETTES[pal_key]
    if kind not in PICTOGRAMS:
        raise ValueError("kind must be one of " + ",".join(PICTOGRAMS))
    size = resolve_font_px(font_scale)
    w = h = size_px
    c = pal["accent"]
    c2 = pal["accent2"]
    parts = [_svg_open("pictogram", w, h, pal_key, text_dir == "rtl")]
    cx = w / 2
    cy = h / 2 - 8
    glyph: List[str] = []
    if kind == "cut":
        glyph.append(f'<rect x="{_num(cx - 46)}" y="{_num(cy + 14)}" '
                     f'width="92" height="26" rx="8" fill="{c2}"/>')
        glyph.append(f'<line x1="{_num(cx - 10)}" y1="{_num(cy - 34)}" '
                     f'x2="{_num(cx + 38)}" y2="{_num(cy + 8)}" stroke="{c}"'
                     f' stroke-width="10" stroke-linecap="round"/>')
    elif kind == "heat":
        glyph.append(f'<path d="M {_num(cx)} {_num(cy - 40)} q 26 30 '
                     f'0 44 q -26 -14 0 44 q 30 -22 12 -48 z" fill="{c2}"/>')
    elif kind == "stir":
        glyph.append(_circle(cx, cy, 34, "none", c, 8))
        glyph.append(f'<line x1="{_num(cx + 22)}" y1="{_num(cy - 40)}" '
                     f'x2="{_num(cx - 18)}" y2="{_num(cy + 12)}" '
                     f'stroke="{c2}" stroke-width="8" stroke-linecap="round"/>')
    elif kind in ("rest", "hold"):
        glyph.append(f'<rect x="{_num(cx - 42)}" y="{_num(cy - 12)}" '
                     f'width="84" height="30" rx="15" fill="{c}"/>')
        glyph.append(f'<line x1="{_num(cx - 40)}" y1="{_num(cy + 30)}" '
                     f'x2="{_num(cx + 40)}" y2="{_num(cy + 30)}" '
                     f'stroke="{c2}" stroke-width="6" stroke-linecap="round"/>')
    elif kind == "chill":
        glyph.append(f'<path d="M {_num(cx)} {_num(cy - 42)} '
                     f'L {_num(cx)} {_num(cy + 42)} M {_num(cx - 34)} '
                     f'{_num(cy - 18)} L {_num(cx + 34)} {_num(cy + 18)} '
                     f'M {_num(cx + 34)} {_num(cy - 18)} L {_num(cx - 34)} '
                     f'{_num(cy + 18)}" stroke="{pal["accent"]}" '
                     f'stroke-width="8" stroke-linecap="round" '
                     f'fill="none"/>')
    elif kind == "mix":
        glyph.append(_circle(cx, cy, 34, "none", c, 8))
        glyph.append(_circle(cx, cy, 14, c2))
    elif kind == "boil":
        glyph.append(f'<path d="M {_num(cx - 44)} {_num(cy - 8)} '
                     f'q 44 30 88 0 l -8 34 q -36 16 -72 0 z" fill="{c}"/>')
        glyph.append(f'<path d="M {_num(cx - 12)} {_num(cy - 34)} '
                     f'q 8 10 0 20 M {_num(cx + 14)} {_num(cy - 38)} '
                     f'q 10 12 0 24" stroke="{c2}" stroke-width="6" '
                     f'fill="none" stroke-linecap="round"/>')
    elif kind == "oven":
        glyph.append(f'<rect x="{_num(cx - 46)}" y="{_num(cy - 40)}" '
                     f'width="92" height="80" rx="10" fill="none" '
                     f'stroke="{c}" stroke-width="8"/>')
        glyph.append(_circle(cx, cy, 16, c2))
    elif kind == "plate":
        glyph.append(_circle(cx, cy, 40, "none", c, 8))
        glyph.append(_circle(cx, cy, 24, "none", c2, 5))
    elif kind == "timer":
        glyph.append(_circle(cx, cy, 36, "none", c, 8))
        glyph.append(f'<line x1="{_num(cx)}" y1="{_num(cy)}" '
                     f'x2="{_num(cx)}" y2="{_num(cy - 24)}" '
                     f'stroke="{pal["text"]}" stroke-width="5" '
                     f'stroke-linecap="round"/>')
        glyph.append(f'<line x1="{_num(cx)}" y1="{_num(cx - 0)}" '
                     f'x2="{_num(cx + 18)}" y2="{_num(cy + 10)}" '
                     f'stroke="{pal["text"]}" stroke-width="5" '
                     f'stroke-linecap="round"/>')
    elif kind == "protein":
        glyph.append(f'<rect x="{_num(cx - 30)}" y="{_num(cy - 20)}" '
                     f'width="60" height="46" rx="10" fill="{c2}"/>')
        glyph.append(_text(cx, cy + 14, "P", pal, size, weight="bold"))
    elif kind == "calorie":
        glyph.append(f'<path d="M {_num(cx)} {_num(cy - 34)} c 22 18 '
                     f'14 34 0 52 c -14 -18 -22 -34 0 -52 z" fill="{c2}"/>')
        glyph.append(f'<rect x="{_num(cx - 8)}" y="{_num(cy + 18)}" '
                     f'width="16" height="34" rx="5" fill="{c}"/>')
    elif kind == "water":
        glyph.append(f'<path d="M {_num(cx)} {_num(cy - 36)} '
                     f'c 26 34 26 46 0 66 c -26 -20 -26 -32 0 -66 z" '
                     f'fill="{pal["accent"]}"/>')
    elif kind == "steps":
        glyph.append(f'<path d="M {_num(cx - 30)} {_num(cy + 34)} h 20 '
                     f'v -20 h 20 v -20 h 20 v -20 h 20" fill="none" '
                     f'stroke="{c}" stroke-width="8" stroke-linecap="round" '
                     f'stroke-linejoin="round"/>')
    elif kind == "breath":
        glyph.append(f'<path d="M {_num(cx - 40)} {_num(cy)} '
                     f'q 20 -28 40 0 q 20 28 40 0 M {_num(cx - 40)} '
                     f'{_num(cy + 26)} q 20 -20 40 0 q 20 20 '
                     f'40 0" fill="none" stroke="{pal["accent"]}" '
                     f'stroke-width="7" stroke-linecap="round"/>')
    elif kind in ("chair", "stand", "sit"):
        glyph.append(_circle(cx, cy - 32, 13, c))
        if kind in ("chair", "sit"):
            glyph.append(f'<path d="M {_num(cx - 18)} {_num(cy - 20)} '
                         f'v 22 h 30 M {_num(cx + 12)} {_num(cy + 2)} '
                         f'v 34 M {_num(cx - 18)} {_num(cy + 2)} v 34" '
                         f'fill="none" stroke="{c}" stroke-width="8" '
                         f'stroke-linecap="round"/>')
        else:
            glyph.append(f'<path d="M {_num(cx)} {_num(cy - 19)} '
                         f'v 44 M {_num(cx - 18)} {_num(cy + 25)} '
                         f'h 36 M {_num(cx - 18)} {_num(cy + 25)} '
                         f'v 32 M {_num(cx + 18)} {_num(cy + 25)} '
                         f'v 32" fill="none" stroke="{c}" '
                         f'stroke-width="8" stroke-linecap="round"/>')
    elif kind == "balance":
        glyph.append(f'<line x1="{_num(cx - 44)}" y1="{_num(cy + 30)}" '
                     f'x2="{_num(cx + 44)}" y2="{_num(cy + 30)}" '
                     f'stroke="{c2}" stroke-width="7" '
                     f'stroke-linecap="round"/>')
        glyph.append(_circle(cx, cy - 18, 13, c))
        glyph.append(f'<line x1="{_num(cx)}" y1="{_num(cy - 5)}" '
                     f'x2="{_num(cx)}" y2="{_num(cy + 24)}" '
                     f'stroke="{c}" stroke-width="8" '
                     f'stroke-linecap="round"/>')
    elif kind == "stretch":
        glyph.append(_circle(cx, cy - 34, 13, c))
        glyph.append(f'<path d="M {_num(cx)} {_num(cy - 21)} '
                     f'v 40 M {_num(cx - 34)} {_num(cy - 12)} '
                     f'L {_num(cx + 34)} {_num(cy - 4)} M {_num(cx - 12)} '
                     f'{_num(cy + 19)} h -8 M {_num(cx + 12)} '
                     f'{_num(cy + 19)} h 8" fill="none" stroke="{c}" '
                     f'stroke-width="8" stroke-linecap="round"/>')
    parts.extend(glyph)
    if label:
        parts.append(_text(cx, h - 20, label, pal, size * 0.8,
                           fill=pal["muted"]))
    parts.append(_svg_close())
    return {"svg": "\n".join(parts), "svg_kind": "pictogram",
            "theme": pal_key, "text_dir": text_dir, "kind": kind}


def timer_bar(elapsed_sec: int, total_sec: int, theme: str = "light",
              font_scale: str = "normal", text_dir: str = "ltr",
              label: str = "", width_px: int = 440
              ) -> Dict[str, Any]:
    """Linear segmented timer bar (elapsed/total, never negative)."""
    pal_key = resolve_palette(theme)
    pal = PALETTES[pal_key]
    size = resolve_font_px(font_scale)
    total = max(1, int(total_sec or 0))
    elapsed = max(0, min(total, int(elapsed_sec or 0)))
    pct = 100.0 * elapsed / total
    h = 56
    pad = 10
    parts = [_svg_open("timer_bar", width_px, h + 46, pal_key,
                       text_dir == "rtl")]
    bar_w = width_px - 2 * pad
    fill_w = bar_w * elapsed / total
    # RTL renders the fill right->left
    fill_x = pad + (bar_w - fill_w if text_dir == "rtl" else 0)
    parts.append(f'<rect x="{_num(pad)}" y="{_num(h - 18)}" '
                 f'width="{_num(bar_w)}" height="26" rx="13" '
                 f'fill="{pal["surface"]}" stroke="{pal["muted"]}" '
                 f'stroke-width="2"/>')
    parts.append(f'<rect x="{_num(fill_x)}" y="{_num(h - 18)}" '
                 f'width="{_num(fill_w)}" height="26" rx="13" '
                 f'fill="{pal["accent"]}"/>')
    parts.append(_text(width_px / 2, 24, label or
                       f"{elapsed // 60}:{elapsed % 60:02d} / "
                       f"{total // 60}:{total % 60:02d}", pal, size * 0.9,
                       fill=pal["muted"]))
    parts.append(_svg_close())
    return {"svg": "\n".join(parts), "svg_kind": "timer_bar",
            "theme": pal_key, "text_dir": text_dir,
            "elapsed_sec": elapsed, "total_sec": total,
            "pct": round(pct, 1)}


def exercise_frame(step_label: str, pose: str = "start",
                   variant: str = "chair", breath: str = "neutral",
                   joint_safe: bool = True, theme: str = "light",
                   font_scale: str = "normal", text_dir: str = "ltr",
                   lang_note: str = ""
                   ) -> Dict[str, Any]:
    """Exercise step frame: stick-figure pose + safety/breath markers.

    pose: start | move | hold (deterministic 3-phase geometry)
    variant: chair | stand | balance | stretch
    breath: neutral | inhale | hold | exhale (marker at the top-right)
    """
    pal_key = resolve_palette(theme)
    pal = PALETTES[pal_key]
    if pose not in ("start", "move", "hold"):
        raise ValueError("pose must be start|move|hold")
    if variant not in ("chair", "stand", "balance", "stretch"):
        raise ValueError("variant must be chair|stand|balance|stretch")
    if breath not in ("neutral", "inhale", "hold", "exhale"):
        raise ValueError("breath must be neutral|inhale|hold|exhale")
    size = resolve_font_px(font_scale)
    rtl = text_dir == "rtl"
    w, h = 520, 420
    parts = [_svg_open("exercise_frame", w, h, pal_key, rtl)]
    parts.append(f'<rect x="6" y="6" width="{_num(w - 12)}" '
                 f'height="{_num(h - 12)}" rx="16" fill="{pal["surface"]}"/>')
    # pose geometry: phase offsets (move = 40 % towards the next position)
    cx = w / 2
    baseline = h - 74
    phase_dx = {"start": 0.0, "move": 22.0, "hold": 34.0}[pose]
    c = pal["accent"]
    c2 = pal["accent2"]
    # ground
    parts.append(f'<line x1="48" y1="{_num(baseline)}" x2="{_num(w - 48)}" '
                 f'y2="{_num(baseline)}" stroke="{pal["muted"]}" '
                 f'stroke-width="4"/>')
    if variant == "chair":
        parts.append(f'<rect x="{_num(cx + (26 if not rtl else -26))}" '
                     f'y="{_num(baseline - 62)}" width="88" height="18" '
                     f'rx="9" fill="{c2}"/>')
        parts.append(f'<line x1="{_num(cx + (70 if not rtl else -70))}" '
                     f'y1="{_num(baseline - 44)}" '
                     f'x2="{_num(cx + (70 if not rtl else -70))}" '
                     f'y2="{_num(baseline)}" stroke="{c2}" '
                     f'stroke-width="6"/>')
    head_cy = baseline - 128
    parts.append(_circle(cx + phase_dx, head_cy, 15, c))
    parts.append(f'<line x1="{_num(cx + phase_dx)}" y1="{_num(head_cy + 15)}" '
                 f'x2="{_num(cx + phase_dx)}" y2="{_num(baseline - 58)}" '
                 f'stroke="{c}" stroke-width="9" stroke-linecap="round"/>')
    if variant == "stretch":
        parts.append(f'<path d="M {_num(cx + phase_dx - 42)} '
                     f'{_num(head_cy + 26)} L {_num(cx + phase_dx + 44)} '
                     f'{_num(head_cy + 34)}" stroke="{c}" stroke-width="8" '
                     f'stroke-linecap="round" fill="none"/>')
    elif variant == "balance":
        parts.append(f'<line x1="{_num(cx + phase_dx - 34)}" '
                     f'y1="{_num(head_cy + 30)}" '
                     f'x2="{_num(cx + phase_dx + 34)}" '
                     f'y2="{_num(head_cy + 22)}" stroke="{c}" '
                     f'stroke-width="8" stroke-linecap="round"/>')
    else:
        parts.append(f'<line x1="{_num(cx + phase_dx - 30)}" '
                     f'y1="{_num(head_cy + 26)}" '
                     f'x2="{_num(cx + phase_dx - 42)}" '
                     f'y2="{_num(baseline - 62)}" stroke="{c}" '
                     f'stroke-width="8" stroke-linecap="round"/>')
        parts.append(f'<line x1="{_num(cx + phase_dx + 30)}" '
                     f'y1="{_num(head_cy + 26)}" '
                     f'x2="{_num(cx + phase_dx + 46)}" '
                     f'y2="{_num(baseline - 66)}" stroke="{c}" '
                     f'stroke-width="8" stroke-linecap="round"/>')
    legs = f'M {_num(cx + phase_dx)} {_num(baseline - 58)} ' \
        f'l -20 {_num(baseline - 58 - baseline + 58)}'
    parts.append(f'<line x1="{_num(cx + phase_dx)}" '
                 f'y1="{_num(baseline - 58)}" x2="{_num(cx + phase_dx - 18)}" '
                 f'y2="{_num(baseline)}" stroke="{c}" stroke-width="9" '
                 f'stroke-linecap="round"/>')
    parts.append(f'<line x1="{_num(cx + phase_dx)}" '
                 f'y1="{_num(baseline - 58)}" x2="{_num(cx + phase_dx + 20)}" '
                 f'y2="{_num(baseline)}" stroke="{c}" stroke-width="9" '
                 f'stroke-linecap="round"/>')
    if joint_safe:
        # gentle joint-safety marker: arc around the knee + "care" dot
        parts.append(f'<path d="M {_num(cx + phase_dx - 26)} '
                     f'{_num(baseline - 12)} q 44 -18 88 0" fill="none" '
                     f'stroke="{pal["ok"]}" stroke-width="4" '
                     f'stroke-dasharray="6 5"/>')
    # breath marker
    breath_color = {"neutral": pal["muted"], "inhale": pal["accent"],
                    "hold": pal["warn"], "exhale": pal["ok"]}[breath]
    bx = w - 64
    by = 56
    parts.append(_circle(bx, by, 20, "none", breath_color, 5))
    parts.append(_text(bx, by + 6,
                       {"inhale": "in", "hold": "::", "exhale": "out",
                        "neutral": "-"}[breath], pal, size * 0.8,
                       fill=breath_color))
    parts.append(_text(w / 2, 44, step_label, pal, size * 1.05,
                       weight="bold"))
    if lang_note:
        parts.append(_text(w / 2, h - 30, lang_note, pal, size * 0.8,
                           fill=pal["muted"]))
    parts.append(_svg_close())
    return {"svg": "\n".join(parts), "svg_kind": "exercise_frame",
            "theme": pal_key, "text_dir": text_dir, "pose": pose,
            "variant": variant, "breath": breath, "joint_safe": joint_safe}


def trace_guide(strokes: int, glyph: str = "", text_dir: str = "ltr",
                theme: str = "light", font_scale: str = "normal",
                label: str = "", width_px: int = 420, height_px: int = 420
                ) -> Dict[str, Any]:
    """Handwriting trace guide: baseline/midline, numbered stroke dots with
    direction arrows; mirrored rendering for RTL scripts."""
    pal_key = resolve_palette(theme)
    pal = PALETTES[pal_key]
    if not isinstance(strokes, int) or isinstance(strokes, bool) \
            or not 1 <= strokes <= 12:
        raise ValueError("strokes must be int 1..12")
    size = resolve_font_px(font_scale)
    rtl = text_dir == "rtl"
    parts = [_svg_open("trace_guide", width_px, height_px, pal_key, rtl)]
    top = 74
    bottom = height_px - 88
    mid = (top + bottom) / 2
    for yy in (top, mid, bottom):
        parts.append(f'<line x1="30" y1="{_num(yy)}" '
                     f'x2="{_num(width_px - 30)}" y2="{_num(yy)}" '
                     f'stroke="{pal["muted"]}" stroke-width="2" '
                     f'stroke-dasharray="10 7"/>')
    if glyph:
        # faint glyph ghost behind the guides (single text row, muted)
        parts.append(_text(width_px / 2, mid + size * 1.6, glyph, pal,
                           size * 4.2, fill=pal["muted"], weight="bold"))
    # stroke order dots (top-left to bottom-right for LTR, mirrored RTL)
    step_x = (width_px - 120) / max(1, strokes - 1) if strokes > 1 else 0
    for i in range(strokes):
        x = 60 + step_x * ((strokes - 1 - i) if rtl else i)
        y = top + (bottom - top) * (0.18 + (i % 3) * 0.28)
        parts.append(_circle(x, y, 15, pal["accent"],
                             pal["text"], 3))
        parts.append(_text(x, y + 6, str(i + 1), pal, size * 0.9,
                           fill="#ffffff", weight="bold"))
        if i < strokes - 1:
            nx = 60 + step_x * (((strokes - 1 - (i + 1)) if rtl
                                 else (i + 1)))
            parts.append(_arrow(x + 18, y, nx - 18, y, pal, pal["accent2"]))
    if label:
        parts.append(_text(width_px / 2, height_px - 34, label, pal,
                           size * 0.85, fill=pal["muted"]))
    parts.append(_svg_close())
    return {"svg": "\n".join(parts), "svg_kind": "trace_guide",
            "theme": pal_key, "text_dir": text_dir, "strokes": strokes}


def nutrition_badges(calories: Optional[int], protein_g: Optional[float],
                     estimated: bool = False, servings: int = 1,
                     theme: str = "light", font_scale: str = "normal",
                     text_dir: str = "ltr"
                     ) -> Dict[str, Any]:
    """Calorie + protein badge pair with an 'estimated' marker flag."""
    pal_key = resolve_palette(theme)
    pal = PALETTES[pal_key]
    size = resolve_font_px(font_scale)
    w, h = 380, 96
    parts = [_svg_open("nutrition_badges", w, h, pal_key,
                       text_dir == "rtl")]
    cal_text = "~" if estimated else ""
    if calories is not None:
        cal_text += f"{int(calories)} kcal"
    else:
        cal_text += "kcal ?"
    prot_text = ("~" if estimated else "") + \
        (f"{float(protein_g):g} g Protein" if protein_g is not None
         else "Protein ?")
    parts.append(f'<rect x="10" y="14" width="176" height="66" rx="14" '
                 f'fill="{pal["surface"]}" stroke="{pal["accent2"]}" '
                 f'stroke-width="3"/>')
    parts.append(_text(98, 44, cal_text, pal, size * 0.8,
                       fill=pal["accent2"], weight="bold"))
    parts.append(_text(98, 68, "per portion" if servings == 1
                       else f"{servings} portions", pal, size * 0.62,
                       fill=pal["muted"]))
    parts.append(f'<rect x="194" y="14" width="176" height="66" rx="14" '
                 f'fill="{pal["surface"]}" stroke="{pal["ok"]}" '
                 f'stroke-width="3"/>')
    parts.append(_text(282, 44, prot_text, pal, size * 0.8,
                       fill=pal["ok"], weight="bold"));
    parts.append(_text(282, 68, "per portion" if servings == 1
                       else f"{servings} portions", pal, size * 0.62,
                       fill=pal["muted"]))
    if estimated:
        parts.append(_text(w / 2, h - 4, "est. ~", pal, size * 0.7,
                           fill=pal["warn"]))
    parts.append(_svg_close())
    return {"svg": "\n".join(parts), "svg_kind": "nutrition_badges",
            "theme": pal_key, "text_dir": text_dir,
            "calories": calories, "protein_g": protein_g,
            "estimated": bool(estimated), "servings": int(servings)}


def compass_qibla(bearing_deg: float, theme: str = "light",
                  font_scale: str = "normal", text_dir: str = "ltr",
                  label: str = "Qibla", size_px: int = 260
                  ) -> Dict[str, Any]:
    """Prayer compass with a fixed North ring and a Qibla needle.

    bearing_deg: degrees clockwise from true North (0..360). Computed
    deterministically by the caller (sacred_islam module).
    """
    pal_key = resolve_palette(theme)
    pal = PALETTES[pal_key]
    size = resolve_font_px(font_scale)
    w = h = size_px
    cx = cy = w / 2
    import math as _math
    bearing = max(0.0, min(360.0, float(bearing_deg)))
    rad = _math.radians(bearing)
    needle_len = w / 2 - 34
    tip_x = cx + needle_len * _math.sin(rad)
    tip_y = cy - needle_len * _math.cos(rad)
    parts = [_svg_open("compass_qibla", w, h, pal_key,
                       text_dir == "rtl")]
    parts.append(_circle(cx, cy, w / 2 - 16, pal["surface"],
                         pal["muted"], 3))
    parts.append(_circle(cx, cy, w / 2 - 40, "none", pal["muted"], 2))
    for deg, lab in ((0, "N"), (90, "E"), (180, "S"), (270, "W")):
        rdx = _math.radians(deg)
        lx = cx + (w / 2 - 26) * _math.sin(rdx)
        ly = cy - (w / 2 - 26) * _math.cos(rdx)
        parts.append(_text(lx, ly + 5, lab, pal, size * 0.7,
                           fill=pal["muted"], weight="bold"))
    parts.append(f'<line x1="{_num(cx)}" y1="{_num(cy)}" '
                 f'x2="{_num(tip_x)}" y2="{_num(tip_y)}" '
                 f'stroke="{pal["accent2"]}" stroke-width="7" '
                 f'stroke-linecap="round"/>')
    parts.append(_circle(tip_x, tip_y, 9, pal["accent2"]))
    parts.append(_circle(cx, cy, 7, pal["text"]))
    if label:
        parts.append(_text(cx, h - 12, label, pal, size * 0.8,
                           fill=pal["muted"]))
    parts.append(_svg_close())
    return {"svg": "\n".join(parts), "svg_kind": "compass_qibla",
            "theme": pal_key, "text_dir": text_dir,
            "bearing_deg": round(bearing, 1)}


def reward_progress(stars_earned: int, stars_total: int,
                    theme: str = "light", font_scale: str = "normal",
                    text_dir: str = "ltr", label: str = ""
                    ) -> Dict[str, Any]:
    """Kids reward row: filled vs empty stars (deterministic geometry)."""
    pal_key = resolve_palette(theme)
    pal = PALETTES[pal_key]
    size = resolve_font_px(font_scale)
    earned = max(0, min(int(stars_total), int(stars_earned)))
    total = max(1, min(10, int(stars_total)))
    star_r = 26
    gap = star_r * 2 + 14
    w = gap * total + 60
    h = 120
    parts = [_svg_open("reward_progress", w, h, pal_key,
                       text_dir == "rtl")]
    # deterministic 5-pointed stars via polygon points
    import math as _math
    def star_points(cx: float, cy: float, outer: float, inner: float) -> str:
        pts = []
        for i in range(10):
            ang = _math.radians(-90 + i * 36)
            radius = outer if i % 2 == 0 else inner
            pts.append(f"{_num(cx + radius * _math.sin(ang))},"
                       f"{_num(cy - radius * _math.cos(ang))}")
        return " ".join(pts)
    for i in range(total):
        cx = 60 + gap * i
        filled = i < earned
        parts.append(f'<polygon points="'
                     f'{star_points(cx, 56, star_r, star_r * 0.44)}" '
                     f'fill="{pal["warn"] if filled else pal["surface"]}" '
                     f'stroke="{pal["muted"]}" stroke-width="3"/>')
    if label:
        parts.append(_text(w / 2, 108, label, pal, size * 0.85,
                           fill=pal["muted"]))
    parts.append(_svg_close())
    return {"svg": "\n".join(parts), "svg_kind": "reward_progress",
            "theme": pal_key, "text_dir": text_dir,
            "stars_earned": earned, "stars_total": total}


def alert_glyph(kind: str, theme: str = "light", text_dir: str = "ltr",
                size_px: int = 200, label: str = "",
                font_scale: str = "normal") -> Dict[str, Any]:
    """Full-bleed alert glyph (visual_alert kinds) -> big SVG block."""
    pal_key = resolve_palette(theme)
    pal = PALETTES[pal_key]
    size = resolve_font_px(font_scale)
    w = h = size_px
    cx = cy = w / 2
    c = pal["warn"] if kind not in ("error",) else "#cc4444"
    if kind == "prayer_adhan":
        c = pal["ok"]
    parts = [_svg_open("alert_glyph", w, h, pal_key, text_dir == "rtl")]
    if kind in ("timer_expired", "timer-done", "alarm"):
        parts.append(_circle(cx, cy, 62, "none", c, 10))
        parts.append(f'<path d="M {_num(cx)} {_num(cy - 44)} '
                     f'L {_num(cx)} {_num(cy + 6)} l 26 18" fill="none" '
                     f'stroke="{c}" stroke-width="10" '
                     f'stroke-linecap="round"/>')
    elif kind == "prayer_adhan":
        parts.append(f'<path d="M {_num(cx - 40)} {_num(cy + 34)} '
                     f'v -50 a 40 40 0 0 1 80 0 v 50 z" '
                     f'fill="{c}"/>')
        parts.append(_circle(cx, cy - 16, 10, pal["surface"]))
    elif kind == "error":
        parts.append(f'<path d="M {_num(cx)} {_num(cy - 50)} '
                     f'L {_num(cx + 46)} {_num(cy + 38)} '
                     f'L {_num(cx - 46)} {_num(cy + 38)} z" '
                     f'fill="none" stroke="{c}" stroke-width="10"/>')
        parts.append(f'<line x1="{_num(cx)}" y1="{_num(cy - 20)}" '
                     f'x2="{_num(cx)}" y2="{_num(cy + 6)}" '
                     f'stroke="{c}" stroke-width="8" '
                     f'stroke-linecap="round"/>')
        parts.append(_circle(cx, cy + 22, 5, c))
    elif kind == "battery_low":
        parts.append(f'<rect x="{_num(cx - 52)}" y="{_num(cy - 26)}" '
                     f'width="92" height="52" rx="8" fill="none" '
                     f'stroke="{c}" stroke-width="8"/>')
        parts.append(f'<rect x="{_num(cx + 42)}" y="{_num(cy - 12)}" '
                     f'width="10" height="24" rx="3" fill="{c}"/>')
        parts.append(f'<rect x="{_num(cx - 44)}" y="{_num(cy - 18)}" '
                     f'width="16" height="36" rx="3" fill="{c}"/>')
    else:   # info
        parts.append(_circle(cx, cy, 52, "none", pal["accent"], 10))
        parts.append(_text(cx, cy + 16, "i", pal, size_px * 0.24,
                           fill=pal["accent"], weight="bold"))
    if label:
        parts.append(_text(cx, h - 14, label, pal, size_px * 0.075 + 12,
                           fill=pal["muted"]))
    parts.append(_svg_close())
    return {"svg": "\n".join(parts), "svg_kind": "alert_glyph",
            "theme": pal_key, "text_dir": text_dir, "kind": kind,
            "font_scale": font_scale}


def ruler_guide(position_pct: float, theme: str = "light",
                text_dir: str = "ltr", width_px: int = 360,
                height_px: int = 560, font_scale: str = "normal"
                ) -> Dict[str, Any]:
    """Reading-ruler preview: focus window on a scaled viewport."""
    pal_key = resolve_palette(theme)
    pal = PALETTES[pal_key]
    from modules.reading_ruler import RULER_HEIGHT_PCT
    top = max(0.0, min(100.0 - RULER_HEIGHT_PCT, float(position_pct))) / 100.0
    win_h = height_px * (RULER_HEIGHT_PCT / 100.0)
    win_y = height_px * top
    parts = [_svg_open("ruler_guide", width_px, height_px, pal_key,
                       text_dir == "rtl")]
    parts.append(f'<rect x="4" y="4" width="{_num(width_px - 8)}" '
                 f'height="{_num(height_px - 8)}" rx="12" '
                 f'fill="{pal["bg"]}" stroke="{pal["muted"]}" '
                 f'stroke-width="2"/>')
    # text-line ghosts dimmed
    for i in range(12):
        ly = 30 + i * (height_px - 60) / 12.0
        parts.append(f'<line x1="22" y1="{_num(ly)}" '
                     f'x2="{_num(width_px - 22)}" y2="{_num(ly)}" '
                     f'stroke="{pal["muted"]}" stroke-width="3" '
                     f'opacity="0.25"/>')
    parts.append(f'<rect x="4" y="{_num(win_y)}" '
                 f'width="{_num(width_px - 8)}" height="{_num(win_h)}" '
                 f'fill="none" stroke="{pal["accent"]}" stroke-width="4"/>')
    parts.append(f'<rect x="4" y="4" width="{_num(width_px - 8)}" '
                 f'height="{_num(win_y - 4)}" fill="#000000" opacity="0.34"/>')
    below_y = win_y + win_h
    parts.append(f'<rect x="4" y="{_num(below_y)}" '
                 f'width="{_num(width_px - 8)}" '
                 f'height="{_num(max(0.0, height_px - 4 - below_y))}" '
                 f'fill="#000000" opacity="0.34"/>')
    parts.append(_svg_close())
    return {"svg": "\n".join(parts), "svg_kind": "ruler_guide",
            "theme": pal_key, "text_dir": text_dir,
            "position_pct": round(top * 100, 1),
            "font_scale": font_scale}


def quran_page_scaffold(page: int, ayahs: int, theme: str = "light",
                        font_scale: str = "normal", text_dir: str = "rtl",
                        surah_name: str = "") -> Dict[str, Any]:
    """Mushaf page scaffold: paper frame + rosette row (gate-gated upstream).

    Only frame geometry + counts; the Uthmani text itself is rendered by the
    kiosk page (not duplicated here)."""
    pal_key = resolve_palette(theme)
    pal = PALETTES[pal_key]
    size = resolve_font_px(font_scale)
    if not isinstance(page, int) or isinstance(page, bool) \
            or not 1 <= page <= 604:
        raise ValueError("page must be 1..604")
    rtl = text_dir == "rtl"
    parts = [_svg_open("quran_page_scaffold", SVG_W, SVG_H, pal_key, rtl)]
    parts.append(f'<rect x="18" y="18" width="{_num(SVG_W - 36)}" '
                 f'height="{_num(SVG_H - 36)}" rx="18" '
                 f'fill="{pal["paper"]}" stroke="{pal["muted"]}" '
                 f'stroke-width="3"/>')
    # rosette row (ayah numbers) along the top
    rosette = "\u06e9"
    row_x = 60
    parts.append(_text(SVG_W / 2, 78, surah_name or f"Page {page}",
                       pal, size * 1.2, weight="bold"))
    for i in range(min(int(ayahs), 8)):
        x = row_x + i * ((SVG_W - 2 * row_x) / 7.0)
        parts.append(_circle(x, 132, 15, "none", pal["accent2"], 3))
        parts.append(_text(x, 138, rosette, pal, size * 0.9,
                           fill=pal["accent2"]))
    # simple text-line ghosts
    for i in range(12):
        ly = 190 + i * 62
        parts.append(f'<line x1="56" y1="{_num(ly)}" '
                     f'x2="{_num(SVG_W - 56)}" y2="{_num(ly)}" '
                     f'stroke="{pal["muted"]}" stroke-width="14" '
                     f'opacity="0.22" stroke-linecap="round"/>')
    parts.append(_text(SVG_W / 2, SVG_H - 40, f"\u2758 {page} \u2758",
                       pal, size, fill=pal["muted"]))
    parts.append(_svg_close())
    return {"svg": "\n".join(parts), "svg_kind": "quran_page_scaffold",
            "theme": pal_key, "text_dir": text_dir,
            "page": page, "ayahs": int(ayahs)}


def scribe_style_preview(render_mode: str, design: str,
                         theme: str = "light", font_scale: str = "normal",
                         text_dir: str = "ltr") -> Dict[str, Any]:
    """Scribe-board style preview card (handwriting vs computer design)."""
    pal_key = resolve_palette(theme)
    pal = PALETTES[pal_key]
    size = resolve_font_px(font_scale)
    w, h = 360, 220
    handwriting = render_mode == "handwriting"
    parts = [_svg_open("scribe_style_preview", w, h, pal_key,
                       text_dir == "rtl")]
    # paper background variant
    parts.append(f'<rect x="10" y="10" width="{_num(w - 20)}" '
                 f'height="{_num(h - 20)}" rx="14" '
                 f'fill="{pal["paper"] if handwriting else pal["surface"]}" '
                 f'stroke="{pal["muted"]}" stroke-width="2"/>')
    if handwriting:
        # ruled lines + wavy serif ghost strokes
        for i in range(5):
            ly = 48 + i * 34
            parts.append(f'<line x1="34" y1="{_num(ly)}" '
                         f'x2="{_num(w - 34)}" y2="{_num(ly)}" '
                         f'stroke="{pal["muted"]}" stroke-width="2"/>')
        parts.append(f'<path d="M 40 96 q 26 -26 52 0 t 52 0 t 52 0 '
                     f't 52 0 t 52 0" fill="none" stroke="{pal["text"]}" '
                     f'stroke-width="6" opacity="0.75"/>')
        parts.append(f'<path d="M 40 164 q 20 -22 44 0 t 46 0 t 46 0 '
                     f't 46 0" fill="none" stroke="{pal["text"]}" '
                     f'stroke-width="5" opacity="0.5"/>')
    else:
        # crisp type blocks with the design name
        for i in range(4):
            ly = 52 + i * 34
            bw = (w - 80) if i % 2 == 0 else (w - 130)
            parts.append(f'<rect x="34" y="{_num(ly - 10)}" '
                         f'width="{_num(bw)}" height="18" rx="4" '
                         f'fill="{pal["text"]}" '
                         f'opacity="{0.85 if i % 2 == 0 else 0.55}"/>')
    parts.append(_text(w / 2, h - 16, design,
                       pal, size * 0.8, fill=pal["muted"]))
    parts.append(_svg_close())
    return {"svg": "\n".join(parts), "svg_kind": "scribe_style_preview",
            "theme": pal_key, "text_dir": text_dir,
            "render_mode": render_mode, "design": design}


__all__ = ["PICTOGRAMS", "PALETTES", "resolve_palette", "resolve_font_px",
           "step_flow", "progress_ring", "pictogram", "timer_bar",
           "exercise_frame", "trace_guide", "nutrition_badges",
           "compass_qibla", "reward_progress", "alert_glyph",
           "ruler_guide", "quran_page_scaffold", "scribe_style_preview"]
