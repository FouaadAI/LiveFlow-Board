"""Frame representation and the drop-oldest ring buffer (Lane A).

Frames exist ONLY in RAM. Nothing in this module (or anywhere in the
daemon) writes frame bytes to disk - Lane A's privacy contract (plan
SS5.5) is enforced by construction: the ring buffer is a fixed set of
in-memory slots, and when the consumer is slower than the camera the
oldest slot is overwritten (drop-oldest), never spilled anywhere.
"""

from __future__ import annotations

import threading
import time
from dataclasses import dataclass, field

#: Pixel layouts the daemon understands. Adapters convert their native
#: output into one of these at the boundary.
PIXEL_FORMATS = ("rgb24", "bgr24", "bgra32", "gray8")

_BYTES_PER_PIXEL = {"rgb24": 3, "bgr24": 3, "bgra32": 4, "gray8": 1}


@dataclass
class Frame:
    """One captured image, held in memory only.

    `tag` is an adapter-internal label (fake sources use it to describe
    their synthetic scene; real sources leave it None). It is metadata
    about the frame's origin, never pixel data, and never leaves the
    process except in tests.
    """

    width: int
    height: int
    pixels: bytes
    pixel_format: str = "rgb24"
    seq: int = 0
    captured_at: float = field(default_factory=time.monotonic)
    tag: str | None = None

    def __post_init__(self) -> None:
        if self.pixel_format not in _BYTES_PER_PIXEL:
            raise ValueError(f"unknown pixel_format {self.pixel_format!r}")
        expected = self.width * self.height * _BYTES_PER_PIXEL[self.pixel_format]
        if len(self.pixels) != expected:
            raise ValueError(
                f"frame payload is {len(self.pixels)} bytes, expected {expected} "
                f"for {self.width}x{self.height} {self.pixel_format}"
            )

    @property
    def byte_size(self) -> int:
        return len(self.pixels)


class RingBuffer:
    """Fixed-slot, thread-safe, drop-oldest frame ring.

    The producer (capture thread) never blocks: pushing into a full
    ring overwrites the oldest unread frame and counts it as dropped.
    The consumer (inference) always takes the NEWEST frame, so a slow
    detector skips stale frames instead of building up latency - the
    exact backpressure policy of plan SS5.4 for Lane A.
    """

    def __init__(self, slots: int = 4):
        if slots < 1:
            raise ValueError("ring buffer needs at least one slot")
        self._slots: list[Frame | None] = [None] * slots
        self._capacity = slots
        self._head = 0  # next write position
        self._size = 0
        self._lock = threading.Lock()
        self.frames_in = 0
        self.frames_dropped = 0
        self.frames_taken = 0

    def push(self, frame: Frame) -> None:
        with self._lock:
            if self._size == self._capacity:
                self.frames_dropped += 1
            else:
                self._size += 1
            self._slots[self._head] = frame
            self._head = (self._head + 1) % self._capacity
            self.frames_in += 1

    def latest(self) -> Frame | None:
        """The newest frame without consuming it (peek)."""
        with self._lock:
            if self._size == 0:
                return None
            return self._slots[(self._head - 1) % self._capacity]

    def take_latest(self, after_seq: int = -1) -> Frame | None:
        """The newest frame if it is newer than `after_seq`, else None.

        Frames skipped over by taking the newest count as dropped for
        inference purposes only in the caller's accounting; the ring's
        own drop counter tracks overwrite losses at push time.
        """
        with self._lock:
            if self._size == 0:
                return None
            frame = self._slots[(self._head - 1) % self._capacity]
            if frame is None or frame.seq <= after_seq:
                return None
            self.frames_taken += 1
            return frame

    def clear(self) -> None:
        with self._lock:
            self._slots = [None] * self._capacity
            self._size = 0
            self._head = 0

    def __len__(self) -> int:
        with self._lock:
            return self._size
