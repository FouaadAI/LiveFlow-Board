"""LaneManager: owns Lane A + Lane B + Lane C and the resource guard.

Construction never fails: each adapter factory returns either a real
engine or an honest "unavailable" stand-in, so the daemon always
starts and reports precisely which lane works and which does not
(and why) in /v1/status.

Environment knobs (all optional, all documented in the README):
- LIVEFLOW_DAEMON_LANE_A_FPS       inference cap, one of 5/10/15 (10)
- LIVEFLOW_DAEMON_METADATA_HISTORY "1" enables the opt-in Lane A
                                   metadata history (default off, D4)
- LIVEFLOW_DAEMON_GUARD_INTERVAL_S resource-guard sample interval
                                   in seconds (default 2, SS6.5)
- LIVEFLOW_DAEMON_LANE_C_INDEX_CAP_BYTES
                                   Lane C index rotation cap
                                   (default 1 GB, SS6.4)
- plus the adapter-level variables in vision/detector.py,
  vision/capture.py and vision/ocr.py.

Resource-guard effects (Phase 4, plan SS6.5) are applied here, in
_apply_guard_level: level >= 1 pauses Lane C, level >= 2 caps Lane A
at 5 FPS, and ENTERING level 3 stops Lane A once. There is
deliberately NO auto-restart of Lane A after a level-3 stop: the
camera only ever comes back through the user's explicit start
(privacy rule D4 beats automation).
"""

from __future__ import annotations

import os
from pathlib import Path

from ..runtime.event_hub import EventHub
from ..runtime.resource_guard import (
    GUARD_FPS_OVERRIDE,
    ResourceGuard,
    Sample,
    SystemSampler,
    interval_from_env,
)
from ..vision import cache as cache_module
from ..vision.capture import create_camera_source, create_screen_source
from ..vision.detector import create_detector
from ..vision.ocr import create_ocr_engine
from ..vision.scan_index import DEFAULT_CAP_BYTES, INDEX_FILE_NAME, ScanIndex
from ..vision.vlm import create_vlm
from .lane_a_camera import LaneA
from .lane_b_screen import LaneB
from .lane_c_scanner import LaneC

ENV_LANE_A_FPS = "LIVEFLOW_DAEMON_LANE_A_FPS"
ENV_METADATA_HISTORY = "LIVEFLOW_DAEMON_METADATA_HISTORY"
ENV_LANE_C_INDEX_CAP = "LIVEFLOW_DAEMON_LANE_C_INDEX_CAP_BYTES"

ALLOWED_FPS_CAPS = (5.0, 10.0, 15.0)
DEFAULT_FPS_CAP = 10.0


class LaneManager:
    def __init__(self, lane_a: LaneA, lane_b: LaneB, hub: EventHub,
                 lane_c: LaneC | None = None,
                 guard: ResourceGuard | None = None):
        self.lane_a = lane_a
        self.lane_b = lane_b
        self.lane_c = lane_c
        self.hub = hub
        self.guard = guard
        if self.guard is not None:
            self.guard.on_level = self._apply_guard_level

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

        # Lane B and Lane C share the screen capture and the OCR
        # engine: one screen, one OCR model in RAM, two consumers.
        screen_capture = create_screen_source()
        ocr_engine = create_ocr_engine(env)

        lane_a = LaneA(
            capture=create_camera_source(env),
            detector=create_detector(env),
            hub=hub,
            fps_cap=fps_cap,
            metadata_history_dir=runtime_dir,
            metadata_history_enabled=history_enabled,
        )
        lane_b = LaneB(
            capture=screen_capture,
            ocr=ocr_engine,
            vlm=create_vlm(),
            cache=cache_module.ScreenResultCache(
                runtime_dir / cache_module.CACHE_FILE_NAME
            ),
        )

        raw_cap = env.get(ENV_LANE_C_INDEX_CAP, "")
        try:
            index_cap = int(raw_cap) if raw_cap else DEFAULT_CAP_BYTES
        except ValueError:
            index_cap = DEFAULT_CAP_BYTES
        if index_cap < 1:
            index_cap = DEFAULT_CAP_BYTES
        lane_c = LaneC(
            capture=screen_capture,
            ocr=ocr_engine,
            hub=hub,
            index=ScanIndex(runtime_dir / INDEX_FILE_NAME, cap_bytes=index_cap),
            # Lane B (user trigger) always wins over Lane C (SS5.4):
            # the scanner pauses between tiles while Lane B is busy.
            pause_check=lambda: lane_b.status_payload()["state"] == "busy",
        )
        guard = ResourceGuard(
            SystemSampler(), hub=hub, interval_s=interval_from_env(env)
        )
        manager = cls(lane_a=lane_a, lane_b=lane_b, hub=hub,
                      lane_c=lane_c, guard=guard)
        guard.start()
        return manager

    # -- resource guard effects (SS6.5) --------------------------------------

    def _apply_guard_level(self, level: int, previous: int,
                           sample: Sample) -> None:
        """Translate a guard level change into lane effects.

        Runs on the guard thread (or the test thread driving step());
        every effect is idempotent, and the level-3 Lane A stop fires
        exactly once per ENTRY into level 3 (see module docstring for
        the no-auto-restart decision).
        """
        if self.lane_c is not None:
            self.lane_c.set_guard_paused(level >= 1)
        self.lane_a.set_fps_override(GUARD_FPS_OVERRIDE if level >= 2 else None)
        if level >= 3 and previous < 3:
            self.lane_a.stop()

    # -- aggregated views ---------------------------------------------------

    def capabilities(self) -> dict:
        lanes = []
        if self.lane_a.available:
            lanes.append("lane_a")
        if self.lane_b.available:
            lanes.append("lane_b")
        if self.lane_c is not None and self.lane_c.available:
            lanes.append("lane_c")
        return {"lanes": lanes, "tools": []}

    def lanes_status(self) -> dict:
        status = {
            "lane_a": self.lane_a.status_payload(),
            "lane_b": self.lane_b.status_payload(),
        }
        if self.lane_c is not None:
            status["lane_c"] = self.lane_c.status_payload()
        return status

    def resources_payload(self) -> dict:
        """The status contract's `resources` object (guard or honest none)."""
        if self.guard is not None:
            return self.guard.status_payload()
        return {
            "cpu_percent": None,
            "ram_percent": None,
            "gpu_percent": None,
            "level": 0,
            "level_since": None,
            "sampler": "none",
        }

    @property
    def degradation_level(self) -> int:
        return self.guard.level if self.guard is not None else 0

    # -- lifecycle ------------------------------------------------------------

    def panic_stop(self) -> dict:
        """PanicStop (plan SS5.5): all lanes stop immediately; the
        camera stream is the first thing cut."""
        lane_a_status = self.lane_a.panic_stop()
        self.lane_b.panic_stop()
        result = {"lane_a": lane_a_status, "lane_b": self.lane_b.status_payload()}
        if self.lane_c is not None:
            result["lane_c"] = self.lane_c.panic_stop()
        return result

    def shutdown(self) -> None:
        if self.guard is not None:
            self.guard.stop()
        if self.lane_c is not None:
            self.lane_c.shutdown()
        self.lane_a.shutdown()
        self.lane_b.shutdown()
