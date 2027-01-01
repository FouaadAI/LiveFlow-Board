"""Object detection: the adapter boundary for Lane A.

The daemon core never imports a vision runtime at module level. Real
engines (OpenVINO first - it reads ONNX and IR models and is Intel's
own stack for the Iris Xe; ONNX Runtime second) are loaded lazily
inside their adapter, and only when a model file is configured. The
model file itself is a downloaded asset (models/manifest.json), never
committed to the repo.

When no engine or no model is available the factory returns an
UnavailableDetector with an honest reason; Lane A then reports itself
unavailable instead of pretending to see (LiveFlow honesty rule).

Post-processing that is pure logic (NMS, letterbox math) lives here as
plain functions on lists so it is unit-testable without numpy.
"""

from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path
from typing import Protocol

from .frames import Frame

#: COCO class names in model output order (YOLO v8/11 export order).
COCO_LABELS: tuple[str, ...] = (
    "person", "bicycle", "car", "motorcycle", "airplane", "bus", "train",
    "truck", "boat", "traffic light", "fire hydrant", "stop sign",
    "parking meter", "bench", "bird", "cat", "dog", "horse", "sheep",
    "cow", "elephant", "bear", "zebra", "giraffe", "backpack", "umbrella",
    "handbag", "tie", "suitcase", "frisbee", "skis", "snowboard",
    "sports ball", "kite", "baseball bat", "baseball glove", "skateboard",
    "surfboard", "tennis racket", "bottle", "wine glass", "cup", "fork",
    "knife", "spoon", "bowl", "banana", "apple", "sandwich", "orange",
    "broccoli", "carrot", "hot dog", "pizza", "donut", "cake", "chair",
    "couch", "potted plant", "bed", "dining table", "toilet", "tv",
    "laptop", "mouse", "remote", "keyboard", "cell phone", "microwave",
    "oven", "toaster", "sink", "refrigerator", "book", "clock", "vase",
    "scissors", "teddy bear", "hair drier", "toothbrush",
)

ENV_MODEL = "LIVEFLOW_DAEMON_YOLO_MODEL"
ENV_CONFIDENCE = "LIVEFLOW_DAEMON_YOLO_CONF"
ENV_INPUT_SIZE = "LIVEFLOW_DAEMON_YOLO_SIZE"

DEFAULT_CONFIDENCE = 0.35
DEFAULT_INPUT_SIZE = 640


@dataclass(frozen=True)
class Detection:
    """One detected object, box normalized to the source frame."""

    label: str
    confidence: float
    bbox_norm: tuple[float, float, float, float]  # x_min, y_min, x_max, y_max

    @property
    def center_x(self) -> float:
        return (self.bbox_norm[0] + self.bbox_norm[2]) / 2.0

    @property
    def area(self) -> float:
        width = max(0.0, self.bbox_norm[2] - self.bbox_norm[0])
        height = max(0.0, self.bbox_norm[3] - self.bbox_norm[1])
        return width * height


def _iou(a: Detection, b: Detection) -> float:
    ax0, ay0, ax1, ay1 = a.bbox_norm
    bx0, by0, bx1, by1 = b.bbox_norm
    ix0, iy0 = max(ax0, bx0), max(ay0, by0)
    ix1, iy1 = min(ax1, bx1), min(ay1, by1)
    if ix1 <= ix0 or iy1 <= iy0:
        return 0.0
    inter = (ix1 - ix0) * (iy1 - iy0)
    union = a.area + b.area - inter
    return inter / union if union > 0 else 0.0


def nms(detections: list[Detection], iou_threshold: float = 0.45) -> list[Detection]:
    """Greedy per-label non-maximum suppression (pure, testable)."""
    kept: list[Detection] = []
    for candidate in sorted(detections, key=lambda d: d.confidence, reverse=True):
        if any(
            other.label == candidate.label and _iou(other, candidate) > iou_threshold
            for other in kept
        ):
            continue
        kept.append(candidate)
    return kept


class Detector(Protocol):
    """The seam every detection engine sits behind."""

    engine_name: str

    def available(self) -> bool: ...

    @property
    def unavailable_reason(self) -> str | None: ...

    def detect(self, frame: Frame) -> list[Detection]: ...


class UnavailableDetector:
    engine_name = "none"

    def __init__(self, reason: str):
        self._reason = reason

    def available(self) -> bool:
        return False

    @property
    def unavailable_reason(self) -> str | None:
        return self._reason

    def detect(self, frame: Frame) -> list[Detection]:
        raise RuntimeError(f"detector unavailable: {self._reason}")


class _TensorYoloDetector:
    """Shared YOLO post-processing for tensor-backed engines.

    Subclasses provide `_infer_tensor(frame) -> rows`, where rows are
    (cx, cy, w, h, [class scores]) tuples in letterboxed input pixels.
    Keeping the numpy/tensor work in the subclass keeps this class -
    and therefore the geometry - importable and testable anywhere.
    """

    engine_name = "tensor"

    def __init__(self, model_path: Path, input_size: int, confidence: float):
        self._model_path = model_path
        self._input_size = input_size
        self._confidence = confidence
        self._reason: str | None = None

    def available(self) -> bool:
        return self._reason is None

    @property
    def unavailable_reason(self) -> str | None:
        return self._reason

    @property
    def model_path(self) -> Path:
        return self._model_path

    def _infer_tensor(self, frame: Frame):  # pragma: no cover - engine path
        raise NotImplementedError

    def detect(self, frame: Frame) -> list[Detection]:
        rows = self._infer_tensor(frame)
        size = float(self._input_size)
        detections: list[Detection] = []
        for cx, cy, w, h, scores in rows:
            best = max(range(len(scores)), key=lambda i: scores[i])
            score = float(scores[best])
            if score < self._confidence:
                continue
            label = COCO_LABELS[best] if best < len(COCO_LABELS) else f"class_{best}"
            # Letterbox used a uniform scale + symmetric padding, so
            # normalized coordinates survive the mapping unchanged.
            detections.append(
                Detection(
                    label=label,
                    confidence=score,
                    bbox_norm=(
                        min(1.0, max(0.0, (cx - w / 2.0) / size)),
                        min(1.0, max(0.0, (cy - h / 2.0) / size)),
                        min(1.0, max(0.0, (cx + w / 2.0) / size)),
                        min(1.0, max(0.0, (cy + h / 2.0) / size)),
                    ),
                )
            )
        return nms(detections)


class OpenVinoYoloDetector(_TensorYoloDetector):
    """YOLO via OpenVINO (reads .onnx and .xml IR; GPU->CPU fallback).

    This is the plan's primary Lane A engine (SS6.1): OpenVINO is the
    fastest honest path on the Iris Xe. All openvino/numpy imports are
    lazy so the daemon starts fine without the optional 'vision' extra.
    """

    engine_name = "openvino"

    def __init__(self, model_path: Path, input_size: int = DEFAULT_INPUT_SIZE,
                 confidence: float = DEFAULT_CONFIDENCE):
        super().__init__(model_path, input_size, confidence)
        self._compiled = None
        try:
            import openvino as ov  # noqa: F401  (lazy by design)
        except ImportError:
            self._reason = (
                "openvino is not installed (optional 'vision' extra); "
                "Lane A inference is unavailable on this machine"
            )

    def _ensure_compiled(self):  # pragma: no cover - engine path
        if self._compiled is not None:
            return self._compiled
        import numpy as np
        import openvino as ov

        core = ov.Core()
        model = core.read_model(str(self._model_path))
        device = "GPU" if "GPU" in core.available_devices else "CPU"
        self._compiled = core.compile_model(model, device)
        self._np = np
        return self._compiled

    def _infer_tensor(self, frame: Frame):  # pragma: no cover - engine path
        import numpy as np

        compiled = self._ensure_compiled()
        size = self._input_size
        # Letterbox the RGB frame to size x size with numpy only.
        src = np.frombuffer(frame.pixels, dtype=np.uint8)
        channels = 4 if frame.pixel_format == "bgra32" else 3
        src = src.reshape((frame.height, frame.width, channels))[:, :, :3]
        if frame.pixel_format == "bgr24":
            src = src[:, :, ::-1]
        scale = min(size / frame.width, size / frame.height)
        new_w, new_h = int(frame.width * scale), int(frame.height * scale)
        # Nearest-neighbour resize via index sampling (no cv2 dependency).
        ys = (np.arange(new_h) / scale).astype(int)
        xs = (np.arange(new_w) / scale).astype(int)
        resized = src[ys][:, xs]
        canvas = np.full((size, size, 3), 114, dtype=np.uint8)
        y0, x0 = (size - new_h) // 2, (size - new_w) // 2
        canvas[y0:y0 + new_h, x0:x0 + new_w] = resized
        tensor = canvas.transpose(2, 0, 1)[None].astype(np.float32) / 255.0
        output = compiled([tensor])[compiled.output(0)]
        # YOLO v8/11 export shape: (1, 84, N) -> rows of (cx, cy, w, h, scores)
        preds = output[0].transpose(1, 0)
        return [
            (float(r[0]), float(r[1]), float(r[2]), float(r[3]),
             [float(v) for v in r[4:]])
            for r in preds
        ]


class OnnxYoloDetector(_TensorYoloDetector):
    """YOLO via ONNX Runtime (secondary path when OpenVINO is absent)."""

    engine_name = "onnxruntime"

    def __init__(self, model_path: Path, input_size: int = DEFAULT_INPUT_SIZE,
                 confidence: float = DEFAULT_CONFIDENCE):
        super().__init__(model_path, input_size, confidence)
        self._session = None
        try:
            import onnxruntime  # noqa: F401  (lazy by design)
        except ImportError:
            self._reason = (
                "onnxruntime is not installed (optional 'vision' extra); "
                "Lane A inference is unavailable on this machine"
            )

    def _infer_tensor(self, frame: Frame):  # pragma: no cover - engine path
        import numpy as np
        import onnxruntime as ort

        if self._session is None:
            self._session = ort.InferenceSession(
                str(self._model_path), providers=["CPUExecutionProvider"]
            )
        size = self._input_size
        src = np.frombuffer(frame.pixels, dtype=np.uint8)
        channels = 4 if frame.pixel_format == "bgra32" else 3
        src = src.reshape((frame.height, frame.width, channels))[:, :, :3]
        if frame.pixel_format == "bgr24":
            src = src[:, :, ::-1]
        scale = min(size / frame.width, size / frame.height)
        new_w, new_h = int(frame.width * scale), int(frame.height * scale)
        ys = (np.arange(new_h) / scale).astype(int)
        xs = (np.arange(new_w) / scale).astype(int)
        resized = src[ys][:, xs]
        canvas = np.full((size, size, 3), 114, dtype=np.uint8)
        y0, x0 = (size - new_h) // 2, (size - new_w) // 2
        canvas[y0:y0 + new_h, x0:x0 + new_w] = resized
        tensor = canvas.transpose(2, 0, 1)[None].astype(np.float32) / 255.0
        name = self._session.get_inputs()[0].name
        output = self._session.run(None, {name: tensor})[0]
        preds = output[0].transpose(1, 0)
        return [
            (float(r[0]), float(r[1]), float(r[2]), float(r[3]),
             [float(v) for v in r[4:]])
            for r in preds
        ]


def create_detector(env: dict[str, str] | None = None) -> Detector:
    """Build the best available detector; never raises.

    Order (plan SS6.1): OpenVINO first, ONNX Runtime second, honest
    unavailability last. A model file is mandatory - without one there
    is nothing to infer with, and the daemon says so.
    """
    env = os.environ if env is None else env
    raw_conf = env.get(ENV_CONFIDENCE, "")
    try:
        confidence = float(raw_conf) if raw_conf else DEFAULT_CONFIDENCE
    except ValueError:
        confidence = DEFAULT_CONFIDENCE
    raw_size = env.get(ENV_INPUT_SIZE, "")
    try:
        input_size = int(raw_size) if raw_size else DEFAULT_INPUT_SIZE
    except ValueError:
        input_size = DEFAULT_INPUT_SIZE

    model_raw = env.get(ENV_MODEL, "").strip()
    if not model_raw:
        return UnavailableDetector(
            f"no YOLO model configured ({ENV_MODEL} is unset); model files "
            "are downloaded assets - see desktop_daemon/models/manifest.json"
        )
    model_path = Path(model_raw)
    if not model_path.is_file():
        return UnavailableDetector(f"YOLO model file not found: {model_path}")

    openvino = OpenVinoYoloDetector(model_path, input_size, confidence)
    if openvino.available():
        return openvino
    onnx = OnnxYoloDetector(model_path, input_size, confidence)
    if onnx.available():
        return onnx
    return UnavailableDetector(
        "no inference runtime installed: " + (openvino.unavailable_reason or "")
    )
