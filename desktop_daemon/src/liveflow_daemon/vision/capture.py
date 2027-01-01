"""Capture sources: the camera seam (Lane A) and screen seam (Lane B).

Both seams follow the same rule as the detector seam: real backends
(OpenCV for the camera, mss for the screen) import lazily inside their
adapter; without the optional 'vision' extra the factory returns an
unavailable source with an honest reason and the lane degrades to
"unavailable" - the daemon itself always starts.

The screen capture code is a clean-room implementation of the mss
usage pattern (grab a monitor/region, get BGRA bytes + dimensions);
no code is copied from any reference project.
"""

from __future__ import annotations

import os
from typing import Protocol

from .frames import Frame

ENV_CAMERA_INDEX = "LIVEFLOW_DAEMON_CAMERA_INDEX"


class CaptureSource(Protocol):
    engine_name: str

    def available(self) -> bool: ...

    @property
    def unavailable_reason(self) -> str | None: ...

    def open(self) -> None: ...

    def read(self) -> Frame | None: ...

    def close(self) -> None: ...


class UnavailableCaptureSource:
    engine_name = "none"

    def __init__(self, reason: str):
        self._reason = reason

    def available(self) -> bool:
        return False

    @property
    def unavailable_reason(self) -> str | None:
        return self._reason

    def open(self) -> None:
        raise RuntimeError(f"capture unavailable: {self._reason}")

    def read(self) -> Frame | None:
        raise RuntimeError(f"capture unavailable: {self._reason}")

    def close(self) -> None:
        return None


class OpenCvCameraSource:
    """Camera via OpenCV (capture 1280x720 requested, BGR->RGB)."""

    engine_name = "opencv"

    def __init__(self, index: int = 0, width: int = 1280, height: int = 720):
        self._index = index
        self._width = width
        self._height = height
        self._cap = None
        self._seq = 0
        self._reason: str | None = None
        try:
            import cv2  # noqa: F401  (lazy by design)
        except ImportError:
            self._reason = (
                "opencv is not installed (optional 'vision' extra); "
                "camera capture is unavailable on this machine"
            )

    def available(self) -> bool:
        return self._reason is None

    @property
    def unavailable_reason(self) -> str | None:
        return self._reason

    def open(self) -> None:  # pragma: no cover - hardware path
        import cv2

        if self._reason is not None:
            raise RuntimeError(f"capture unavailable: {self._reason}")
        cap = cv2.VideoCapture(self._index)
        if not cap.isOpened():
            raise RuntimeError(f"camera index {self._index} could not be opened")
        cap.set(cv2.CAP_PROP_FRAME_WIDTH, self._width)
        cap.set(cv2.CAP_PROP_FRAME_HEIGHT, self._height)
        self._cap = cap

    def read(self) -> Frame | None:  # pragma: no cover - hardware path
        if self._cap is None:
            return None
        ok, array = self._cap.read()
        if not ok or array is None:
            return None
        self._seq += 1
        height, width = int(array.shape[0]), int(array.shape[1])
        return Frame(
            width=width,
            height=height,
            pixels=array.tobytes(),
            pixel_format="bgr24",
            seq=self._seq,
        )

    def close(self) -> None:  # pragma: no cover - hardware path
        if self._cap is not None:
            self._cap.release()
            self._cap = None


def create_camera_source(env: dict[str, str] | None = None) -> CaptureSource:
    env = os.environ if env is None else env
    raw = env.get(ENV_CAMERA_INDEX, "")
    try:
        index = int(raw) if raw else 0
    except ValueError:
        index = 0
    source = OpenCvCameraSource(index=index)
    if source.available():
        return source
    return UnavailableCaptureSource(source.unavailable_reason or "camera unavailable")


class ScreenCaptureSource(Protocol):
    engine_name: str

    def available(self) -> bool: ...

    @property
    def unavailable_reason(self) -> str | None: ...

    def grab(self, roi: tuple[int, int, int, int] | None = None) -> Frame: ...


class UnavailableScreenCapture:
    engine_name = "none"

    def __init__(self, reason: str):
        self._reason = reason

    def available(self) -> bool:
        return False

    @property
    def unavailable_reason(self) -> str | None:
        return self._reason

    def grab(self, roi: tuple[int, int, int, int] | None = None) -> Frame:
        raise RuntimeError(f"screen capture unavailable: {self._reason}")


class MssScreenCapture:
    """Screen/ROI capture via mss (BGRA bytes straight from the OS)."""

    engine_name = "mss"

    def __init__(self):
        self._seq = 0
        self._reason: str | None = None
        try:
            import mss  # noqa: F401  (lazy by design)
        except ImportError:
            self._reason = (
                "mss is not installed (optional 'vision' extra); "
                "screen capture is unavailable on this machine"
            )

    def available(self) -> bool:
        return self._reason is None

    @property
    def unavailable_reason(self) -> str | None:
        return self._reason

    def grab(self, roi: tuple[int, int, int, int] | None = None) -> Frame:  # pragma: no cover - OS path
        import mss

        if self._reason is not None:
            raise RuntimeError(f"screen capture unavailable: {self._reason}")
        with mss.mss() as sct:
            if roi is None:
                region = sct.monitors[0]  # the full virtual desktop
            else:
                x, y, w, h = roi
                region = {"left": x, "top": y, "width": w, "height": h}
            shot = sct.grab(region)
            self._seq += 1
            return Frame(
                width=int(shot.width),
                height=int(shot.height),
                pixels=bytes(shot.bgra),
                pixel_format="bgra32",
                seq=self._seq,
            )


def create_screen_source() -> ScreenCaptureSource:
    source = MssScreenCapture()
    if source.available():
        return source
    return UnavailableScreenCapture(
        source.unavailable_reason or "screen capture unavailable"
    )
