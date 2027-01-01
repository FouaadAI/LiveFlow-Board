"""Deterministic fake adapters for tests and the benchmark smoke mode.

These are test doubles, not simulations of real hardware quality:
every output is a pure function of the input (frame sequence number
or frame tag), so tests can assert exact behaviour. They are also
what `tools/bench_lanes.py --fake` uses to prove the harness itself
works on machines without cameras or vision dependencies.
"""

from __future__ import annotations

import time

from .capture import ScreenCaptureSource
from .detector import Detection
from .frames import Frame
from .ocr import OcrBlock, OcrResult


class FakeCameraSource:
    """Synthetic camera: solid-colour frames at a steady rate."""

    engine_name = "fake"

    def __init__(self, width: int = 640, height: int = 480, fps: float = 30.0):
        self._width = width
        self._height = height
        self._interval = 1.0 / fps if fps > 0 else 0.0
        self._seq = 0
        self._opened = False
        self._last = 0.0

    def available(self) -> bool:
        return True

    @property
    def unavailable_reason(self) -> str | None:
        return None

    def open(self) -> None:
        self._opened = True

    def read(self) -> Frame | None:
        if not self._opened:
            return None
        if self._interval > 0:
            now = time.monotonic()
            wait = self._last + self._interval - now
            if wait > 0:
                time.sleep(wait)
            self._last = time.monotonic()
        self._seq += 1
        shade = bytes([self._seq % 251]) * (self._width * self._height * 3)
        return Frame(
            width=self._width,
            height=self._height,
            pixels=shade,
            pixel_format="rgb24",
            seq=self._seq,
            tag=f"fake-camera-{self._seq}",
        )

    def close(self) -> None:
        self._opened = False


class FakeDetector:
    """Deterministic detector.

    Default scene: one `person` whose box drifts right with the frame
    sequence and one static `chair`. A script (list of detection
    lists, indexed by call, last entry repeats) overrides the scene.
    `delay_s` simulates inference cost for backpressure tests.
    """

    engine_name = "fake"

    def __init__(self, script: list[list[Detection]] | None = None,
                 delay_s: float = 0.0):
        self._script = script
        self._delay_s = delay_s
        self.calls = 0

    def available(self) -> bool:
        return True

    @property
    def unavailable_reason(self) -> str | None:
        return None

    def detect(self, frame: Frame) -> list[Detection]:
        if self._delay_s > 0:
            time.sleep(self._delay_s)
        self.calls += 1
        if self._script is not None:
            index = min(self.calls - 1, len(self._script) - 1)
            return list(self._script[index]) if self._script else []
        x = 0.10 + (frame.seq % 90) * 0.006
        return [
            Detection("person", 0.9, (x, 0.30, x + 0.20, 0.80)),
            Detection("chair", 0.8, (0.70, 0.55, 0.85, 0.90)),
        ]


class FakeScreenCapture:
    """Synthetic screen: one fixed scene until `set_scene` changes it.

    The scene text is carried in the frame tag; the pixel bytes are a
    hash of the scene so the Lane B cache key changes with the scene.
    """

    engine_name = "fake"

    def __init__(self, scene_text: str = "Hello LiveFlow", width: int = 320,
                 height: int = 120):
        self._scene = scene_text
        self._width = width
        self._height = height
        self._seq = 0

    def set_scene(self, scene_text: str) -> None:
        self._scene = scene_text

    def available(self) -> bool:
        return True

    @property
    def unavailable_reason(self) -> str | None:
        return None

    def grab(self, roi: tuple[int, int, int, int] | None = None) -> Frame:
        import hashlib

        self._seq += 1
        seed = hashlib.sha256(self._scene.encode("utf-8")).digest()
        total = self._width * self._height * 4
        pixels = (seed * (total // len(seed) + 1))[:total]
        return Frame(
            width=self._width,
            height=self._height,
            pixels=pixels,
            pixel_format="bgra32",
            seq=self._seq,
            tag=f"text:{self._scene}",
        )


class FakeOcrEngine:
    """OCR double: reads the scene text out of the fake frame's tag.

    Frames whose tag is not `text:...` yield an empty result (the
    "no text on screen" case). `delay_s` simulates engine cost for
    the Lane B busy/latest-wins tests.
    """

    engine_name = "fake-ocr"

    def __init__(self, delay_s: float = 0.0):
        self._delay_s = delay_s
        self.calls = 0

    def available(self) -> bool:
        return True

    @property
    def unavailable_reason(self) -> str | None:
        return None

    def recognize(self, frame: Frame) -> OcrResult:
        if self._delay_s > 0:
            time.sleep(self._delay_s)
        self.calls += 1
        tag = frame.tag or ""
        if not tag.startswith("text:"):
            return OcrResult(text="", blocks=(), engine=self.engine_name)
        text = tag[len("text:"):]
        lines = text.split("\n")
        blocks = tuple(
            OcrBlock(
                text=line,
                bbox_norm=(0.05, 0.05 + 0.2 * i, 0.95, 0.20 + 0.2 * i),
                confidence=0.99,
            )
            for i, line in enumerate(lines)
        )
        return OcrResult(text=text, blocks=blocks, engine=self.engine_name)


# ScreenCaptureSource is imported for type-checkers/readers of this
# module: FakeScreenCapture structurally satisfies it.
_ = ScreenCaptureSource
