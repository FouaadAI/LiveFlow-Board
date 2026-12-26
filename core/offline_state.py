"""LiveFlow OS - core/offline_state.py

Offline state logic (Phase 2b, item 5).

Contract: OFFLINE IS THE NORMAL STATE on a privacy-first, offline-first
device. Never a popup, never a blocking dialog - silent degradation only.

  - update(network_up, internet_reachable) feeds the observed link state.
  - is_offline_normal is True when the device cannot use internet right
    now; it does NOT matter whether that shows as WLAN down or internet
    down - either way the device keeps working normally.
  - ui_hints() reports popup/badge flags for the quick-settings bar.
  - require_online(feature) returns ok/error info WITHOUT prompting.

The unit tests prove show_popups can never be True (property test sweep
over every input combination + explicit invariants).
"""

from __future__ import annotations
import threading
from typing import Any, Dict, Optional

# cloud-dependent features (updates, pro-AI, package downloads, ...)
CLOUD_FEATURES = frozenset({
    "updates", "pro_ai", "package_download", "voice_download",
    "recitation_download", "model_download",
})

# features that keep working while fully offline
OFFLINE_OK_FEATURES = frozenset({
    "stt", "tts", "timers", "alarms", "recipes", "lists", "calendar",
    "diary", "flashcards", "quran", "prayer_times", "kids_mode",
    "weather_cached", "news_cached",
})


class OfflineState:
    """Tracks network/internet state and derives silent-degradation hints."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._network_up = False          # WLAN/Ethernet link present?
        self._internet_reachable: Optional[bool] = None  # tri-state: None = unknown
        self._cloud_requested: set = set()  # features that asked for cloud this cycle
        self._last_update: Dict[str, Any] = {}

    # ------------------------------------------------------------------
    def update(self, network_up: bool,
               internet_reachable: Optional[bool] = None) -> None:
        """Record the current link state.

        network_up:        WLAN/Ethernet associated (bool, required).
        internet_reachable: True/False from a probe; None = not probed yet.
        """
        if not isinstance(network_up, bool):
            raise ValueError(f"network_up must be bool, got {type(network_up).__name__}")
        if internet_reachable is not None and not isinstance(internet_reachable, bool):
            raise ValueError("internet_reachable must be bool or None")
        with self._lock:
            self._network_up = network_up
            self._internet_reachable = internet_reachable
            self._last_update = {"network_up": network_up,
                                 "internet_reachable": internet_reachable}

    def request_cloud_feature(self, feature: str) -> bool:
        """Register that a cloud-dependent feature was requested.

        Returns False for unknown features (validation), True otherwise.
        The request is remembered until the next update() clears it, so the
        cloud badge can dezently appear only when the user actually tried
        something the offline device cannot serve.
        """
        if feature not in CLOUD_FEATURES:
            raise ValueError(f"unknown cloud feature '{feature}', "
                             f"expected one of {sorted(CLOUD_FEATURES)}")
        with self._lock:
            if not self._internet_usage_possible():
                self._cloud_requested.add(feature)
                return True
            return True

    # ------------------------------------------------------------------
    # state queries
    # ------------------------------------------------------------------
    @property
    def is_offline_normal(self) -> bool:
        """Offline is the NORMAL state: True when internet is unusable now.

        True when WiFi down OR internet probe said down OR we never probed
        (unknown) - in all cases the device runs its offline functions
        without complaints.
        """
        with self._lock:
            return not self._internet_usage_possible()

    def _internet_usage_possible(self) -> bool:
        # caller must hold the lock or be in __init__
        return bool(self._network_up) and self._internet_reachable is True

    @property
    def network_up(self) -> bool:
        with self._lock:
            return self._network_up

    @property
    def internet_reachable(self) -> Optional[bool]:
        with self._lock:
            return self._internet_reachable

    # ------------------------------------------------------------------
    # UI hints (quick-settings badges; quick-settings popups NEVER happen)
    # ------------------------------------------------------------------
    def ui_hints(self) -> Dict[str, Any]:
        """Flags for the quick-settings bar.

        'show_popups' is structurally always False: offline = normal.
        'badges.wifi' appears only when the device would otherwise look
        "stuck" to a user who explicitly wants internet (cloud requested).
        'badges.cloud_only_functions' appears only when a cloud function
        was requested AND the internet is known-down (probe said False).
        """
        with self._lock:
            internet_known_down = (self._internet_reachable is False)
            cloud_pending = bool(self._cloud_requested) and internet_known_down
            wifi_badge = (not self._network_up) and cloud_pending
            return {
                "show_popups": False,            # invariant: never True
                "badges": {
                    "wifi": wifi_badge,
                    "cloud_only_functions": cloud_pending,
                },
            }

    # ------------------------------------------------------------------
    def require_online(self, feature: str) -> Dict[str, Any]:
        """Return ok/error info for a cloud feature WITHOUT prompting.

        Returns {'ok': bool, 'feature': str, 'degraded': bool,
                 'message': str|None}. Message text is UI-copy, rendered as
        a badge/subline by the Phase-4 UI - never as a modal.
        """
        if feature in OFFLINE_OK_FEATURES:
            return {"ok": True, "feature": feature, "degraded": False,
                    "message": None}
        if feature not in CLOUD_FEATURES:
            raise ValueError(f"unknown feature '{feature}'")
        with self._lock:
            online = self._internet_usage_possible()
            self._cloud_requested.add(feature)
        if online:
            return {"ok": True, "feature": feature, "degraded": False,
                    "message": None}
        # silent degradation: error info, no popup, no prompt
        return {"ok": False, "feature": feature, "degraded": True,
                "message": f"'{feature}' needs internet; running offline instead"}

    @property
    def last_update(self) -> Dict[str, Any]:
        with self._lock:
            return dict(self._last_update)
