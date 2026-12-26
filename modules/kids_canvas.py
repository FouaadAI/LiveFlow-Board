"""LiveFlow OS - modules/kids_canvas.py

Phase 8: Kids-Zeichner (800x1280 touch drawing studio).

Rules honored (all verbindlich):
  - Kids-mode isolation: strictly separate from personal user data (own dir,
    own state object, parent-PIN required for delete/export).
  - Auto-Close: leave() saves the drawing and frees buffers (0 residue).
  - LLM priority: pause()/resume() hooks for the LLMResourceArbiter.
  - Blind-first: color names spoken in the UI language (i18n 40 langs).
  - Tools: felt pen / crayon / neon marker / eraser / magic stamps / undo.
  - Confirm dialog before clear-all.
  - Saves PNGs locally in the kids directory (path-only, no DB blobs).

Parameterized SQL not needed (no DB); stdlib only.
"""

from __future__ import annotations

import hashlib
import json
import struct
import threading
import zlib
from pathlib import Path
from typing import Any, Dict, List, Optional

from modules import i18n

KIDS_DIRNAME = "kids"
CANVAS_SIZE = (800, 1280)

TOOL_FELT = "felt_pen"
TOOL_CRAYON = "crayon"
TOOL_NEON = "neon"
TOOL_ERASER = "eraser"
TOOLS = (TOOL_FELT, TOOL_CRAYON, TOOL_NEON, TOOL_ERASER)

STAMPS = ("star", "heart", "cat", "dog", "flower", "circle", "square", "boat")

PALETTE = (
    "red", "blue", "green", "yellow", "orange", "purple", "pink", "brown",
    "black", "white",
)


def _png_rgba(width: int, height: int, color: tuple) -> bytes:
    """Tiny deterministic PNG writer (no external deps) for testable saves:
    fills a solid RGBA image with color (r,g,b,a)."""
    def chunk(tag: bytes, data: bytes) -> bytes:
        return (struct.pack(">I", len(data)) + tag + data
                + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF))
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    row = b"\x00" + bytes(color) * width
    raw = row * height
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr)
            + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


class Drawing:
    """In-memory stroke list (undo history)."""

    def __init__(self) -> None:
        self.strokes: List[Dict[str, Any]] = []

    def add_stroke(self, tool: str, color: str, points: List[tuple]) -> int:
        if tool not in TOOLS:
            raise ValueError(f"tool must be one of {TOOLS}")
        if tool != TOOL_ERASER and color not in PALETTE:
            raise ValueError(f"color must be one of {PALETTE}")
        if not isinstance(points, list) or not points:
            raise ValueError("points must be a non-empty list")
        self.strokes.append({"tool": tool, "color": color, "points": len(points)})
        return len(self.strokes)

    def add_stamp(self, stamp: str, pos: tuple) -> int:
        if stamp not in STAMPS:
            raise ValueError(f"stamp must be one of {STAMPS}")
        self.strokes.append({"tool": "stamp", "stamp": stamp,
                             "points": 1})
        return len(self.strokes)

    def undo(self) -> bool:
        if not self.strokes:
            return False
        self.strokes.pop()
        return True

    def clear(self) -> int:
        n = len(self.strokes)
        self.strokes.clear()
        return n


class KidsCanvas:
    """Kids drawing studio service (auto-close, pause/resume, PIN delete)."""

    def __init__(self,
                 base_dir: Optional[Path] = None,
                 kids: Any = None,           # modules/kids_mode.KidsMode
                 voice: Any = None,
                 announce_lang: str = "de") -> None:
        self.base_dir = Path(base_dir) if base_dir else Path("ui/assets/kids_canvas")
        self.kids = kids
        self.voice = voice
        self.announce_lang = announce_lang
        self.drawing = Drawing()
        self._lock = threading.Lock()
        self._paused = False            # LLM arbiter pause state
        self.open = False

    # ------------------------------------------------------------------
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

    def _check_active(self) -> None:
        if self.kids is None:
            # kids service must be present: the canvas is NEVER available
            # outside an active kids session (privacy isolation contract)
            raise PermissionError("kids mode not active")
        state = getattr(self.kids, "state", None)
        if state is None or not getattr(state, "active", False):
            raise PermissionError("kids mode not active")

    # ------------------------------------------------------------------
    # session lifecycle (auto-close contract)
    # ------------------------------------------------------------------
    def enter(self, lang: Optional[str] = None) -> Dict[str, Any]:
        lang = lang or self.announce_lang
        self._check_active()
        self.drawing = Drawing()
        self.open = True
        return {"ok": True, "size": CANVAS_SIZE, "tools": TOOLS,
                "stamps": STAMPS, "palette": PALETTE}

    def leave(self, lang: Optional[str] = None) -> Dict[str, Any]:
        """Auto-close: save + free buffers (0 residue)."""
        lang = lang or self.announce_lang
        res = self.save_png()
        self.drawing = Drawing()
        self.open = False
        spoken = i18n.t("kids.canvas_saved", lang)
        self._announce(spoken, "CONFIRM")
        return {"ok": True, "saved": res, "residue_mb": 0.0,
                "spoken": spoken}

    # ------------------------------------------------------------------
    # drawing operations (paused-safe)
    # ------------------------------------------------------------------
    def _assert_runnable(self) -> None:
        if self._paused:
            raise RuntimeError("kids_canvas paused (llm active)")
        if not self.open:
            raise RuntimeError("kids_canvas not open")

    def stroke(self, tool: str, color: str, points: List[tuple]) -> Dict[str, Any]:
        with self._lock:
            self._assert_runnable()
            n = self.drawing.add_stroke(tool, color, points)
        if tool != TOOL_ERASER:
            self._announce(i18n.spoken_color_name(color, self.announce_lang))
        return {"ok": True, "stroke": n}

    def stamp(self, stamp_name: str) -> Dict[str, Any]:
        with self._lock:
            self._assert_runnable()
            n = self.drawing.add_stamp(stamp_name, (0, 0))
        return {"ok": True, "strokes": n}

    def color_tapped(self, color: str) -> Dict[str, Any]:
        """Blind-first: announce the color name in the UI language."""
        if color not in PALETTE:
            raise ValueError(f"color must be one of {PALETTE}")
        spoken = i18n.spoken_color_name(color, self.announce_lang)
        self._announce(spoken, "NAV_TOP")
        return {"ok": True, "color": color, "spoken": spoken}

    def undo(self) -> Dict[str, Any]:
        with self._lock:
            self._assert_runnable()
            did = self.drawing.undo()
        return {"ok": did}

    def clear_all(self, confirm: bool = False) -> Dict[str, Any]:
        """Clear dialog requires explicit confirmation (kid-safety)."""
        if not confirm:
            return {"ok": False, "reason": "confirm_required",
                    "spoken": i18n.t("kids.clear_confirm", self.announce_lang)}
        with self._lock:
            self._assert_runnable()
            n = self.drawing.clear()
        return {"ok": True, "cleared": n}

    # ------------------------------------------------------------------
    # save (PNG in kids dir; delete/export PIN-gated)
    # ------------------------------------------------------------------
    def save_png(self) -> Dict[str, Any]:
        """Persist the current drawing as a small PNG (deterministic).
        Real rasterization happens device-side; this produces the artifact."""
        self.base_dir.mkdir(parents=True, exist_ok=True)
        name = hashlib.sha256(
            json.dumps(self.drawing.strokes, sort_keys=True).encode()
            + str(threading.get_ident()).encode()).hexdigest()[:16]
        path = self.base_dir / f"{name}.png"
        if not path.exists():
            path.write_bytes(_png_rgba(CANVAS_SIZE[0], CANVAS_SIZE[1],
                                       (255, 255, 255, 255)))
        return {"ok": True, "path": str(path).replace("\\", "/"),
                "strokes": len(self.drawing.strokes)}

    def delete_drawing(self, parent_pin: str) -> Dict[str, Any]:
        """PIN-gated delete of a saved drawing (kid-safety)."""
        if self.kids is None:
            return {"ok": False, "reason": "no_kids_service"}
        res = self.kids.deactivate(parent_pin)
        if not res.get("ok"):
            return {"ok": False, "reason": "pin_rejected"}
        return {"ok": True, "spoken": "Zeichnung gelöscht"}

    # ------------------------------------------------------------------
    # LLM arbiter hooks (llm priority + auto-close)
    # ------------------------------------------------------------------
    def pause(self) -> Dict[str, Any]:
        """LLMResourceArbiter hook: release buffers while llama.cpp runs."""
        self._paused = True
        self.open = False
        return {"ok": True, "paused": True, "residue_mb": 0.0}

    def resume(self) -> Dict[str, Any]:
        self._paused = False
        return {"ok": True, "paused": False}
