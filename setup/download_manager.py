"""LiveFlow OS - setup/download_manager.py

Download feedback manager (Phase 2b, item 8).

Feedback contract (ptompt.md §2b / liveflow_os_reference.md §3c):
  - progress bar data: MB done/total, speed MB/s, ETA seconds, free MB after
  - cancel: marks cancelled, discards partial data ('partial_discarded')
  - pre-download storage warning when a download needs > 50 MB
  - cleanup hint when free space < 1000 MB (1 GB)

Memory-only registry: state lives in Python objects, never in a DB. Time
is injectable for deterministic speed/ETA tests (fake_time callable).
"""

from __future__ import annotations
import threading
import time as _time
from dataclasses import dataclass, field
from typing import Any, Callable, Dict, List, Optional

# thresholds
STORAGE_WARNING_MB = 50.0    # pre-download warning above this size
CLEANUP_HINT_FREE_MB = 1000.0  # cleanup hint when free space below this

# progress sampling: ignore deltas below this wall-time to avoid absurd
# speed spikes from clock granularity; fall back to a nominal 1 MB/s
MIN_SAMPLE_DT = 0.001
SAMPLE_NOMINAL_MB_S = 1.0

Status = str
STATUS_RUNNING = "running"
STATUS_CANCELLED = "cancelled"
STATUS_DONE = "done"
STATUS_FAILED = "failed"


@dataclass
class DownloadItem:
    """One requested download (voice, model, recitation, update)."""
    name: str
    total_mb: float
    url: Optional[str] = None
    started_at: Optional[float] = None
    done_mb: float = 0.0
    last_sample_time: float = 0.0
    speed_mb_s: float = 0.0
    status: Status = STATUS_RUNNING
    partial_discarded: bool = field(default=False, init=False)


class DownloadManager:
    """Tracks running downloads, computes progress, cancellations, storage hints."""

    def __init__(self,
                 time_fn: Optional[Callable[[], float]] = None) -> None:
        self._lock = threading.Lock()
        # injectable monotonic-ish clock (tests use a fake timeline)
        self._time_fn = time_fn or _time.time
        self._items: Dict[str, DownloadItem] = {}
        self._free_after: Dict[str, float] = {}

    # ------------------------------------------------------------------
    def start(self, item: DownloadItem) -> None:
        """Register a new download; duplicate names are rejected."""
        if not isinstance(item, DownloadItem):
            raise ValueError("item must be a DownloadItem")
        if not isinstance(item.name, str) or not item.name.strip():
            raise ValueError("item.name must be a non-empty string")
        if not isinstance(item.total_mb, (int, float)) or item.total_mb <= 0:
            raise ValueError("item.total_mb must be a positive number")
        with self._lock:
            if item.name in self._items:
                raise ValueError(f"download '{item.name}' already running/registered")
            now = self._time_fn()
            item.started_at = now
            item.last_sample_time = now
            self._items[item.name] = item
        return None

    def update_progress(self, name: str, done_mb: float) -> Dict[str, Any]:
        """Feed one progress sample; returns the recomputed progress dict."""
        if not isinstance(name, str) or not name.strip():
            raise ValueError("name must be a non-empty string")
        if not isinstance(done_mb, (int, float)) or done_mb < 0:
            raise ValueError("done_mb must be a non-negative number")
        with self._lock:
            item = self._items.get(name)
            if item is None:
                raise KeyError(f"unknown download '{name}'")
            now = self._time_fn()
            if item.status == STATUS_RUNNING:
                delta_t = now - item.last_sample_time
                delta_mb = max(0.0, done_mb - item.done_mb)
                if delta_t > MIN_SAMPLE_DT and delta_mb > 0:
                    inst = delta_mb / delta_t
                    # simple exponential smoothing against jitter
                    item.speed_mb_s = (0.5 * item.speed_mb_s + 0.5 * inst
                                       if item.speed_mb_s > 0 else inst)
                elif delta_mb > 0 and item.speed_mb_s <= 0:
                    # sub-minimum-interval sample: keep ETA estimateable
                    # without producing absurd speeds; use a nominal 1 MB/s
                    item.speed_mb_s = max(item.speed_mb_s, SAMPLE_NOMINAL_MB_S)
                item.done_mb = min(float(done_mb), item.total_mb)
                item.last_sample_time = now
            return self._progress_locked(item, now)

    def progress(self, name: str) -> Dict[str, Any]:
        """Current progress row for the UI dialog (speed/eta computed from time_fn)."""
        if not isinstance(name, str) or not name.strip():
            raise ValueError("name must be a non-empty string")
        with self._lock:
            item = self._items.get(name)
            if item is None:
                raise KeyError(f"unknown download '{name}'")
            return self._progress_locked(item, self._time_fn())

    def _progress_locked(self, item: DownloadItem, now: float) -> Dict[str, Any]:
        # caller must hold the lock
        remaining_mb = max(0.0, item.total_mb - item.done_mb)
        eta_s: Optional[float] = None
        if item.status == STATUS_RUNNING and item.speed_mb_s > 0:
            eta_s = remaining_mb / item.speed_mb_s
        elif item.status in (STATUS_DONE,):
            eta_s = 0.0
        pct = 100.0 if item.total_mb <= 0 else min(
            100.0, 100.0 * item.done_mb / item.total_mb)
        return {"name": item.name,
                "status": item.status,
                "done_mb": round(item.done_mb, 3),
                "total_mb": float(item.total_mb),
                "pct": round(pct, 2),
                "speed_mb_s": round(item.speed_mb_s, 4),
                "eta_s": eta_s,
                "free_mb_after": self._free_after.get(item.name),
                "cancellable": item.status == STATUS_RUNNING,
                "partial_discarded": item.partial_discarded}

    def set_free_mb_after(self, name: str, free_mb: float) -> None:
        """Let the caller inject the device's free-mb reading for the progress row."""
        if not isinstance(free_mb, (int, float)) or free_mb < 0:
            raise ValueError("free_mb must be a non-negative number")
        with self._lock:
            item = self._items.get(name)
            if item is None:
                raise KeyError(f"unknown download '{name}'")
            self._free_after[item.name] = float(free_mb)

    # ------------------------------------------------------------------
    def cancel(self, name: str) -> Dict[str, Any]:
        """Cancel a running download; partial bytes are discarded."""
        if not isinstance(name, str) or not name.strip():
            raise ValueError("name must be a non-empty string")
        with self._lock:
            item = self._items.get(name)
            if item is None:
                raise KeyError(f"unknown download '{name}'")
            if item.status != STATUS_RUNNING:
                raise ValueError(f"download '{name}' is {item.status}, cannot cancel")
            item.status = STATUS_CANCELLED
            item.partial_discarded = True
            item.done_mb = 0.0  # partial bytes discarded
            return self._progress_locked(item, self._time_fn())

    def finish(self, name: str, ok: bool) -> Dict[str, Any]:
        """Mark terminal state: done or failed (failed keeps partial bytes visible)."""
        if not isinstance(ok, bool):
            raise ValueError("ok must be bool")
        with self._lock:
            item = self._items.get(name)
            if item is None:
                raise KeyError(f"unknown download '{name}'")
            if item.status != STATUS_RUNNING:
                raise ValueError(f"download '{name}' is {item.status}, cannot finish")
            item.status = STATUS_DONE if ok else STATUS_FAILED
            if ok:
                item.done_mb = item.total_mb
            return self._progress_locked(item, self._time_fn())

    def status(self, name: str) -> str:
        with self._lock:
            item = self._items.get(name)
            if item is None:
                raise KeyError(f"unknown download '{name}'")
            return item.status

    @property
    def names(self) -> List[str]:
        with self._lock:
            return list(self._items)

    # ------------------------------------------------------------------
    @staticmethod
    def storage_warning(total_mb: float, free_mb: float) -> Dict[str, Any]:
        """Pre-download storage check.

        required=True  -> download > STORAGE_WARNING_MB (50 MB): warn first.
        message mentions needed size and free space; a cleanup hint is
        appended when free_mb < 1 GB. Pure function, no state.
        """
        if not isinstance(total_mb, (int, float)) or total_mb < 0:
            raise ValueError("total_mb must be a non-negative number")
        if not isinstance(free_mb, (int, float)) or free_mb < 0:
            raise ValueError("free_mb must be a non-negative number")
        big = total_mb > STORAGE_WARNING_MB
        tight = free_mb < CLEANUP_HINT_FREE_MB
        required = big
        parts: List[str] = []
        if big:
            parts.append(f"Download needs {total_mb:g} MB; {free_mb:g} MB free")
        if tight:
            parts.append("Cleanup hint: below 1 GB free - old voice packs "
                         "or recitations can be removed")
        if not parts:
            message = ""
        else:
            message = "; ".join(parts)
        return {"required": required, "message": message}

    def __contains__(self, name: str) -> bool:
        with self._lock:
            return name in self._items
