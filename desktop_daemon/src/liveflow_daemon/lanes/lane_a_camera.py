"""Lane A - the camera lane (plan SS5.1/SS5.4/SS5.5, SS6.1).

Pipeline: capture thread -> drop-oldest ring buffer -> inference
thread (newest frame, FPS-capped) -> tracker -> camera.detection
events on the hub (domain "vision").

Binding privacy rules (SS5.5, decision D4):
- The camera is OFF by default. It starts only via an explicit
  start() (the app's Lane A start command) - never at daemon start.
- While it runs, the lane's status carries the permanent indicator
  (`camera_on: true`) and every state change is published as a
  camera.status event, so app + tray can always show it.
- Frames live only in the ring buffer's RAM slots. This module has
  no code path that writes a frame anywhere.
- Detection METADATA history is opt-in (default off); when enabled,
  event payloads (label/direction/band/timestamp - no pixels) are
  appended to a JSONL file in the runtime directory.

Failure honesty: without a camera or a detector the lane reports
`unavailable` with the adapter's reason; start() then refuses with
that reason instead of pretending to run.
"""

from __future__ import annotations

import json
import threading
import time
from pathlib import Path

from ..runtime.event_hub import EventHub
from ..vision.capture import CaptureSource
from ..vision.detector import Detector
from ..vision.frames import RingBuffer
from ..vision.tracker import Tracker

DOMAIN = "vision"
EVENT_DETECTION = "camera.detection"
EVENT_STATUS = "camera.status"

HISTORY_FILE_NAME = "lane_a_history.jsonl"

STATE_OFF = "off"
STATE_RUNNING = "running"
STATE_UNAVAILABLE = "unavailable"
STATE_ERROR = "error"


class LaneUnavailableError(RuntimeError):
    """start() was requested on a lane whose adapters are missing."""


class LaneA:
    def __init__(
        self,
        capture: CaptureSource,
        detector: Detector,
        hub: EventHub,
        *,
        fps_cap: float = 10.0,
        ring_slots: int = 4,
        metadata_history_dir: Path | None = None,
        metadata_history_enabled: bool = False,
    ):
        if fps_cap <= 0:
            raise ValueError("fps_cap must be positive")
        self._capture = capture
        self._detector = detector
        self._hub = hub
        self._fps_cap = fps_cap
        # Resource-guard override (Phase 4, plan SS6.5): while set,
        # the EFFECTIVE cap is the override (guard level >= 2 caps
        # Lane A at 5 FPS); status always reports the effective cap.
        self._fps_override: float | None = None
        self._ring = RingBuffer(slots=ring_slots)
        self._tracker = Tracker()
        self._history_dir = metadata_history_dir
        self._history_enabled = bool(metadata_history_enabled and metadata_history_dir)
        # RLock: status() is called from inside locked lifecycle paths.
        self._lock = threading.RLock()
        self._stop = threading.Event()
        self._capture_thread: threading.Thread | None = None
        self._inference_thread: threading.Thread | None = None
        self._state = STATE_OFF
        self._error: str | None = None
        self._inference_count = 0
        self._events_emitted = 0
        self._started_at: float | None = None

    # -- availability -----------------------------------------------------

    @property
    def available(self) -> bool:
        return self._capture.available() and self._detector.available()

    @property
    def unavailable_reason(self) -> str | None:
        if not self._capture.available():
            return self._capture.unavailable_reason
        if not self._detector.available():
            return self._detector.unavailable_reason
        return None

    # -- lifecycle ----------------------------------------------------------

    def start(self) -> dict:
        with self._lock:
            if self._state == STATE_RUNNING:
                return self.status()
            if not self.available:
                raise LaneUnavailableError(
                    self.unavailable_reason or "lane A adapters unavailable"
                )
            self._stop.clear()
            self._ring.clear()
            self._tracker = Tracker()
            self._error = None
            try:
                self._capture.open()
            except Exception as error:  # hardware refused at open time
                self._state = STATE_ERROR
                self._error = f"camera open failed: {error}"
                self._publish_status()
                raise LaneUnavailableError(self._error) from error
            self._state = STATE_RUNNING
            self._started_at = time.monotonic()
            self._capture_thread = threading.Thread(
                target=self._capture_loop, name="lane-a-capture", daemon=True
            )
            self._inference_thread = threading.Thread(
                target=self._inference_loop, name="lane-a-inference", daemon=True
            )
            self._capture_thread.start()
            self._inference_thread.start()
            self._publish_status()
            return self.status()

    def stop(self) -> dict:
        """Stop the stream; safe to call in any state (idempotent)."""
        with self._lock:
            was_running = self._state == STATE_RUNNING
            self._stop.set()
            try:
                self._capture.close()
            except Exception:
                pass  # closing must never block a stop/panic path
            if self._state != STATE_UNAVAILABLE:
                self._state = STATE_OFF if self.available else STATE_UNAVAILABLE
            self._started_at = None
            status = self.status()
        if was_running:
            self._join_threads()
            self._publish_status()
        return status

    # -- resource guard (Phase 4) -------------------------------------------

    @property
    def effective_fps_cap(self) -> float:
        with self._lock:
            return self._fps_override if self._fps_override is not None \
                else self._fps_cap

    def set_fps_override(self, cap: float | None) -> None:
        """Set/clear the guard's FPS cap override (None = configured cap)."""
        if cap is not None and cap <= 0:
            raise ValueError("fps override must be positive or None")
        with self._lock:
            self._fps_override = cap

    def panic_stop(self) -> dict:
        """PanicStop path: identical stop semantics, called first by
        the daemon's /v1/panic before anything else happens."""
        return self.stop()

    def shutdown(self) -> None:
        self.stop()

    def _join_threads(self) -> None:
        for thread in (self._capture_thread, self._inference_thread):
            if thread is not None and thread.is_alive():
                thread.join(timeout=2.0)
        self._capture_thread = None
        self._inference_thread = None

    # -- worker loops ---------------------------------------------------------

    def _capture_loop(self) -> None:
        while not self._stop.is_set():
            try:
                frame = self._capture.read()
            except Exception as error:
                self._fail(f"camera read failed: {error}")
                return
            if frame is None:
                self._stop.wait(0.01)
                continue
            self._ring.push(frame)

    def _inference_loop(self) -> None:
        last_seq = -1
        while not self._stop.is_set():
            # The effective cap is read per iteration so a guard
            # override takes effect without restarting the lane.
            interval = 1.0 / self.effective_fps_cap
            started = time.monotonic()
            frame = self._ring.take_latest(after_seq=last_seq)
            if frame is not None:
                last_seq = frame.seq
                try:
                    detections = self._detector.detect(frame)
                except Exception as error:
                    self._fail(f"detector failed: {error}")
                    return
                self._inference_count += 1
                for event in self._tracker.update(detections):
                    self._emit_detection(event.payload())
            elapsed = time.monotonic() - started
            self._stop.wait(max(0.0, interval - elapsed))

    def _fail(self, message: str) -> None:
        with self._lock:
            if self._state == STATE_RUNNING:
                self._state = STATE_ERROR
                self._error = message
                self._stop.set()
                try:
                    self._capture.close()
                except Exception:
                    pass
        self._publish_status()

    # -- events + history -----------------------------------------------------

    def _emit_detection(self, payload: dict) -> None:
        self._hub.publish(EVENT_DETECTION, DOMAIN, payload)
        self._events_emitted += 1
        if self._history_enabled:
            self._append_history(payload)

    def _append_history(self, payload: dict) -> None:
        """Metadata-only history (opt-in). Payloads contain labels,
        directions, bands and ids - never pixels (SS5.5)."""
        assert self._history_dir is not None
        try:
            self._history_dir.mkdir(parents=True, exist_ok=True)
            record = {"ts": time.time(), **payload}
            with open(self._history_dir / HISTORY_FILE_NAME, "a", encoding="utf-8") as fh:
                fh.write(json.dumps(record) + "\n")
        except OSError:
            pass  # history is a convenience; its failure must not kill the lane

    def _publish_status(self) -> None:
        self._hub.publish(EVENT_STATUS, DOMAIN, self.status_payload())

    # -- status -----------------------------------------------------------------

    def status_payload(self) -> dict:
        with self._lock:
            state = self._state
            if state == STATE_OFF and not self.available:
                state = STATE_UNAVAILABLE
            return {
                "available": self.available,
                "state": state,
                "camera_on": self._state == STATE_RUNNING,
                "engine": self._detector.engine_name if self._detector.available() else None,
                "capture_engine": self._capture.engine_name if self._capture.available() else None,
                "reason": self._error or self.unavailable_reason,
                "fps_cap": self.effective_fps_cap,
                "frames_captured": self._ring.frames_in,
                "frames_dropped": self._ring.frames_dropped,
                "inference_count": self._inference_count,
                "events_emitted": self._events_emitted,
                "active_tracks": len(self._tracker.active_tracks),
                "metadata_history_enabled": self._history_enabled,
            }

    def status(self) -> dict:
        return self.status_payload()
