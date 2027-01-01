"""Unit tests for the pure vision logic: ring buffer, NMS, tracker
geometry/policy and the Lane B result cache. No hardware, no engines.
"""

from __future__ import annotations

import time
from pathlib import Path

from liveflow_daemon.vision.cache import ScreenResultCache, frame_cache_key
from liveflow_daemon.vision.detector import Detection, nms
from liveflow_daemon.vision.frames import Frame, RingBuffer
from liveflow_daemon.vision.ocr import OcrBlock, OcrResult
from liveflow_daemon.vision.tracker import (
    Tracker,
    direction_for,
    distance_band_for,
)


def _frame(seq: int, shade: int = 7) -> Frame:
    return Frame(width=2, height=2, pixels=bytes([shade] * 12), seq=seq)


# -- ring buffer -----------------------------------------------------------


def test_ring_buffer_drops_oldest_and_counts():
    ring = RingBuffer(slots=3)
    for seq in range(5):
        ring.push(_frame(seq))
    assert ring.frames_in == 5
    assert ring.frames_dropped == 2
    assert len(ring) == 3
    assert ring.latest().seq == 4


def test_ring_buffer_take_latest_respects_seq():
    ring = RingBuffer(slots=4)
    ring.push(_frame(1))
    assert ring.take_latest(after_seq=0).seq == 1
    assert ring.take_latest(after_seq=1) is None
    ring.push(_frame(2))
    assert ring.take_latest(after_seq=1).seq == 2


def test_frame_rejects_wrong_payload_size():
    try:
        Frame(width=2, height=2, pixels=b"\x00" * 5)
    except ValueError:
        return
    raise AssertionError("expected ValueError for a mismatched payload")


# -- NMS ---------------------------------------------------------------------


def test_nms_suppresses_same_label_overlap_only():
    a = Detection("person", 0.9, (0.10, 0.10, 0.50, 0.50))
    b = Detection("person", 0.8, (0.12, 0.12, 0.52, 0.52))  # near-duplicate
    c = Detection("chair", 0.7, (0.11, 0.11, 0.51, 0.51))  # other label stays
    kept = nms([a, b, c])
    assert a in kept and c in kept and b not in kept


# -- direction / distance geometry --------------------------------------------


def test_direction_thresholds():
    assert direction_for(0.10) == "left"
    assert direction_for(0.50) == "center"
    assert direction_for(0.90) == "right"


def test_direction_hysteresis_holds_the_band():
    # From left, the centre must be crossed by the hysteresis margin.
    assert direction_for(0.40, previous="left") == "left"
    assert direction_for(0.42, previous="left") == "center"
    # From center, small excursions stay center.
    assert direction_for(0.36, previous="center") == "center"
    assert direction_for(0.34, previous="center") == "left"
    # From right, symmetric.
    assert direction_for(0.60, previous="right") == "right"
    assert direction_for(0.58, previous="right") == "center"


def test_distance_bands():
    assert distance_band_for(0.20) == "near"
    assert distance_band_for(0.12) == "mid"  # near is strictly above 12%
    assert distance_band_for(0.05) == "mid"
    assert distance_band_for(0.01) == "far"


# -- tracker ---------------------------------------------------------------------


def _person(x: float, conf: float = 0.9) -> Detection:
    return Detection("person", conf, (x, 0.30, x + 0.20, 0.80))


def test_tracker_appeared_event_and_stable_id():
    tracker = Tracker(cooldown_s=5.0)
    events = tracker.update([_person(0.10)], now=100.0)
    assert len(events) == 1
    assert events[0].event_kind == "appeared"
    assert events[0].direction == "left"
    assert events[0].distance_band == "mid"  # area = 0.2 * 0.5 = 0.10
    track_id = events[0].track_id
    # Same object, slightly moved: no new event inside the cooldown,
    # and the id stays.
    events = tracker.update([_person(0.12)], now=101.0)
    assert events == []
    assert tracker.active_tracks[0].track_id == track_id


def test_tracker_updated_after_cooldown_and_on_change():
    tracker = Tracker(cooldown_s=5.0)
    tracker.update([_person(0.10)], now=100.0)
    events = tracker.update([_person(0.11)], now=106.0)
    assert [e.event_kind for e in events] == ["updated"]
    # Walking right in IoU-sized steps: the id stays, the direction
    # change fires `updated` immediately (no cooldown wait).
    track_id = tracker.active_tracks[0].track_id
    saw_right_update = False
    now = 107.0
    for x in (0.19, 0.27, 0.35, 0.43, 0.51, 0.59, 0.67):
        now += 1.0
        for event in tracker.update([_person(x)], now=now):
            if event.direction == "right" and event.event_kind == "updated":
                saw_right_update = True
    assert tracker.active_tracks[0].track_id == track_id
    assert tracker.active_tracks[0].direction == "right"
    assert saw_right_update


def test_tracker_disappeared_after_missed_budget():
    tracker = Tracker(cooldown_s=5.0, max_missed=2)
    tracker.update([_person(0.10)], now=100.0)
    assert tracker.update([], now=101.0) == []
    assert tracker.update([], now=102.0) == []
    events = tracker.update([], now=103.0)
    assert [e.event_kind for e in events] == ["disappeared"]
    assert tracker.active_tracks == []


def test_tracker_keeps_labels_separate():
    tracker = Tracker()
    events = tracker.update(
        [_person(0.10), Detection("chair", 0.8, (0.12, 0.30, 0.32, 0.80))],
        now=100.0,
    )
    assert len(events) == 2
    assert {e.label for e in events} == {"person", "chair"}
    assert len({e.track_id for e in events}) == 2


def test_detection_payload_shape():
    tracker = Tracker()
    (event,) = tracker.update([_person(0.10)], now=100.0)
    payload = event.payload()
    assert payload["distance_m"] is None  # never invented (plan SS6.1)
    assert payload["bbox_norm"] == [0.10, 0.30, 0.30, 0.80]
    assert payload["event_kind"] == "appeared"


# -- Lane B cache ------------------------------------------------------------------


def _result(text: str) -> OcrResult:
    return OcrResult(
        text=text,
        blocks=(OcrBlock(text=text, bbox_norm=(0.0, 0.0, 1.0, 1.0), confidence=0.9),),
        engine="fake-ocr",
    )


def test_cache_key_changes_with_pixels():
    a = _frame(1, shade=1)
    b = _frame(1, shade=2)
    assert frame_cache_key(a) != frame_cache_key(b)
    assert frame_cache_key(a) == frame_cache_key(_frame(9, shade=1))


def test_cache_put_get_and_counters(tmp_path: Path):
    cache = ScreenResultCache(tmp_path / "c.sqlite3")
    assert cache.get("missing") is None
    assert cache.misses == 1
    cache.put("k1", _result("hello"))
    got = cache.get("k1")
    assert got is not None and got.text == "hello"
    assert cache.hits == 1
    assert cache.entries == 1
    cache.close()


def test_cache_ttl_expires(tmp_path: Path):
    cache = ScreenResultCache(tmp_path / "c.sqlite3", ttl_s=10.0)
    cache.put("k1", _result("hello"), now=1000.0)
    assert cache.get("k1", now=1005.0) is not None
    assert cache.get("k1", now=1011.0) is None
    cache.close()


def test_cache_lru_evicts_oldest(tmp_path: Path):
    cache = ScreenResultCache(tmp_path / "c.sqlite3", max_entries=2)
    cache.put("a", _result("a"), now=1.0)
    cache.put("b", _result("b"), now=2.0)
    assert cache.get("a", now=3.0) is not None  # touch a -> b is now LRU
    cache.put("c", _result("c"), now=4.0)
    assert cache.entries == 2
    assert cache.get("b", now=5.0) is None
    assert cache.get("a", now=5.0) is not None
    cache.close()


def test_cache_stores_no_image_bytes(tmp_path: Path):
    cache = ScreenResultCache(tmp_path / "c.sqlite3")
    frame = _frame(1, shade=42)
    cache.put(frame_cache_key(frame), _result("text only"))
    raw = (tmp_path / "c.sqlite3").read_bytes()
    assert frame.pixels not in raw
    cache.close()
