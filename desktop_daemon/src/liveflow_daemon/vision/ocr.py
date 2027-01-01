"""OCR for Lane B: adapter boundary + the engine decision.

Plan SS6.2 names two candidates and leaves the final call to the
Phase-2 benchmark on the target machine:

- RapidOCR (ONNX, CPU): self-contained models, deterministic across
  machines, typical 50-200 ms per ROI, no OS language packs.
- Windows.Media.Ocr (built into Windows): zero install, fast, but its
  language coverage depends on the user's installed Windows language
  packs, and driving WinRT from a stdlib CPython daemon needs extra
  `winsdk` bindings whose async/bitmap bridging is its own risk.

Phase-2 default (`auto`): RapidOCR-ONNX when importable - it is the
only candidate whose behaviour is identical on the dev machine and
the EliteBook, which is what makes the benchmark comparable. Windows
OCR remains behind this same interface (see WindowsOcrEngine): its
availability probe is honest about the missing WinRT bridge instead
of faking recognition. `LIVEFLOW_DAEMON_OCR_ENGINE=rapidocr|windows`
forces one engine; a forced engine that cannot load reports
unavailable with its reason - never a silent swap (honesty rule).
"""

from __future__ import annotations

import os
from dataclasses import dataclass, field
from typing import Protocol

from .frames import Frame

ENV_OCR_ENGINE = "LIVEFLOW_DAEMON_OCR_ENGINE"


@dataclass(frozen=True)
class OcrBlock:
    text: str
    bbox_norm: tuple[float, float, float, float]
    confidence: float

    def to_wire(self) -> dict:
        return {
            "text": self.text,
            "bbox_norm": [round(v, 4) for v in self.bbox_norm],
            "confidence": round(self.confidence, 4),
        }


@dataclass(frozen=True)
class OcrResult:
    text: str
    blocks: tuple[OcrBlock, ...] = ()
    engine: str = "none"

    @property
    def mean_confidence(self) -> float:
        if not self.blocks:
            return 0.0
        return sum(b.confidence for b in self.blocks) / len(self.blocks)

    def to_wire(self) -> dict:
        return {
            "text": self.text,
            "blocks": [b.to_wire() for b in self.blocks],
            "engine": self.engine,
        }

    @classmethod
    def from_wire(cls, data: dict) -> "OcrResult":
        blocks = tuple(
            OcrBlock(
                text=str(b.get("text", "")),
                bbox_norm=tuple(float(v) for v in b.get("bbox_norm", (0, 0, 0, 0))),
                confidence=float(b.get("confidence", 0.0)),
            )
            for b in data.get("blocks", [])
        )
        return cls(
            text=str(data.get("text", "")),
            blocks=blocks,
            engine=str(data.get("engine", "none")),
        )


class OcrEngine(Protocol):
    engine_name: str

    def available(self) -> bool: ...

    @property
    def unavailable_reason(self) -> str | None: ...

    def recognize(self, frame: Frame) -> OcrResult: ...


class UnavailableOcr:
    engine_name = "none"

    def __init__(self, reason: str):
        self._reason = reason

    def available(self) -> bool:
        return False

    @property
    def unavailable_reason(self) -> str | None:
        return self._reason

    def recognize(self, frame: Frame) -> OcrResult:
        raise RuntimeError(f"OCR unavailable: {self._reason}")


class RapidOcrEngine:
    """RapidOCR on ONNX Runtime (the Phase-2 default engine)."""

    engine_name = "rapidocr-onnx"

    def __init__(self):
        self._engine = None
        self._reason: str | None = None
        try:
            import rapidocr_onnxruntime  # noqa: F401  (lazy by design)
        except ImportError:
            self._reason = (
                "rapidocr-onnxruntime is not installed (optional 'vision' "
                "extra); OCR is unavailable on this machine"
            )

    def available(self) -> bool:
        return self._reason is None

    @property
    def unavailable_reason(self) -> str | None:
        return self._reason

    def recognize(self, frame: Frame) -> OcrResult:  # pragma: no cover - engine path
        import numpy as np
        from rapidocr_onnxruntime import RapidOCR

        if self._reason is not None:
            raise RuntimeError(f"OCR unavailable: {self._reason}")
        if self._engine is None:
            self._engine = RapidOCR()
        channels = 4 if frame.pixel_format == "bgra32" else 3
        array = np.frombuffer(frame.pixels, dtype=np.uint8).reshape(
            (frame.height, frame.width, channels)
        )[:, :, :3]
        if frame.pixel_format == "rgb24":
            array = array[:, :, ::-1]  # RapidOCR expects BGR
        raw, _elapsed = self._engine(array)
        blocks: list[OcrBlock] = []
        lines: list[str] = []
        for item in raw or []:
            box, text, score = item[0], str(item[1]), float(item[2])
            xs = [float(p[0]) for p in box]
            ys = [float(p[1]) for p in box]
            blocks.append(
                OcrBlock(
                    text=text,
                    bbox_norm=(
                        min(xs) / frame.width,
                        min(ys) / frame.height,
                        max(xs) / frame.width,
                        max(ys) / frame.height,
                    ),
                    confidence=score,
                )
            )
            lines.append(text)
        return OcrResult(
            text="\n".join(lines), blocks=tuple(blocks), engine=self.engine_name
        )


class WindowsOcrEngine:
    """Windows.Media.Ocr behind the same seam (see module docstring).

    The probe is honest: from this stdlib CPython daemon the WinRT
    bridge (`winsdk`) is not present, so the engine reports
    unavailable with that reason. It exists so the benchmark and a
    later phase can enable it without changing Lane B.
    """

    engine_name = "windows-media-ocr"

    def __init__(self):
        self._reason: str | None = None
        try:
            import winsdk  # noqa: F401  (lazy by design)
        except ImportError:
            self._reason = (
                "Windows.Media.Ocr needs the winsdk WinRT bridge, which "
                "is not installed; RapidOCR-ONNX is the Phase-2 engine "
                "(see vision/ocr.py decision notes)"
            )

    def available(self) -> bool:
        return self._reason is None

    @property
    def unavailable_reason(self) -> str | None:
        return self._reason

    def recognize(self, frame: Frame) -> OcrResult:  # pragma: no cover - WinRT path
        raise RuntimeError(f"OCR unavailable: {self._reason}")


def create_ocr_engine(env: dict[str, str] | None = None) -> OcrEngine:
    """Build the OCR engine per the documented Phase-2 decision."""
    env = os.environ if env is None else env
    forced = env.get(ENV_OCR_ENGINE, "auto").strip().lower()
    if forced == "windows":
        engine = WindowsOcrEngine()
        return engine if engine.available() else UnavailableOcr(
            engine.unavailable_reason or "windows OCR unavailable"
        )
    if forced == "rapidocr":
        engine = RapidOcrEngine()
        return engine if engine.available() else UnavailableOcr(
            engine.unavailable_reason or "rapidocr unavailable"
        )
    # auto: RapidOCR first (deterministic), Windows OCR second.
    rapid = RapidOcrEngine()
    if rapid.available():
        return rapid
    windows = WindowsOcrEngine()
    if windows.available():
        return windows
    return UnavailableOcr(
        "no OCR engine available: " + (rapid.unavailable_reason or "")
    )
