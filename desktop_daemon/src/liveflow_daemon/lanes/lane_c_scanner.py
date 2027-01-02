"""Lane C - the background full-screen scanner (plan SS5.4, SS6.3).

Pipeline: every 0.5 s the lane grabs the full screen, downscales it
to a 320 px grayscale thumbnail and compares it with the last SCANNED
frame (dHash Hamming distance + pixel-diff ratio). Only a real change
opens the diff gate; a quiet screen produces zero scans and zero load
beyond the grab itself (the Phase 4 DoD proves this by counting).

A scan walks the 512x512 tile grid (32 px overlap). Each tile carries
its own thumbnail hash: tiles whose hash matches the previous scan
reuse that scan's finding and index entry verbatim; only changed
tiles run through OCR. OCR pace is capped at 2 tiles per 250 ms, and
between tiles the lane yields to Lane B (the user-triggered lane
always wins, SS5.4 priority: B > A > C): while Lane B is busy the
scan pauses mid-way instead of competing for the OCR engine.

Findings are HEURISTIC classifications of the tile's OCR text
(keyword lists below - documented as heuristics in the contract, not
UI understanding): error words beat dialog words beat input-field
patterns; anything else with text is a plain `text` finding. Exactly
one finding per text-bearing tile, with the tile text (<= 500 chars)
as excerpt and the OCR mean confidence when the engine reported any.

After each scan the lane publishes a `screen.scan` event (domain
"vision", payload = the scan object of contracts/screen_scan) and
writes the tile texts into the SQLite/FTS5 scan index. Full text
lives only in that index; frame bytes are never persisted (privacy
construction rule, mirroring Lane A SS5.5).

Control surface:
- start()/stop() run the background diff-gate loop (default OFF,
  like Lane A's camera default - scanning is opt-in).
- scan_now() performs one manual snapshot; it works without the
  loop and coalesces with an in-flight scan (returns its result).
- set_guard_paused() is the resource guard's hold (level >= 1).
- panic_stop() aborts loop and in-flight scan; shutdown() also
  closes the index cleanly.
"""

from __future__ import annotations

import re
import threading
import time
from concurrent.futures import Future
from typing import Callable

from ..runtime.event_hub import EventHub
from ..runtime.events import utc_now_iso
from ..vision.capture import ScreenCaptureSource
from ..vision.frames import Frame
from ..vision.imaging import (
    crop_frame,
    dhash64,
    grayscale_thumbnail,
    hamming_distance,
    pixel_diff_ratio,
    tile_grid,
)
from ..vision.ocr import OcrEngine
from ..vision.scan_index import ScanIndex
from .lane_a_camera import LaneUnavailableError

DOMAIN = "vision"
EVENT_SCAN = "screen.scan"

STATE_OFF = "off"
STATE_SCANNING = "scanning"
STATE_PAUSED = "paused"
STATE_UNAVAILABLE = "unavailable"
STATE_ERROR = "error"

#: Diff gate (plan SS6.3): scan when the thumbnail's dHash moved at
#: least this far from the last scanned frame, OR ...
HAMMING_THRESHOLD = 6
#: ... when more than this fraction of thumbnail pixels changed.
PIXEL_DIFF_THRESHOLD = 0.02

DEFAULT_POLL_INTERVAL_S = 0.5
#: Pace cap: at most 2 OCR tiles per 250 ms -> 0.125 s between tiles.
DEFAULT_TILE_PACE_S = 0.125

# -- finding classification heuristics (keyword lists, plan SS6.3) ------
#
# These lists are the whole "understanding" Lane C has of a tile: if
# the OCR text contains an error word, the tile is an `error` finding,
# and so on. They are heuristics over text, never UI semantics - the
# contract says so and so does the app.

ERROR_WORDS = frozenset({
    "error", "fehler", "failed", "exception", "warning", "warnung",
    "critical", "kritisch", "ungültig", "invalid", "failure",
    "crashed", "absturz", "fatal", "denied", "abgelehnt",
})
DIALOG_WORDS = frozenset({
    "ok", "cancel", "abbrechen", "speichern", "löschen", "delete",
    "save", "yes", "no", "ja", "nein", "retry", "wiederholen",
    "close", "schließen", "apply", "übernehmen", "discard",
    "verwerfen", "continue", "weiter",
})
#: A dialog is a SHORT text carrying dialog words (a button row), not
#: a document that happens to contain the word "ok".
DIALOG_MAX_WORDS = 20

INPUT_PATTERNS = (
    re.compile(r"\benter\b.{0,40}", re.IGNORECASE),
    re.compile(r"type here", re.IGNORECASE),
    re.compile(r"suchen", re.IGNORECASE),
    re.compile(r"\bsearch\b", re.IGNORECASE),
    re.compile(r"eingeben", re.IGNORECASE),
    re.compile(r"placeholder", re.IGNORECASE),
    re.compile(r"\.\.\.\s*$"),
)

_WORD_RE = re.compile(r"[^\W_]+", re.UNICODE)


def classify_text(text: str) -> str:
    """Heuristic finding kind for one tile's OCR text (SS6.3).

    Strength order: error > dialog > input > text. The caller only
    classifies non-empty text; empty tiles produce no finding.
    """
    words = [w.lower() for w in _WORD_RE.findall(text)]
    word_set = set(words)
    if word_set & ERROR_WORDS:
        return "error"
    if len(words) <= DIALOG_MAX_WORDS and word_set & DIALOG_WORDS:
        return "dialog"
    if any(pattern.search(text) for pattern in INPUT_PATTERNS):
        return "input"
    return "text"


class LaneC:
    def __init__(
        self,
        capture: ScreenCaptureSource,
        ocr: OcrEngine,
        hub: EventHub,
        index: ScanIndex,
        *,
        poll_interval_s: float = DEFAULT_POLL_INTERVAL_S,
        tile_pace_s: float = DEFAULT_TILE_PACE_S,
        pause_check: Callable[[], bool] | None = None,
        clock: Callable[[], float] = time.monotonic,
        sleep: Callable[[float], None] = time.sleep,
    ):
        if poll_interval_s <= 0:
            raise ValueError("poll_interval_s must be positive")
        if tile_pace_s < 0:
            raise ValueError("tile_pace_s must be >= 0")
        self._capture = capture
        self._ocr = ocr
        self._hub = hub
        self._index = index
        self._poll_interval_s = float(poll_interval_s)
        self._tile_pace_s = float(tile_pace_s)
        self._pause_check = pause_check
        self._clock = clock
        self._sleep = sleep

        self._lock = threading.RLock()
        self._stop = threading.Event()
        self._thread: threading.Thread | None = None
        self._running = False
        self._guard_paused = False
        self._closed = False
        self._error: str | None = None

        # Scan coalescing: at most one scan runs; ticks arriving
        # during a scan merge into at most one follow-up scan.
        self._scan_lock = threading.Lock()
        self._in_flight: Future | None = None
        self._follow_up = False
        self._abort_scan = threading.Event()

        # Diff-gate baseline: the last frame that was actually scanned.
        self._last_thumb = None
        self._last_hash: int | None = None
        # Previous scan's per-tile state, keyed by (col, row).
        self._prev_tiles: dict[tuple[int, int], dict] = {}
        self._prev_tiles_loaded = False

        self._scans_completed = 0
        self._quiet_ticks = 0
        self._tiles_scanned = 0
        self._findings_total = 0
        self._last_scan_at: str | None = None
        self._last_frame_hash: str | None = None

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

    @property
    def is_busy(self) -> bool:
        """True while a scan is executing (used for guard/soak views)."""
        return self._in_flight is not None and not self._in_flight.done()

    # -- background loop ----------------------------------------------------

    def start(self) -> dict:
        with self._lock:
            if self._running:
                return self.status_payload()
            if not self.available:
                raise LaneUnavailableError(
                    self.unavailable_reason or "lane C adapters unavailable"
                )
            if self._closed:
                raise LaneUnavailableError("lane C is shut down")
            self._error = None
            self._stop.clear()
            self._running = True
            self._thread = threading.Thread(
                target=self._loop, name="lane-c-scanner", daemon=True
            )
            self._thread.start()
            return self.status_payload()

    def stop(self) -> dict:
        with self._lock:
            self._running = False
            self._stop.set()
            thread = self._thread
        if thread is not None and thread.is_alive() and \
                thread is not threading.current_thread():
            thread.join(timeout=2.0)
        with self._lock:
            if self._thread is thread:
                self._thread = None
            return self.status_payload()

    def _loop(self) -> None:
        while not self._stop.is_set():
            try:
                self.tick()
            except Exception as error:  # a loop failure stops the lane honestly
                with self._lock:
                    self._error = f"lane C loop failed: {error}"
                    self._running = False
                return
            self._stop.wait(self._poll_interval_s)

    def tick(self) -> bool:
        """One diff-gate iteration; True when a scan ran.

        Public for tests and the soak tool: the background loop is
        just `tick()` + the poll interval. A guard pause or an
        unavailable adapter makes the tick a no-op (not a quiet tick -
        quiet means "screen seen and unchanged").
        """
        with self._lock:
            if self._guard_paused or self._closed or not self.available:
                return False
        frame = self._capture.grab(None)
        thumb = grayscale_thumbnail(frame)
        digest = dhash64(thumb)
        with self._lock:
            last_thumb, last_hash = self._last_thumb, self._last_hash
        if last_thumb is not None and last_hash is not None:
            changed = (
                hamming_distance(digest, last_hash) >= HAMMING_THRESHOLD
                or pixel_diff_ratio(thumb, last_thumb) > PIXEL_DIFF_THRESHOLD
            )
            if not changed:
                with self._lock:
                    self._quiet_ticks += 1
                return False
        self._scan_and_record(frame, thumb, digest)
        return True

    # -- scanning -------------------------------------------------------------

    def scan_now(self, timeout_s: float = 30.0) -> dict:
        """One manual full-screen snapshot (works without the loop).

        Coalescing: if a scan is already running, this call waits for
        it and returns ITS result instead of starting a second scan.
        Raises LaneUnavailableError when the adapters are missing and
        TimeoutError when no result arrives within `timeout_s`.
        """
        if not self.available:
            raise LaneUnavailableError(
                self.unavailable_reason or "lane C adapters unavailable"
            )
        if self._closed:
            raise LaneUnavailableError("lane C is shut down")
        return self._scan_and_record(None, None, None, timeout_s=timeout_s)

    def _scan_and_record(self, frame: Frame | None, thumb, digest,
                         timeout_s: float | None = None) -> dict:
        """Run (or join) the single in-flight scan and record it."""
        with self._lock:
            in_flight = self._in_flight
            if in_flight is not None and not in_flight.done():
                future = in_flight
                owner = False
            else:
                future = Future()
                self._in_flight = future
                owner = True
        if not owner:
            # Coalesced caller: share the running scan's result.
            return future.result(timeout=timeout_s)
        try:
            result = self._execute_scan(frame, thumb, digest)
        except BaseException as error:
            future.set_exception(error)
            with self._lock:
                if self._in_flight is future:
                    self._in_flight = None
            raise
        future.set_result(result)
        with self._lock:
            if self._in_flight is future:
                self._in_flight = None
            follow_up = self._follow_up
            self._follow_up = False
        if follow_up and not self._stop.is_set():
            # Ticks during the scan merged into exactly one follow-up.
            self.tick()
        return result

    def request_follow_up(self) -> None:
        """Ask for one coalesced follow-up scan after the current one."""
        with self._lock:
            if self._in_flight is not None and not self._in_flight.done():
                self._follow_up = True

    def _execute_scan(self, frame: Frame | None, thumb, digest) -> dict:
        if frame is None:
            frame = self._capture.grab(None)
            thumb = grayscale_thumbnail(frame)
            digest = dhash64(thumb)
        self._abort_scan.clear()
        if not self._prev_tiles_loaded:
            # Restart continuity: reuse survives in the index itself.
            with self._lock:
                self._prev_tiles = {
                    key: dict(entry)
                    for key, entry in self._index.latest_tiles().items()
                }
                self._prev_tiles_loaded = True
        tiles = tile_grid(frame.width, frame.height)
        findings: list[dict] = []
        entries: list[dict] = []
        current_tiles: dict[tuple[int, int], dict] = {}
        changed = 0
        ocr_done = 0
        for tile in tiles:
            self._wait_while_paused()
            if self._abort_scan.is_set():
                raise LaneUnavailableError("scan aborted by panic stop")
            crop = crop_frame(frame, tile.x, tile.y, tile.width, tile.height)
            tile_hash = f"{dhash64(grayscale_thumbnail(crop)):016x}"
            previous = self._prev_tiles.get(tile.key)
            if previous is not None and previous.get("tile_hash") == tile_hash:
                entry = dict(previous)
            else:
                changed += 1
                if ocr_done > 0 and self._tile_pace_s > 0:
                    self._sleep(self._tile_pace_s)  # pace cap (SS6.3)
                result = self._ocr.recognize(crop)
                ocr_done += 1
                text = result.text.strip()
                if text:
                    entry = {
                        "col": tile.col, "row": tile.row,
                        "kind": classify_text(text),
                        "text": text[:500],
                        "confidence": (
                            round(result.mean_confidence, 4)
                            if result.blocks else None
                        ),
                        "tile_hash": tile_hash,
                    }
                else:
                    entry = {
                        "col": tile.col, "row": tile.row, "kind": "unknown",
                        "text": "", "confidence": None,
                        "tile_hash": tile_hash,
                    }
            current_tiles[tile.key] = entry
            if entry["text"]:
                entries.append(entry)
                finding: dict = {
                    "tile": {"col": tile.col, "row": tile.row},
                    "kind": entry["kind"],
                    "text_excerpt": entry["text"][:500],
                }
                if entry.get("confidence") is not None:
                    finding["confidence"] = entry["confidence"]
                findings.append(finding)
        frame_hash = f"{digest:016x}"
        scan_id = self._index.add_scan(
            frame_hash=frame_hash, tiles_total=len(tiles),
            tiles_changed=changed, entries=entries,
        )
        scan = {
            "scan_id": scan_id,
            "frame_hash": frame_hash,
            "tiles_changed": changed,
            "tiles_total": len(tiles),
            "findings": findings,
            "full_text_ref": scan_id,
        }
        with self._lock:
            self._prev_tiles = current_tiles
            self._prev_tiles_loaded = True
            self._last_thumb = thumb
            self._last_hash = digest
            self._scans_completed += 1
            self._tiles_scanned += len(tiles)
            self._findings_total += len(findings)
            self._last_scan_at = utc_now_iso()
            self._last_frame_hash = frame_hash
        self._hub.publish(EVENT_SCAN, DOMAIN, scan)
        return scan

    def _wait_while_paused(self) -> None:
        """Yield to Lane B between tiles (priority B > C, SS5.4)."""
        if self._pause_check is None:
            return
        while self._pause_check() and not self._abort_scan.is_set() \
                and not self._stop.is_set():
            self._sleep(0.05)

    def search_index(self, query: str, limit: int = 20) -> list[dict]:
        """FTS5 search over the scan index (screen_search_response rows)."""
        return self._index.search(query, limit)

    # -- guard + lifecycle ------------------------------------------------------

    def set_guard_paused(self, paused: bool) -> None:
        """Resource-guard hold (level >= 1): the loop stops scanning."""
        with self._lock:
            self._guard_paused = bool(paused)

    @property
    def guard_paused(self) -> bool:
        with self._lock:
            return self._guard_paused

    def panic_stop(self) -> dict:
        """PanicStop: abort any in-flight scan and stop the loop."""
        self._abort_scan.set()
        self.stop()
        return self.status_payload()

    def shutdown(self) -> None:
        self.panic_stop()
        with self._lock:
            self._closed = True
        self._index.close()

    # -- status -------------------------------------------------------------------

    def status_payload(self) -> dict:
        with self._lock:
            if not self.available:
                state = STATE_UNAVAILABLE
            elif self._error is not None:
                state = STATE_ERROR
            elif self._running and self._guard_paused:
                state = STATE_PAUSED
            elif self._running:
                state = STATE_SCANNING
            else:
                state = STATE_OFF
            return {
                "available": self.available,
                "state": state,
                "capture_engine": (
                    self._capture.engine_name if self._capture.available() else None
                ),
                "ocr_engine": (
                    self._ocr.engine_name if self._ocr.available() else None
                ),
                "reason": self._error or self.unavailable_reason,
                "scans_completed": self._scans_completed,
                "quiet_ticks": self._quiet_ticks,
                "tiles_scanned": self._tiles_scanned,
                "findings_total": self._findings_total,
                "index_entries": self._index.entries,
                "index_bytes": self._index.size_bytes,
                "last_scan_at": self._last_scan_at,
                "last_frame_hash": self._last_frame_hash,
                "paused_by_guard": self._guard_paused,
            }
