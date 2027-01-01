"""Lightweight multi-object tracking for Lane A (plan SS6.1).

A deliberately small ByteTrack-principle implementation: detections
are associated to existing tracks in two stages (confident matches
first, then the weaker ones) by IoU, tracks keep stable ids across
frames, and a track expires after a configurable number of missed
inference steps. No heavy tracking dependency, no ML - pure geometry,
fully unit-testable.

On top of raw tracks this module owns the event policy:
- direction from the normalized box centre (left < 0.38, center
  0.38-0.62, right > 0.62) with +/-0.03 hysteresis against flicker;
- distance as an honest BAND from the box area share (near > 12%,
  mid 3-12%, far < 3%) - metres are never invented (plan SS6.1);
- per-track cooldown: an unchanged (label, direction, band) state is
  re-emitted as `updated` at most every `cooldown_s` seconds, while
  `appeared`/`disappeared` always go out immediately.
"""

from __future__ import annotations

import time
from dataclasses import dataclass, field

from .detector import Detection, _iou

DIRECTION_LEFT_MAX = 0.38
DIRECTION_RIGHT_MIN = 0.62
DIRECTION_HYSTERESIS = 0.03

AREA_NEAR_MIN = 0.12
AREA_MID_MIN = 0.03

DEFAULT_COOLDOWN_S = 5.0
DEFAULT_MAX_MISSED = 10
HIGH_CONFIDENCE = 0.5


def direction_for(center_x: float, previous: str | None = None) -> str:
    """Direction band with hysteresis around the previous value."""
    if previous == "left" and center_x < DIRECTION_LEFT_MAX + DIRECTION_HYSTERESIS:
        return "left"
    if previous == "right" and center_x > DIRECTION_RIGHT_MIN - DIRECTION_HYSTERESIS:
        return "right"
    if previous == "center":
        if center_x < DIRECTION_LEFT_MAX - DIRECTION_HYSTERESIS:
            return "left"
        if center_x > DIRECTION_RIGHT_MIN + DIRECTION_HYSTERESIS:
            return "right"
        return "center"
    if center_x < DIRECTION_LEFT_MAX:
        return "left"
    if center_x > DIRECTION_RIGHT_MIN:
        return "right"
    return "center"


def distance_band_for(area: float) -> str:
    if area > AREA_NEAR_MIN:
        return "near"
    if area >= AREA_MID_MIN:
        return "mid"
    return "far"


@dataclass
class Track:
    track_id: int
    label: str
    bbox_norm: tuple[float, float, float, float]
    confidence: float
    direction: str
    distance_band: str
    missed: int = 0
    last_event_state: tuple[str, str, str] | None = None
    last_event_at: float = 0.0


@dataclass(frozen=True)
class TrackEvent:
    """A tracker decision ready to become a camera.detection payload."""

    event_kind: str  # appeared | updated | disappeared
    track_id: int
    label: str
    direction: str
    distance_band: str
    confidence: float
    bbox_norm: tuple[float, float, float, float]

    def payload(self) -> dict:
        return {
            "track_id": self.track_id,
            "label": self.label,
            "direction": self.direction,
            "distance_band": self.distance_band,
            # Metres exist only after a user calibration (plan SS6.1);
            # Phase 2 has no calibration, so this stays honestly null.
            "distance_m": None,
            "confidence": round(self.confidence, 4),
            "bbox_norm": [round(v, 4) for v in self.bbox_norm],
            "event_kind": self.event_kind,
        }


@dataclass
class Tracker:
    cooldown_s: float = DEFAULT_COOLDOWN_S
    max_missed: int = DEFAULT_MAX_MISSED
    iou_threshold: float = 0.3
    _tracks: dict[int, Track] = field(default_factory=dict)
    _next_id: int = 1

    @property
    def active_tracks(self) -> list[Track]:
        return [self._tracks[k] for k in sorted(self._tracks)]

    def update(
        self,
        detections: list[Detection],
        now: float | None = None,
    ) -> list[TrackEvent]:
        """Feed one inference step; returns the events to emit."""
        now = time.monotonic() if now is None else now
        events: list[TrackEvent] = []

        high = [d for d in detections if d.confidence >= HIGH_CONFIDENCE]
        low = [d for d in detections if d.confidence < HIGH_CONFIDENCE]
        matches, matched_dets = self._associate(high)
        remaining = {tid for tid in self._tracks if tid not in matches}
        matches2, matched_dets2 = self._associate(low, only_tracks=remaining)
        matches.update(matches2)
        matched_dets |= matched_dets2
        matched_tracks = set(matches)

        # Apply matches.
        for track_id, det in matches.items():
            track = self._tracks[track_id]
            track.bbox_norm = det.bbox_norm
            track.confidence = det.confidence
            track.label = det.label
            track.missed = 0
            track.direction = direction_for(det.center_x, track.direction)
            track.distance_band = distance_band_for(det.area)

        # New tracks for unmatched detections.
        for det in detections:
            if id(det) in matched_dets:
                continue
            track = Track(
                track_id=self._next_id,
                label=det.label,
                bbox_norm=det.bbox_norm,
                confidence=det.confidence,
                direction=direction_for(det.center_x),
                distance_band=distance_band_for(det.area),
            )
            self._tracks[track.track_id] = track
            self._next_id += 1
            matched_tracks.add(track.track_id)

        # Age + expire unmatched tracks.
        for track_id in list(self._tracks):
            if track_id in matched_tracks:
                continue
            track = self._tracks[track_id]
            track.missed += 1
            if track.missed > self.max_missed:
                events.append(self._event("disappeared", track))
                del self._tracks[track_id]

        # Event policy: appeared/changed immediately, unchanged only
        # after the per-track cooldown.
        for track in self.active_tracks:
            state = (track.label, track.direction, track.distance_band)
            if track.last_event_state is None:
                events.append(self._event("appeared", track))
                track.last_event_state = state
                track.last_event_at = now
            elif state != track.last_event_state:
                events.append(self._event("updated", track))
                track.last_event_state = state
                track.last_event_at = now
            elif now - track.last_event_at >= self.cooldown_s:
                events.append(self._event("updated", track))
                track.last_event_at = now
        return events

    def _associate(
        self,
        detections: list[Detection],
        only_tracks: set[int] | None = None,
    ) -> tuple[dict[int, Detection], set[int]]:
        """Greedy IoU matching for one confidence stage.

        Returns (matches: track_id -> detection, matched detection ids).
        Same-label only: a chair never continues a person track.
        """
        candidates: list[tuple[float, int, Detection]] = []
        track_ids = (
            set(self._tracks) if only_tracks is None else set(only_tracks)
        )
        for track_id in track_ids:
            track = self._tracks[track_id]
            probe = Detection(track.label, track.confidence, track.bbox_norm)
            for det in detections:
                if det.label != track.label:
                    continue
                score = _iou(probe, det)
                if score >= self.iou_threshold:
                    candidates.append((score, track_id, det))
        candidates.sort(key=lambda c: c[0], reverse=True)
        matches: dict[int, Detection] = {}
        used_dets: set[int] = set()
        for _score, track_id, det in candidates:
            if track_id in matches or id(det) in used_dets:
                continue
            matches[track_id] = det
            used_dets.add(id(det))
        return matches, used_dets

    @staticmethod
    def _event(kind: str, track: Track) -> TrackEvent:
        return TrackEvent(
            event_kind=kind,
            track_id=track.track_id,
            label=track.label,
            direction=track.direction,
            distance_band=track.distance_band,
            confidence=track.confidence,
            bbox_norm=track.bbox_norm,
        )
