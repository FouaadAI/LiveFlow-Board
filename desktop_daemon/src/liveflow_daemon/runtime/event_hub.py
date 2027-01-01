"""In-process event fan-out for the daemon's WebSocket stream.

Producers (lanes) publish envelope events (runtime/events.py) without
knowing who listens. Each subscriber gets a bounded queue with
drop-oldest semantics: detection events are worth less than the
*latest* state, so a slow app can never backpressure a lane into
stalling (plan SS5.4: outgoing events are capped and dropped, never
queued up). Drops are counted per subscriber and in total.
"""

from __future__ import annotations

import queue
import threading

from .events import make_event

MAX_SUBSCRIBER_QUEUE = 64


class Subscription:
    def __init__(self, hub: "EventHub", maxsize: int = MAX_SUBSCRIBER_QUEUE):
        self._hub = hub
        self.queue: queue.Queue[dict] = queue.Queue(maxsize=maxsize)
        self.dropped = 0
        self._closed = False

    def _offer(self, event: dict) -> None:
        if self._closed:
            return
        try:
            self.queue.put_nowait(event)
        except queue.Full:
            try:
                self.queue.get_nowait()  # drop oldest
            except queue.Empty:
                pass
            self.dropped += 1
            self._hub._note_drop()
            try:
                self.queue.put_nowait(event)
            except queue.Full:
                pass

    def close(self) -> None:
        self._closed = True
        self._hub._unsubscribe(self)


class EventHub:
    def __init__(self):
        self._lock = threading.Lock()
        self._subscribers: set[Subscription] = set()
        self.published = 0
        self.dropped_total = 0

    def subscribe(self) -> Subscription:
        sub = Subscription(self)
        with self._lock:
            self._subscribers.add(sub)
        return sub

    def _unsubscribe(self, sub: Subscription) -> None:
        with self._lock:
            self._subscribers.discard(sub)

    def _note_drop(self) -> None:
        with self._lock:
            self.dropped_total += 1

    def publish(self, event_type: str, domain: str, payload: dict | None = None) -> dict:
        event = make_event(event_type, domain, payload)
        with self._lock:
            self.published += 1
            subscribers = list(self._subscribers)
        for sub in subscribers:
            sub._offer(event)
        return event

    @property
    def subscriber_count(self) -> int:
        with self._lock:
            return len(self._subscribers)
