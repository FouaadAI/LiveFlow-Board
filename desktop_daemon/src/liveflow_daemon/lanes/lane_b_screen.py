"""Lane B - on-demand screen/ROI analysis (plan SS5.4, SS6.2).

Pipeline, strictly in the plan's order:
1. capture the ROI/full screen,
2. hash-cache lookup (pixel-identical region -> cached OCR result),
3. OCR first (text + layout blocks come from the OCR structure),
4. VLM only if OCR found nothing AND the caller asked for a
   description AND allow_vlm - in Phase 2 the VLM is the disabled
   D5 stub, so this step honestly reports `vlm_disabled` in the
   result notes instead of inventing a description.

Concurrency (plan SS5.4): one worker, one waiting slot, latest-wins.
A query that is running finishes; a query waiting in the slot is
discarded (its caller gets status "busy", note "superseded") when a
newer query arrives; every caller always gets a definitive result.

Frames are analysed in memory and discarded; only the OCR result is
cached (keyed by the frame hash) - no image ever reaches the disk.
"""

from __future__ import annotations

import threading
import time
import uuid
from concurrent.futures import Future

from ..vision.cache import ScreenResultCache, frame_cache_key
from ..vision.capture import ScreenCaptureSource
from ..vision.ocr import OcrEngine, OcrResult
from ..vision.vlm import VLM_TIMEOUT_S, DisabledVlm

STATE_READY = "ready"
STATE_BUSY = "busy"
STATE_UNAVAILABLE = "unavailable"

#: OCR mean-confidence below this counts as "OCR unsure" for the
#: text-or-object heuristic (plan SS6.2 step 2/4).
LOW_CONFIDENCE = 0.35


class _Job:
    def __init__(self, request: dict):
        self.request = request
        self.future: Future = Future()


class LaneB:
    def __init__(
        self,
        capture: ScreenCaptureSource,
        ocr: OcrEngine,
        vlm: DisabledVlm,
        cache: ScreenResultCache,
    ):
        self._capture = capture
        self._ocr = ocr
        self._vlm = vlm
        self._cache = cache
        self._condition = threading.Condition()
        self._waiting: _Job | None = None
        self._running = False
        self._closed = False
        self._worker = threading.Thread(
            target=self._work_loop, name="lane-b-worker", daemon=True
        )
        self._worker.start()
        self._queries = 0
        self._busy_answers = 0

    # -- availability -----------------------------------------------------

    @property
    def available(self) -> bool:
        return self._capture.available() and self._ocr.available()

    @property
    def unavailable_reason(self) -> str | None:
        if not self._capture.available():
            return self._capture.unavailable_reason
        if not self._ocr.available():
            return self._ocr.unavailable_reason
        return None

    # -- submission ---------------------------------------------------------

    def submit(self, request: dict) -> Future:
        """Queue a screen.query request; latest-wins on the wait slot."""
        job = _Job(request)
        with self._condition:
            if self._closed:
                job.future.set_result(
                    self._result(request, status="error", source="none",
                                 notes=["lane_b_closed"])
                )
                return job.future
            if self._waiting is not None:
                superseded = self._waiting
                self._busy_answers += 1
                superseded.future.set_result(
                    self._result(
                        superseded.request, status="busy", source="none",
                        notes=["superseded_by_newer_request"],
                    )
                )
            self._waiting = job
            self._condition.notify()
        return job.future

    def query(self, request: dict, timeout_s: float = 30.0) -> dict:
        """Synchronous facade over submit() (API handler + tests)."""
        future = self.submit(request)
        try:
            return future.result(timeout=timeout_s)
        except TimeoutError:
            return self._result(
                request, status="timeout", source="none",
                notes=["analysis did not finish within the request timeout"],
            )

    def panic_stop(self) -> None:
        """Drop the waiting query immediately (PanicStop path)."""
        with self._condition:
            if self._waiting is not None:
                waiting = self._waiting
                self._waiting = None
                waiting.future.set_result(
                    self._result(waiting.request, status="error", source="none",
                                 notes=["panic_stop"])
                )

    def shutdown(self) -> None:
        self.panic_stop()
        with self._condition:
            self._closed = True
            self._condition.notify_all()
        self._cache.close()

    # -- worker -------------------------------------------------------------

    def _work_loop(self) -> None:
        while True:
            with self._condition:
                while self._waiting is None and not self._closed:
                    self._condition.wait(timeout=0.5)
                if self._closed and self._waiting is None:
                    return
                job = self._waiting
                self._waiting = None
                self._running = True
            try:
                result = self._execute(job.request)
            except Exception as error:  # a lane failure must stay a result
                result = self._result(
                    job.request, status="error", source="none",
                    notes=[f"lane_b_error: {error}"],
                )
            with self._condition:
                self._running = False
                self._queries += 1
            if not job.future.done():
                job.future.set_result(result)

    def _execute(self, request: dict) -> dict:
        started = time.monotonic()
        mode = request.get("mode", "fullscreen")
        roi = request.get("roi")
        roi_tuple = None
        if mode == "roi" and isinstance(roi, dict):
            roi_tuple = (
                int(roi["x"]), int(roi["y"]),
                int(roi["width"]), int(roi["height"]),
            )
        frame = self._capture.grab(roi_tuple)
        key = frame_cache_key(frame)
        cached = self._cache.get(key)
        if cached is not None:
            return self._result(
                request, status="ok", source="cache", ocr=cached,
                elapsed_ms=(time.monotonic() - started) * 1000.0,
                cache_hit=True,
            )
        ocr = self._ocr.recognize(frame)
        self._cache.put(key, ocr)
        notes: list[str] = []
        description = None
        source = "ocr"
        wants_description = bool(request.get("question"))
        ocr_empty = not ocr.text.strip() or ocr.mean_confidence < LOW_CONFIDENCE
        if ocr_empty and wants_description and request.get("allow_vlm", True):
            if self._vlm.available():
                # Unreachable in Phase 2 (D5 stub); the real backend
                # lands behind this seam with VLM_TIMEOUT_S enforced.
                description = self._vlm.describe(frame, request.get("question"))
                source = "vlm"
            else:
                notes.append("vlm_disabled")
        return self._result(
            request, status="ok", source=source, ocr=ocr,
            description=description,
            elapsed_ms=(time.monotonic() - started) * 1000.0,
            cache_hit=False, notes=notes,
        )

    # -- result + status ------------------------------------------------------

    def _result(
        self,
        request: dict,
        *,
        status: str,
        source: str,
        ocr: OcrResult | None = None,
        description: str | None = None,
        elapsed_ms: float = 0.0,
        cache_hit: bool = False,
        notes: list[str] | None = None,
    ) -> dict:
        return {
            "request_id": str(request.get("request_id") or uuid.uuid4()),
            "status": status,
            "source": source,
            "text": ocr.text if ocr is not None else None,
            "blocks": [b.to_wire() for b in ocr.blocks] if ocr is not None else [],
            "description": description,
            "elapsed_ms": round(elapsed_ms, 3),
            "cache_hit": cache_hit,
            "engine": ocr.engine if ocr is not None else None,
            "notes": notes or [],
        }

    def status_payload(self) -> dict:
        with self._condition:
            busy = self._running or self._waiting is not None
        return {
            "available": self.available,
            "state": STATE_UNAVAILABLE if not self.available
                     else (STATE_BUSY if busy else STATE_READY),
            "engine": self._ocr.engine_name if self._ocr.available() else None,
            "reason": self.unavailable_reason,
            "vlm": "disabled",
            "queries": self._queries,
            "busy_answers": self._busy_answers,
            "cache_entries": self._cache.entries,
            "cache_hits": self._cache.hits,
            "cache_misses": self._cache.misses,
        }

    # Referenced by the VLM seam documentation; kept importable so the
    # timeout constant has exactly one home.
    vlm_timeout_s = VLM_TIMEOUT_S
