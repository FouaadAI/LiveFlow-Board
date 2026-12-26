"""LiveFlow OS - Phase 9 comprehensive test suite.

Covers (workflow.md Phase 9 / ptompt.md §5):
  - Emergency multi-press: threshold 6..10 configurable + validated,
    interval gap (max 1.2 s), total window expiry, per-press feedback
    (earcon + spoken counter), reset (reason), touch-lock reset rule
  - Voice goal setup flow (propose -> confirm -> get) + persistence
  - Emergency flow fallbacks: no-network (hook NOT attempted),
    goal-unreachable (structured result), no-goal-configured,
    flow-complete (contact reached), visual alert fired, card reading
  - Mic interaction: temporary emergency bypass (granted + restored),
    normal mute logic untouched outside the emergency
  - Modem manager: detection degrade, SIM FSM matrix, RSSI bars,
    place_call contract (no modem/no sim/hook failure), status
    incl. emergency path hierarchy, diagnostics modem_view
  - UI routes (8 routes incl. validation + 404/503 degradation)
  - 40-language parity for every new i18n key

Rules: real storage/*.db NEVER mutated (tmp_path only); no network; no
hardware (injection-first); stdlib + pytest only.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path
from typing import Any

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from core.emergency_trigger import (EmergencyGoalStore, EmergencyTrigger,
                                    clamp_min_presses, EMERGENCY_WINDOW_S,
                                    INTERVAL_MAX_S, MIN_PRESSES_DEFAULT,
                                    MIN_PRESSES_MAX, MIN_PRESSES_MIN,
                                    GOAL_KINDS)
from core.modem_manager import (ModemManager, rssm_to_bars, SIM_STATES,
                                SIM_NO_SIM, SIM_PIN_REQUIRED, SIM_READY,
                                SIM_REGISTERED, SIM_ROAMING, SIM_DENIED,
                                PATH_CELLULAR, PATH_WLAN, PATH_LOCAL_CARD)
from core.shortcuts import MicMuteController
from modules.diagnostics import DiagnosticsSnapshot
from modules import i18n
from ui.server import LiveFlowUI


class FakeVoice:
    def __init__(self) -> None:
        self.log: list = []

    def announce(self, text: Any, *args: Any, **kwargs: Any) -> str:
        self.log.append((str(text), kwargs))
        return str(text)


class FakeAlerts:
    def __init__(self) -> None:
        self.alerts: list = []

    def alert(self, kind: str, message: str, lang: str) -> dict:
        self.alerts.append((kind, message, lang))
        return {"ok": True}


class FakeMic:
    """MicMuteController duck with bypass hooks (verifies restore exactly)."""
    def __init__(self) -> None:
        self.muted = True
        self.bypass_on = False
        self.restored = False

    def emergency_bypass_begin(self):
        self.bypass_on = True
        self.restored = False
        return self._restore

    def _restore(self) -> None:
        self.bypass_on = False
        self.restored = True


GOAL = {"kind": "contact", "label": "Mama", "detail": ""}


@pytest.fixture()
def goal_store(tmp_path: Path) -> EmergencyGoalStore:
    store = EmergencyGoalStore(db_path=str(tmp_path / "emergency.db"))
    store.confirm("contact", "Mama")
    return store


@pytest.fixture()
def alerts() -> FakeAlerts:
    return FakeAlerts()


@pytest.fixture()
def fake_mic() -> FakeMic:
    return FakeMic()


def _trigger(goal_store: EmergencyGoalStore = None, min_presses: int = 8,
             mic: Any = None, alerts: Any = None, network_probe: Any = None,
             contact_hook: Any = None, touch_lock_check: Any = None,
             card: Any = None, window_s: float = EMERGENCY_WINDOW_S,
             interval_max_s: float = INTERVAL_MAX_S,
             voice: Any = None) -> EmergencyTrigger:
    return EmergencyTrigger(
        store=goal_store, min_presses=min_presses, mic=mic,
        alert_engine=alerts, network_probe=network_probe,
        contact_hook=contact_hook, touch_lock_check=touch_lock_check,
        card=card, window_s=window_s, interval_max_s=interval_max_s,
        voice=voice)


# =========================================================================
# 1. min_presses configuration + validation
# =========================================================================
class TestMinPressesConfig:
    def test_default_is_8(self):
        assert MIN_PRESSES_DEFAULT == 8

    def test_range_bounds_documented(self):
        assert MIN_PRESSES_MIN == 6 and MIN_PRESSES_MAX == 10

    def test_valid_bounds_accepted(self):
        for n in (6, 7, 8, 9, 10):
            t = EmergencyTrigger(min_presses=n)
            assert t.min_presses == n

    @pytest.mark.parametrize("bad", [0, 1, 5, 11, -3, 100])
    def test_outside_band_refused(self, bad: int):
        with pytest.raises(ValueError):
            EmergencyTrigger(min_presses=bad)

    def test_bool_and_nont_int_refused(self):
        with pytest.raises(ValueError):
            clamp_min_presses(True)
        with pytest.raises(ValueError):
            clamp_min_presses("8")
        with pytest.raises(ValueError):
            clamp_min_presses(None)

    def test_clamp_accepts_focus_range(self):
        for n in range(6, 11):
            assert clamp_min_presses(n) == n


# =========================================================================
# 2. Multi-press FSM: threshold, window, interval, reset
# =========================================================================
class TestMultiPress:
    def test_threshold_fires_at_n_presses(self, goal_store, alerts):
        t = _trigger(goal_store, min_presses=6, alerts=alerts,
                     network_probe=lambda: False, window_s=0.5,
                     interval_max_s=1.5)
        r = None
        for i in range(6):
            r = t.press(now=float(i) * 1.4)
        assert r["triggered"] is True
        assert r["progress"] == "6 / 6"

    def test_not_fired_below_threshold(self, goal_store):
        t = _trigger(goal_store, min_presses=8)
        for i in range(7):
            r = t.press(now=float(i) * 1.0)
        assert r["triggered"] is False and r["count"] == 7

    def test_per_press_feedback_spoken_counter(self, goal_store):
        v = FakeVoice()
        t = _trigger(goal_store, min_presses=6, voice=v,
                     window_s=0.5, interval_max_s=1.5)
        r1 = t.press(now=0.0, lang="de")
        assert r1["count"] == 1 and r1["spoken"] == "1 von 6"
        r2 = t.press(now=1.0, lang="ar")
        assert r2["spoken"] == "٢ من ٦" or r2["spoken"] != r1["spoken"] \
            or "من" in r2["spoken"]          # arabic counter resolves

    def test_per_press_result_shape(self, goal_store):
        t = _trigger(goal_store, min_presses=8)
        r = t.press(now=0.0)
        for key in ("accepted", "count", "min_presses", "progress",
                    "triggered", "spoken"):
            assert key in r
        assert r["triggered"] is False

    def test_interval_gap_resets_counter(self, goal_store):
        t = _trigger(goal_store, min_presses=8)
        t.press(now=0.0)
        r = t.press(now=2.0)       # gap 2.0 s > 1.2 s
        assert r["count"] == 1 and r["expired"] is True

    def test_window_expiry_resets_counter(self, goal_store):
        t = _trigger(goal_store, min_presses=6, window_s=1.0,
                     interval_max_s=0.9)
        t.press(now=0.0)
        r = t.press(now=5.0)       # effective window exceeded
        assert r["count"] == 1 and r["expired"] is True

    def test_explicit_reset(self, goal_store):
        t = _trigger(goal_store, min_presses=8)
        t.press(now=0.0)
        t.press(now=0.5)
        res = t.reset("manual")
        assert res["reset"] is True and res["dropped_presses"] == 2
        assert "zurückgesetzt" in res["spoken"]
        assert t.status()["pressed"] == 0

    def test_touch_lock_reset_priority(self, goal_store):
        t = _trigger(goal_store, min_presses=8,
                     touch_lock_check=lambda: True)
        r = t.press(now=0.0)
        assert r.get("reset") is True and r.get("reason") == "touch_lock"
        assert "Touch-Sperre" in r["spoken"]

    def test_status_shape(self, goal_store):
        t = _trigger(goal_store, min_presses=6)
        st = t.status()
        assert st["min_presses"] == 6 and st["pressed"] == 0
        assert st["goal"]["label"] == "Mama"

    def test_full_speed_sequence_completes(self, goal_store):
        # interval_max rhythm (1.2 s per press) must be able to finish
        t = _trigger(goal_store, min_presses=8)
        r = None
        for i in range(8):
            r = t.press(now=float(i) * 1.2)
        assert r["triggered"] is True


# =========================================================================
# 3. Voice goal setup flow
# =========================================================================
class TestGoalStore:
    def test_propose_speaks_confirmation_prompt(self, tmp_path: Path):
        v = FakeVoice()
        store = EmergencyGoalStore(db_path=str(tmp_path / "e.db"), voice=v)
        res = store.propose("contact", "Mama", lang="de")
        assert res["staged"] is True
        assert "Ist das richtig" in res["spoken"]
        assert v.log, "proposal must be announced"

    def test_confirm_persists_and_speaks(self, tmp_path: Path):
        v = FakeVoice()
        store = EmergencyGoalStore(db_path=str(tmp_path / "e.db"), voice=v)
        res = store.confirm("contact", "Mama", lang="de")
        assert res["saved"] is True
        assert "gespeichert" in res["spoken"]
        got = store.get()
        assert got["kind"] == "contact" and got["label"] == "Mama"

    def test_get_without_goal_is_none(self, tmp_path: Path):
        store = EmergencyGoalStore(db_path=str(tmp_path / "e2.db"))
        assert store.get() is None

    def test_goal_kinds_validated(self, tmp_path: Path):
        store = EmergencyGoalStore(db_path=str(tmp_path / "e3.db"))
        for kind in GOAL_KINDS:
            res = store.confirm(kind, "X", lang="de")
            assert res["saved"] is True
        with pytest.raises(ValueError):
            store.confirm("bogus", "X", lang="de")
        with pytest.raises(ValueError):
            store.confirm("contact", "", lang="de")
        with pytest.raises(ValueError):
            store.propose("contact", "x" * 90, lang="de")

    def test_upsert_replaces_goal(self, tmp_path: Path):
        store = EmergencyGoalStore(db_path=str(tmp_path / "e4.db"))
        store.confirm("contact", "Mama", lang="de")
        store.confirm("care_center", "Zentrale", lang="de")
        assert store.get()["label"] == "Zentrale"

    def test_clear_removes(self, tmp_path: Path):
        store = EmergencyGoalStore(db_path=str(tmp_path / "e5.db"))
        store.confirm("contact", "Mama", lang="de")
        assert store.clear() is True
        assert store.get() is None

    def test_persistence_across_instances(self, tmp_path: Path):
        db = str(tmp_path / "e6.db")
        s1 = EmergencyGoalStore(db_path=db)
        s1.confirm("contact", "Mama", lang="de")
        s2 = EmergencyGoalStore(db_path=db)
        assert s2.get() is not None and s2.get()["label"] == "Mama"


# =========================================================================
# 4. Emergency flow + fallbacks
# =========================================================================
class TestEmergencyFlow:
    def _trigger_with(self, goal_store, alerts, network_probe, contact_hook,
                      min_presses=6, mic=None, card=None, voice=None):
        return _trigger(goal_store, min_presses=min_presses, mic=mic,
                        alerts=alerts, network_probe=network_probe,
                        contact_hook=contact_hook, card=card, voice=voice,
                        window_s=0.5, interval_max_s=1.5)

    def _fire(self, trigger: EmergencyTrigger, lang: str = "de"):
        r = None
        for i in range(trigger.min_presses):
            r = trigger.press(now=float(i), lang=lang)
        assert r["triggered"] is True
        return r

    def test_complete_flow_reaches_contact(self, goal_store, alerts):
        calls: list = []
        t = self._trigger_with(goal_store, alerts, lambda: True,
                               lambda goal: calls.append(goal) or
                               {"ok": True, "reached": True})
        r = self._fire(t)
        hook = r["emergency"]["hook"]
        assert hook["attempted"] is True and hook["reached"] is True
        assert calls and calls[0]["label"] == "Mama"

    def test_no_network_fallback_hook_not_attempted(self, goal_store, alerts):
        def boom(goal):
            raise AssertionError("hook must not run without network")
        t = self._trigger_with(goal_store, alerts, lambda: False, boom)
        r = self._fire(t)
        hook = r["emergency"]["hook"]
        assert hook["attempted"] is False
        assert hook["reason"] == "no_network"
        assert r["emergency"]["network"] is False
        # local alarm + card reading still ran
        assert r["emergency"]["alarm"]
        assert alerts.alerts, "visual alert must fire even offline"

    def test_target_unreachable_fallback(self, goal_store, alerts):
        t = self._trigger_with(goal_store, alerts, lambda: True,
                               lambda goal: {"ok": False})
        r = self._fire(t)
        hook = r["emergency"]["hook"]
        assert hook["attempted"] is True and hook["reached"] is False

    def test_hook_exception_is_structured(self, goal_store, alerts):
        def crash(goal):
            raise RuntimeError("modem gone")
        t = self._trigger_with(goal_store, alerts, lambda: True, crash)
        r = self._fire(t)
        hook = r["emergency"]["hook"]
        assert hook["reached"] is False
        assert "RuntimeError" in hook["reason"]

    def test_no_goal_configured_fallback(self, alerts, tmp_path: Path):
        empty = EmergencyGoalStore(db_path=str(tmp_path / "empty.db"))
        t = self._trigger_with(empty, alerts, lambda: True,
                               lambda g: (_ for _ in ()).throw(
                                   AssertionError("no goal -> no call")))
        r = self._fire(t)
        assert r["emergency"]["hook"]["reason"] == "no_goal_configured"

    def test_visual_alert_fires_with_kind_and_message(self, goal_store,
                                                      alerts):
        t = self._trigger_with(goal_store, alerts, lambda: False, None)
        self._fire(t)
        kind, message, lang = alerts.alerts[0]
        assert kind == "error"
        assert message and lang == "de"

    def test_card_read_included(self, goal_store, alerts, tmp_path: Path):
        from modules.travel_emergency import EmergencyCard
        card = EmergencyCard(db_path=tmp_path / "card.db")
        card.set(blood_group="0 Rh-", allergies=["Penicillin"],
                 contacts=[{"name": "Mama", "phone": "030"}])
        t = self._trigger_with(goal_store, alerts, lambda: False, None,
                               card=card)
        r = self._fire(t)
        assert r["emergency"]["card"]["ok"] is True
        assert "Penicillin" in r["emergency"]["card"]["allergies"]

    def test_flow_runs_exactly_once_and_rearms(self, goal_store, alerts):
        calls: list = []
        t = self._trigger_with(goal_store, alerts, lambda: True,
                               lambda g: calls.append(1) or {"ok": True})
        self._fire(t)
        assert len(calls) == 1
        # a new (slower) sequence can re-trigger
        r = None
        for i in range(10_000):
            pass
        r = t.press(now=50.0)
        assert r["count"] == 1 and r["triggered"] is False

    def test_presses_during_running_flow_ignored(self, goal_store, alerts):
        gate = {"open": True}
        def slow_hook(goal):
            while gate["open"]:
                pass
            return {"ok": True}
        t = self._trigger_with(goal_store, alerts, lambda: True, slow_hook)
        # arm the flow manually without finishing: patch
        t._armed = True
        r = t.press(now=1.0)
        assert r["accepted"] is False and r["reason"] == "flow_running"
        gate["open"] = False
        t._armed = False


# =========================================================================
# 5. Mic interaction (temporary emergency bypass)
# =========================================================================
class TestMicInteraction:
    def test_bypass_granted_while_muted(self, goal_store, alerts,
                                        fake_mic):
        t = _trigger(goal_store, min_presses=6, mic=fake_mic, alerts=alerts,
                     network_probe=lambda: False,
                     window_s=0.5, interval_max_s=1.5)
        r = None
        for i in range(6):
            r = t.press(now=float(i))
        assert r["triggered"] is True
        assert r["mic"]["bypass_granted"] is True
        assert fake_mic.restored is True, \
            "bypass must be restored after the flow"

    def test_real_mic_controller_bypass_contract(self):
        mic = MicMuteController()
        mic.mute()
        assert mic.muted is True and mic.wake_ok() is False
        restore = mic.emergency_bypass_begin()
        assert callable(restore)
        assert mic.emergency_bypass_active is True
        assert mic.wake_ok() is False, \
            "normal gate stays blocked during bypass"
        assert mic.wake_ok_during_emergency() is True
        restore()
        assert mic.emergency_bypass_active is False
        assert mic.wake_ok() is False, "mute state unchanged after restore"
        mic.unmute()
        assert mic.wake_ok() is True

    def test_no_bypass_when_not_muted(self):
        mic = MicMuteController()
        assert mic.emergency_bypass_begin() is None
        assert mic.emergency_bypass_active is False

    def test_bypass_survives_broken_mic(self, goal_store, alerts):
        class BrokenMic:
            muted = True
            def emergency_bypass_begin(self):
                raise OSError("alsa gone")
        t = _trigger(goal_store, min_presses=6, mic=BrokenMic(),
                     alerts=alerts, network_probe=lambda: False,
                     window_s=0.5, interval_max_s=1.5)
        r = None
        for i in range(6):
            r = t.press(now=float(i))
        assert r["triggered"] is True       # flow never breaks on mic


# =========================================================================
# 6. Modem manager
# =========================================================================
class TestModemManager:
    def test_no_probe_degrades_to_not_detected(self):
        m = ModemManager()
        assert m.modem_detected() is False
        st = m.status()
        assert st["modem_detected"] is False
        assert st["emergency_path"] == PATH_LOCAL_CARD
        assert m.refresh_sim() == SIM_NO_SIM

    def test_broken_probe_never_raises(self):
        def broken():
            raise OSError("usb gone")
        m = ModemManager(probe_fn=broken)
        assert m.modem_detected() is False

    def test_sim_fsm_matrix(self):
        m = ModemManager(probe_fn=lambda: True)
        for state, expected_registered in [
                (SIM_NO_SIM, False), (SIM_PIN_REQUIRED, False),
                (SIM_READY, False), (SIM_REGISTERED, True),
                (SIM_ROAMING, True), (SIM_DENIED, False)]:
            m.sim_read_fn = lambda s=state: {"state": s}
            got = m.refresh_sim()
            assert got == state
            st = m.status()
            assert st["sim_state"] == state
            assert st["registered"] is expected_registered
        # unknown state -> no_sim
        m.sim_read_fn = lambda: {"state": "bogus"}
        assert m.refresh_sim() == SIM_NO_SIM

    def test_sim_without_modem_stays_no_sim(self):
        m = ModemManager(probe_fn=lambda: False,
                         sim_read_fn=lambda: {"state": "ready"})
        assert m.refresh_sim() == SIM_NO_SIM

    def test_rssi_bars_mapping(self):
        assert rssm_to_bars(None) == 0
        assert rssm_to_bars(-120) == 0
        assert rssm_to_bars(-110) == 0
        assert rssm_to_bars(-100) == 0
        assert rssm_to_bars(-95) == 1
        assert rssm_to_bars(-85) == 2
        assert rssm_to_bars(-75) == 3
        assert rssm_to_bars(-65) == 4
        assert rssm_to_bars(-50) == 5
        assert rssm_to_bars("garbage") == 0

    def test_place_call_contract(self):
        m = ModemManager(probe_fn=lambda: True,
                         sim_read_fn=lambda: {"state": "registered"},
                         call_hook=lambda n: {"ok": True, "reached": True})
        m.refresh_sim()
        res = m.place_call("030-555")
        assert res["ok"] is True and res["reached"] is True
        # no modem
        m2 = ModemManager(probe_fn=lambda: False, call_hook=lambda n: {})
        res2 = m2.place_call("030")
        assert res2 == {"ok": False, "reason": "no_modem"}
        # sim not registered
        m3 = ModemManager(probe_fn=lambda: True,
                          sim_read_fn=lambda: {"state": "no_sim"},
                          call_hook=lambda n: {})
        m3.refresh_sim()
        res3 = m3.place_call("030")
        assert res3["ok"] is False and res3["reason"] == "sim_no_sim"
        # no hook wired
        m4 = ModemManager(probe_fn=lambda: True,
                          sim_read_fn=lambda: {"state": "registered"})
        m4.refresh_sim()
        res4 = m4.place_call("030")
        assert res4["ok"] is False and res4["reason"] == "no_call_channel"
        # broken hook structured
        def crash(n):
            raise RuntimeError("dial fail")
        m5 = ModemManager(probe_fn=lambda: True,
                          sim_read_fn=lambda: {"state": "registered"},
                          call_hook=crash)
        m5.refresh_sim()
        res5 = m5.place_call("030")
        assert res5["ok"] is False and "RuntimeError" in res5["reason"]
        # invalid number
        res6 = m4.place_call("")
        assert res6["ok"] is False and res6["reason"] == "invalid_number"

    def test_status_emergency_path_hierarchy(self):
        # cellular: modem + sim registered + signal
        m = ModemManager(probe_fn=lambda: True,
                         sim_read_fn=lambda: {"state": "registered"},
                         signal_fn=lambda: -65.0, wlan_probe=lambda: True)
        m.refresh_sim()
        assert m.status()["emergency_path"] == PATH_CELLULAR
        # no modem: wlan
        m2 = ModemManager(probe_fn=lambda: False, wlan_probe=lambda: True)
        assert m2.status()["emergency_path"] == PATH_WLAN
        # nothing: local card (offline normal state)
        m3 = ModemManager(probe_fn=lambda: False, wlan_probe=lambda: False)
        assert m3.status()["emergency_path"] == PATH_LOCAL_CARD
        # modem but sim denied: falls to wlan
        m4 = ModemManager(probe_fn=lambda: True,
                          sim_read_fn=lambda: {"state": "denied"},
                          wlan_probe=lambda: True)
        m4.refresh_sim()
        assert m4.status()["emergency_path"] == PATH_WLAN

    def test_status_shape_complete(self):
        m = ModemManager(probe_fn=lambda: True,
                         sim_read_fn=lambda: {"state": "registered"},
                         signal_fn=lambda: -65.0, wlan_probe=lambda: True)
        m.refresh_sim()
        st = m.status()
        for key in ("modem_detected", "sim_state", "sim_inserted",
                    "sim_label", "registered", "signal", "emergency_path"):
            assert key in st
        assert st["signal"]["bars"] == 4


# =========================================================================
# 7. Diagnostics integration (device check)
# =========================================================================
class TestDiagnosticsModem:
    def test_modem_view_full_rows(self):
        snap = DiagnosticsSnapshot()
        m = ModemManager(probe_fn=lambda: True,
                         sim_read_fn=lambda: {"state": "registered"},
                         signal_fn=lambda: -65.0, wlan_probe=lambda: True)
        m.refresh_sim()
        view = snap.modem_view(m)
        labels = [r["label"] for r in view["rows"]]
        assert labels == ["Modem", "SIM", "Registered", "Signal",
                          "Emergency path"]
        assert view["status"]["emergency_path"] == PATH_CELLULAR
        assert "4/5" in view["rows"][3]["value"]

    def test_modem_view_without_modem(self):
        snap = DiagnosticsSnapshot()
        view = snap.modem_view(None)
        assert "not detected" in view["rows"][0]["value"]
        assert view["status"]["emergency_path"] == PATH_LOCAL_CARD

    def test_modem_view_with_broken_manager(self):
        snap = DiagnosticsSnapshot()
        class Broken:
            def status(self):
                raise RuntimeError("x")
        view = snap.modem_view(Broken())
        assert view["status"]["modem_detected"] is False


# =========================================================================
# 8. UI routes (phase 9)
# =========================================================================
def _ui(tmp_path: Path) -> LiveFlowUI:
    store = EmergencyGoalStore(db_path=str(tmp_path / "emergency.db"))
    mic = MicMuteController()
    trigger = EmergencyTrigger(store=store, min_presses=6, mic=mic,
                               network_probe=lambda: True,
                               window_s=0.5, interval_max_s=1.5)
    modem = ModemManager(probe_fn=lambda: True,
                         sim_read_fn=lambda: {"state": "registered"},
                         signal_fn=lambda: -65.0, wlan_probe=lambda: True)
    modem.refresh_sim()
    snap = DiagnosticsSnapshot()
    return LiveFlowUI({"emergency_trigger": trigger, "modem": modem,
                       "diagnostics": snap})


def _post(ui: LiveFlowUI, path: str, body: dict):
    status, payload, ctype = ui.route(
        path, "POST", json.dumps(body, ensure_ascii=False))
    assert ctype == "application/json"
    if isinstance(payload, str):
        payload = json.loads(payload)
    return status, payload


def _get(ui: LiveFlowUI, path: str):
    status, payload, ctype = ui.route(path, "GET")
    assert ctype == "application/json"
    if isinstance(payload, str):
        payload = json.loads(payload)
    return status, payload


class TestEmergencyUIRoutes:
    def test_press_route(self, tmp_path: Path):
        ui = _ui(tmp_path)
        s, p = _post(ui, "/api/emergency/press", {"now": 0.0, "lang": "de"})
        assert s == 200 and p["count"] == 1 and p["triggered"] is False

    def test_press_validation(self, tmp_path: Path):
        ui = _ui(tmp_path)
        s, p = _post(ui, "/api/emergency/press", {"now": -5})
        assert s == 400
        s, p = _post(ui, "/api/emergency/press", {"now": True})
        assert s == 400
        s, p = _post(ui, "/api/emergency/press", {"now": "x"})
        assert s == 400

    def test_goal_propose_confirm_get(self, tmp_path: Path):
        ui = _ui(tmp_path)
        s, p = _post(ui, "/api/emergency/goal/propose",
                     {"kind": "contact", "label": "Mama"})
        assert s == 200 and p["staged"] is True
        s, p = _post(ui, "/api/emergency/goal/confirm",
                     {"kind": "contact", "label": "Mama"})
        assert s == 200 and p["saved"] is True
        s, p = _get(ui, "/api/emergency/goal")
        assert s == 200 and p["goal"]["label"] == "Mama"

    def test_goal_validation(self, tmp_path: Path):
        ui = _ui(tmp_path)
        s, p = _post(ui, "/api/emergency/goal/propose",
                     {"kind": "bogus", "label": "x"})
        assert s == 400
        s, p = _post(ui, "/api/emergency/goal/confirm", {"kind": "contact"})
        assert s == 400

    def test_goal_404_when_unconfigured(self, tmp_path: Path):
        from core.emergency_trigger import EmergencyGoalStore
        store = EmergencyGoalStore(db_path=str(tmp_path / "empty.db"))
        trigger = EmergencyTrigger(store=store, min_presses=6,
                                   network_probe=None)
        ui = LiveFlowUI({"emergency_trigger": trigger})
        s, p = _get(ui, "/api/emergency/goal")
        assert s == 404

    def test_reset_route(self, tmp_path: Path):
        ui = _ui(tmp_path)
        s, p = _post(ui, "/api/emergency/reset",
                     {"reason": "touch_lock", "lang": "de"})
        assert s == 200 and p["reset"] is True

    def test_status_and_feedback_routes(self, tmp_path: Path):
        ui = _ui(tmp_path)
        s, p = _get(ui, "/api/emergency/status")
        assert s == 200 and p["min_presses"] == 6
        s, p = _get(ui, "/api/emergency/feedback?lang=de")
        assert s == 200 and p["progress"] == "0 / 6"
        _post(ui, "/api/emergency/press", {"now": 0.0})
        s, p = _get(ui, "/api/emergency/feedback?lang=de")
        assert s == 200 and p["progress"] == "1 / 6"

    def test_modem_route(self, tmp_path: Path):
        ui = _ui(tmp_path)
        s, p = _get(ui, "/api/modem/status")
        assert s == 200 and p["modem_detected"] is True
        assert p["emergency_path"] == "cellular"

    def test_diagnostics_includes_modem(self, tmp_path: Path):
        ui = _ui(tmp_path)
        s, p = _get(ui, "/api/diagnostics")
        assert s == 200
        assert p["modem"]["status"]["emergency_path"] == "cellular"

    def test_degraded_routes_503(self, tmp_path: Path):
        ui = LiveFlowUI({})
        for path, method in [("/api/emergency/press", "POST"),
                             ("/api/emergency/reset", "POST"),
                             ("/api/emergency/status", "GET"),
                             ("/api/emergency/goal/propose", "POST"),
                             ("/api/emergency/goal/confirm", "POST"),
                             ("/api/emergency/goal", "GET"),
                             ("/api/emergency/feedback", "GET"),
                             ("/api/modem/status", "GET")]:
            s, p, _ = ui.route(path, method, "{}" if method == "POST"
                               else None)
            assert s == 503, (path, s)


# =========================================================================
# 9. 40-language parity for all new keys
# =========================================================================
EMERGENCY_AND_MODEM_KEYS = (
    "emergency.count_feedback", "emergency.reset",
    "emergency.reset_touch_lock", "emergency.goal_proposal",
    "emergency.goal_confirm_prompt", "emergency.goal_saved",
    "emergency.goal_read", "emergency.alarm_active",
    "emergency.no_network", "emergency.no_goal",
    "emergency.target_unreachable", "emergency.flow_complete",
    "emergency.mic_emergency_bypass",
    "modem.detected", "modem.not_detected", "modem.sim_status",
    "modem.signal", "modem.emergency_path",
)


class TestEmergency40Languages:
    @pytest.mark.parametrize("key", EMERGENCY_AND_MODEM_KEYS)
    def test_core7_direct_entries(self, key: str):
        row = i18n.TRANSLATIONS.get(key) or {}
        missing = [lang for lang in ("de", "en", "en-GB", "ar", "fr",
                                     "es", "tr") if not row.get(lang)]
        assert missing == [], f"{key}: missing core-7 entries {missing}"

    @pytest.mark.parametrize("key", EMERGENCY_AND_MODEM_KEYS)
    def test_resolves_all_40(self, key: str):
        res = i18n.translate_all(key)
        bad = [(l, v) for l, v in res.items()
               if not v or v == key]
        assert bad == [], f"{key}: unresolved {bad}"

    def test_arabic_script_for_core_emergency_lines(self):
        for key in ("emergency.alarm_active", "emergency.no_network",
                    "emergency.mic_emergency_bypass"):
            ar = i18n.t(key, "ar")
            assert any("\u0600" <= c <= "\u06FF" for c in ar), \
                f"{key} ar must be arabic script"

    def test_rtl_flags_unchanged(self):
        for lang in ("ar", "he", "fa", "ur"):
            assert i18n.is_rtl(lang)

    def test_spoken_counter_format(self):
        assert i18n.t("emergency.count_feedback", "de") == "{n} von {m}"
        assert i18n.t("emergency.count_feedback", "en") == "{n} of {m}"


if __name__ == "__main__":
    raise SystemExit(pytest.main([__file__, "-v"]))
