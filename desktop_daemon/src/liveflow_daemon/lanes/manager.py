"""LaneManager: owns Lane A + Lane B, their adapters and the hub.

Construction never fails: each adapter factory returns either a real
engine or an honest "unavailable" stand-in, so the daemon always
starts and reports precisely which lane works and which does not
(and why) in /v1/status.

Environment knobs (all optional, all documented in the README):
- LIVEFLOW_DAEMON_LANE_A_FPS       inference cap, one of 5/10/15 (10)
- LIVEFLOW_DAEMON_METADATA_HISTORY "1" enables the opt-in Lane A
                                   metadata history (default off, D4)
- plus the adapter-level variables in vision/detector.py,
  vision/capture.py and vision/ocr.py.
"""

from __future__ import annotations

import os
from pathlib import Path

from ..runtime.event_hub import EventHub
from ..vision import cache as cache_module
from ..vision.capture import create_camera_source, create_screen_source
from ..vision.detector import create_detector
from ..vision.ocr import create_ocr_engine
from ..vision.vlm import create_vlm
from .lane_a_camera import LaneA
from .lane_b_screen import LaneB

ENV_LANE_A_FPS = "LIVEFLOW_DAEMON_LANE_A_FPS"
ENV_METADATA_HISTORY = "LIVEFLOW_DAEMON_METADATA_HISTORY"

ALLOWED_FPS_CAPS = (5.0, 10.0, 15.0)
DEFAULT_FPS_CAP = 10.0


class LaneManager:
    def __init__(self, lane_a: LaneA, lane_b: LaneB, hub: EventHub):
        self.lane_a = lane_a
        self.lane_b = lane_b
        self.hub = hub

    @classmethod
    def from_env(cls, runtime_dir: Path,
                 env: dict[str, str] | None = None) -> "LaneManager":
        env = os.environ if env is None else env
        hub = EventHub()

        raw_fps = env.get(ENV_LANE_A_FPS, "")
        try:
            fps_cap = float(raw_fps) if raw_fps else DEFAULT_FPS_CAP
        except ValueError:
            fps_cap = DEFAULT_FPS_CAP
        if fps_cap not in ALLOWED_FPS_CAPS:
            fps_cap = DEFAULT_FPS_CAP
        history_enabled = env.get(ENV_METADATA_HISTORY, "").strip() == "1"

        lane_a = LaneA(
            capture=create_camera_source(env),
            detector=create_detector(env),
            hub=hub,
            fps_cap=fps_cap,
            metadata_history_dir=runtime_dir,
            metadata_history_enabled=history_enabled,
        )
        lane_b = LaneB(
            capture=create_screen_source(),
            ocr=create_ocr_engine(env),
            vlm=create_vlm(),
            cache=cache_module.ScreenResultCache(
                runtime_dir / cache_module.CACHE_FILE_NAME
            ),
        )
        return cls(lane_a=lane_a, lane_b=lane_b, hub=hub)

    # -- aggregated views ---------------------------------------------------

    def capabilities(self) -> dict:
        lanes = []
        if self.lane_a.available:
            lanes.append("lane_a")
        if self.lane_b.available:
            lanes.append("lane_b")
        return {"lanes": lanes, "tools": []}

    def lanes_status(self) -> dict:
        return {
            "lane_a": self.lane_a.status_payload(),
            "lane_b": self.lane_b.status_payload(),
        }

    # -- lifecycle ------------------------------------------------------------

    def panic_stop(self) -> dict:
        """PanicStop (plan SS5.5): both lanes stop immediately; the
        camera stream is the first thing cut."""
        lane_a_status = self.lane_a.panic_stop()
        self.lane_b.panic_stop()
        return {"lane_a": lane_a_status, "lane_b": self.lane_b.status_payload()}

    def shutdown(self) -> None:
        self.lane_a.shutdown()
        self.lane_b.shutdown()
