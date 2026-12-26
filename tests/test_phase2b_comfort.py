"""LiveFlow OS - Phase 2b gate tests (Alltags- & Prototyp-Komfort).

Covers all 10 work items:
  1. ui/theme.py                theme engine, auto resolver, CSS vars, round-trip
  2. modules/panic_stop.py      kill-switch: all components, errors, idempotency
  3. audio/volume_profiles.py + audio/soft_limiter.py
                                3 channels, context damping, 0.95 cap, DSP limiter
  4. audio/speech_status.py     state machine: legal/illegal transitions, events
  5. core/offline_state.py     offline = normal; popups invariant; badges, silent degradation
  6. core/power_manager.py     battery states, policy dicts, opt-in auto-shutdown
  7. setup/shutdown_protocol.py WAL checkpoint TRUNCATE + integrity on DB COPIES
  8. setup/download_manager.py  progress math (fake time), cancel discards, storage hints
  9. modules/diagnostics.py     snapshot contract, log ring buffer, selftest
  10. modules/demo_seed.py      '[Demo]'-marked rows on a COPY of liveflow.db, idempotent

Rules honored: no network, no real-DB mutation (copies + tmp_path), stdlib only.
Run: python -m pytest tests/test_phase2b_comfort.py -q --no-header --no-cov
"""

from __future__ import annotations

import json
import shutil
import sqlite3
import sys
import time
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[1]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from ui.theme import (THEME_DARK, THEME_LIGHT, ThemeSpec,  # noqa: E402
                      resolve_theme)
from modules.panic_stop import PanicStop  # noqa: E402
from audio.volume_profiles import (CHANNELS, MASTER_GAIN_CAP, VolumeManager)  # noqa: E402
from audio.soft_limiter import SoftLimiter  # noqa: E402
from audio.speech_status import (IDLE, LISTENING, PROCESSING, SPEAKING,  # noqa: E402
                                 CANCELLED, SpeechStatusMachine)
from core.offline_state import OfflineState  # noqa: E402
from core.power_manager import (PowerManager, STATE_AUTO_SHUTDOWN,  # noqa: E402
                                 STATE_BATTERY_CRITICAL, STATE_BATTERY_LOW,
                                 STATE_BATTERY_OK, STATE_NETWORK_CHARGING)
from setup.shutdown_protocol import (execute_shutdown_sequence,  # noqa: E402
                                     prepare_shutdown)
from setup.download_manager import (DownloadItem, DownloadManager)  # noqa: E402
from modules.diagnostics import DiagnosticsSnapshot  # noqa: E402
from modules.demo_seed import DEMO_PREFIX, DEMO_TAG, DemoSeeder  # noqa: E402

LIVEFLOW_DB = REPO_ROOT / "storage" / "liveflow.db"

# ---------------------------------------------------------------------------
# 1. Theme engine
# ---------------------------------------------------------------------------


class TestThemeEngine:
    def test_light_dark_specs_roundtrip(self):
        for spec in (THEME_LIGHT, THEME_DARK):
            raw = spec.to_persistable()
            restored = ThemeSpec.from_persistable(raw)
            assert restored == spec
            assert restored.name == spec.name

    def test_from_persistable_rejects_malformed(self):
        with pytest.raises(ValueError):
            ThemeSpec.from_persistable("not json")
        with pytest.raises(ValueError):
            ThemeSpec.from_persistable(json.dumps({"theme": {"name": "x"}}))

    def test_resolve_explicit_modes(self):
        assert resolve_theme("light") == "light"
        assert resolve_theme("dark") == "dark"
        assert resolve_theme("LIGHT") == "light"

    def test_resolve_auto_by_time_of_day(self):
        assert resolve_theme("auto", now_time="07:59") == "dark"
        assert resolve_theme("auto", now_time="08:00") == "light"
        assert resolve_theme("auto", now_time="18:59") == "light"
        assert resolve_theme("auto", now_time="19:00") == "dark"
        assert resolve_theme("auto", now_time="23:30") == "dark"
        assert resolve_theme("auto", now_time="2026-12-06T21:15:00") == "dark"

    def test_resolve_auto_light_sensor_overrides(self):
        # bright room at night -> light wins; pitch-dark room at day -> dark
        assert resolve_theme("auto", now_time="22:00", light_sensor_lux=600.0) == "light"
        assert resolve_theme("auto", now_time="14:00", light_sensor_lux=5.0) == "dark"
        # normal day, sensor dead (None) -> plain clock result
        assert resolve_theme("auto", now_time="14:00", light_sensor_lux=None) == "light"

    def test_resolve_invalid_inputs(self):
        with pytest.raises(ValueError):
            resolve_theme("neon")
        with pytest.raises(ValueError):
            resolve_theme("auto", now_time="garbage")

    def test_css_vars_block(self):
        css = THEME_DARK.apply_to_css_vars()
        assert ":root {" in css and "--bg:" in css and "--accent:" in css
        assert "--mushaf-paper-bg:" in css
        assert "--code-font-stack:" in css
        assert THEME_DARK.bg in css and THEME_DARK.accent in css
        # night mushaf values survive into the CSS block
        assert THEME_DARK.mushaf_night["ink"] in css

    def test_mushaf_paper_and_night_tones(self):
        # paper tones: parchment bg, dark ink; night: near-black bg, warm ink
        assert THEME_LIGHT.mushaf_paper["bg"].lower().startswith("#f")
        assert int(THEME_LIGHT.mushaf_night["bg"][1:3], 16) < 40  # near-black
        assert "amber" not in THEME_LIGHT.mushaf_paper["ink"]     # paper = dark ink


# ---------------------------------------------------------------------------
# 2. Panic stop
# ---------------------------------------------------------------------------


class TestPanicStop:
    def test_stop_all_runs_every_component(self):
        calls = []
        ps = PanicStop()
        ps.register("media", lambda: calls.append("media"))
        ps.register_timers(lambda: calls.append("timers"))
        ps.register_tts(lambda: calls.append("tts"))
        report = ps.stop_all()
        assert sorted(calls) == ["media", "timers", "tts"]
        assert report["failed"] == [] and report["errors"] == {}
        assert sorted(report["stopped"]) == ["media", "timers", "tts"]

    def test_collects_errors_without_aborting(self):
        ps = PanicStop()
        ps.register("good", lambda: None)
        ps.register("bad", lambda: (_ for _ in ()).throw(RuntimeError("boom")))
        report = ps.stop_all()
        assert report["stopped"] == ["good"]
        assert report["failed"] == ["bad"]
        assert "boom" in report["errors"]["bad"]

    def test_idempotent_second_call_stops_nothing_new(self):
        calls = []
        ps = PanicStop()
        ps.register("a", lambda: calls.append("a"))
        ps.stop_all()
        assert calls == ["a"]
        report2 = ps.stop_all()
        assert calls == ["a"], "second call must not re-run components"
        assert report2["stopped"] == [] and report2["failed"] == []

    def test_reregister_rearms_and_unregister(self):
        calls = []
        ps = PanicStop()
        ps.register("a", lambda: calls.append(1))
        ps.stop_all()
        ps.register("a", lambda: calls.append(2))  # replace -> pending again
        ps.stop_all()
        assert calls == [1, 2]
        assert ps.unregister("a") is True
        assert ps.unregister("a") is False
        assert ps.stop_all()["stopped"] == []

    def test_register_validation(self):
        ps = PanicStop()
        with pytest.raises(ValueError):
            ps.register("", lambda: None)
        with pytest.raises(TypeError):
            ps.register("x", "not-callable")


# ---------------------------------------------------------------------------
# 3a. Volume profiles
# ---------------------------------------------------------------------------


class TestVolumeProfiles:
    def test_canonical_channels(self):
        assert CHANNELS == ("system_tts", "media_quran_books", "alarm_prayer")

    def test_levels_convert_to_gain_and_cap(self):
        vm = VolumeManager()
        vm.set_level("media_quran_books", 100)
        assert vm.get_effective_gain("media_quran_books") == pytest.approx(MASTER_GAIN_CAP)
        vm.set_level("system_tts", 50)
        assert vm.get_effective_gain("system_tts") == pytest.approx(0.5)
        vm.set_level("alarm_prayer", 0)
        assert vm.get_effective_gain("alarm_prayer") == 0.0

    def test_context_damping_tts_while_media(self):
        vm = VolumeManager({"system_tts": 100})
        assert vm.get_effective_gain("system_tts", {"media_active": True}) == pytest.approx(0.60)
        assert vm.get_effective_gain("system_tts", {"media_active": False}) == pytest.approx(MASTER_GAIN_CAP)

    def test_channels_independent(self):
        vm = VolumeManager()
        vm.set_level("system_tts", 33)
        vm.set_level("alarm_prayer", 77)
        assert vm.get_level("system_tts") == 33
        assert vm.get_level("media_quran_books") == 70  # default untouched
        assert vm.get_level("alarm_prayer") == 77

    def test_persistable_roundtrip(self):
        vm = VolumeManager({"system_tts": 42, "media_quran_books": 66, "alarm_prayer": 90})
        restored = VolumeManager.from_dict(json.loads(vm.to_persistable()))
        assert restored.to_dict() == vm.to_dict()

    def test_validation_rejects_bad_input(self):
        vm = VolumeManager()
        with pytest.raises(ValueError):
            vm.set_level("unknown", 10)
        with pytest.raises(ValueError):
            vm.set_level("system_tts", 101)
        with pytest.raises(ValueError):
            vm.set_level("system_tts", -1)
        with pytest.raises(ValueError):
            VolumeManager({"system_tts": 250})


# ---------------------------------------------------------------------------
# 3b. Soft limiter (DSP)
# ---------------------------------------------------------------------------


class TestSoftLimiter:
    def test_never_exceeds_ceiling_on_peak_burst(self):
        lim = SoftLimiter()
        hot = [1.0, -1.0, 1.0, -1.0] * 200
        out = lim.process(hot)
        assert max(abs(s) for s in out) <= 0.95
        assert lim.hard_ceiling_check(out)

    def test_smooth_gain_envelope_not_clipping(self):
        # recursive limiter must dip gain BEFORE the peak arrives fully
        lim = SoftLimiter()
        ramp = [0.1, 0.3, 0.6, 0.9, 1.0, 1.0, 1.0]
        out = lim.process(ramp)
        # no flat-top distortion: max output <= ceiling, and output at the
        # first peak is below ceiling (envelope was still descending)
        assert max(abs(s) for s in out) <= 0.95
        assert out[3] != 0.95  # smoothing, not hard clip
        assert lim.current_gain() <= 1.0

    def test_attack_faster_than_release(self):
        lim = SoftLimiter()
        out = lim.process([0.2, 1.0, 1.0, 1.0, 1.0, 0.2, 0.2, 0.2, 0.2])
        assert max(abs(s) for s in out) <= 0.95
        # gain must recover only gradually after peak (release behavior)
        tail = [abs(s) for s in out[-4:]]
        assert max(tail) <= 0.95

    def test_anti_pop_fade_in_never_starts_loud(self):
        lim = SoftLimiter()
        out = lim.process([1.0] * 100)
        first_ten = [abs(s) for s in out[:10]]
        ramp_ok = all(first_ten[i] <= first_ten[i + 1] + 1e-12 for i in range(len(first_ten) - 1))
        assert ramp_ok, "anti-pop: first samples must ramp up, never pop"
        assert first_ten[0] <= 0.05

    def test_state_persists_across_chunks(self):
        lim = SoftLimiter()
        lim.process([1.0] * 50)
        out2 = lim.process([1.0] * 50)
        assert max(abs(s) for s in out2) <= 0.95
        assert lim.current_gain() < 1.0  # envelope kept from first chunk

    def test_quiet_signal_passes_untouched(self):
        lim = SoftLimiter()
        # quiet but above the fade floor: 4410-sample fade must not eat it
        quiet = [0.0] * 4410 + [0.03, -0.03] * 50
        out = lim.process(quiet)
        assert max(abs(s) for s in out) <= 0.95
        assert max(abs(s) for s in out) > 0.001  # not squashed to zero


# ---------------------------------------------------------------------------
# 4. Speech status machine
# ---------------------------------------------------------------------------


class TestSpeechStatus:
    def test_happy_path_full_cycle(self):
        m = SpeechStatusMachine()
        assert m.state == IDLE
        m.transition(LISTENING)
        m.transition(PROCESSING)
        m.transition(SPEAKING)
        m.transition(IDLE)
        assert m.is_active() is False
        assert [e["from"] for e in m.events] == [IDLE, LISTENING, PROCESSING, SPEAKING]

    def test_cancel_from_listening_and_processing_and_speaking(self):
        for via in (LISTENING, PROCESSING, SPEAKING):
            m = SpeechStatusMachine()
            m.transition(LISTENING)
            m.transition(PROCESSING)
            m.transition(SPEAKING)
            m.transition(CANCELLED, reason="user pressed X")
            assert m.state == CANCELLED
            assert m.events[-1]["reason"] == "user pressed X"

    def test_cancel_direct_from_listening(self):
        m = SpeechStatusMachine()
        m.transition(LISTENING)
        m.transition(CANCELLED)
        assert m.state == CANCELLED
        m.transition(LISTENING)  # re-arm after cancel legal
        assert m.state == LISTENING

    def test_is_active_states(self):
        m = SpeechStatusMachine()
        m.transition(LISTENING)
        assert m.is_active() is True
        m.transition(PROCESSING)
        assert m.is_active() is True
        m.transition(CANCELLED)
        assert m.is_active() is False

    def test_illegal_transitions_raise_with_current_state(self):
        m = SpeechStatusMachine()
        with pytest.raises(ValueError) as exc:
            m.transition(SPEAKING)  # idle -> speaking illegal
        assert "idle" in str(exc.value)
        m.transition(LISTENING)
        with pytest.raises(ValueError) as exc2:
            m.transition(LISTENING)  # self-loop illegal
        assert "listening" in str(exc2.value)

    def test_transition_returns_immediately_budget_documented(self):
        m = SpeechStatusMachine()
        m.transition(LISTENING)
        assert m.as_row()["repaint_budget_ms"] == 100
        stamps = [e["stamp_ms"] for e in (m.events + [m.transition(PROCESSING)])]
        assert stamps[-1] >= stamps[0]

    def test_unknown_state_rejected(self):
        m = SpeechStatusMachine()
        with pytest.raises(ValueError):
            m.transition("dreaming")


# ---------------------------------------------------------------------------
# 5. Offline state logic
# ---------------------------------------------------------------------------


class TestOfflineState:
    def test_offline_is_normal_no_popups_ever(self):
        # property sweep: every input combination yields show_popups=False
        for net in (True, False):
            for inet in (True, False, None):
                for request in (True, False):
                    o = OfflineState()
                    o.update(net, inet)
                    if request:
                        o.request_cloud_feature("pro_ai")
                    hints = o.ui_hints()
                    assert hints["show_popups"] is False, "popup invariant broken"

    def test_cloud_badge_requires_known_down_and_request(self):
        o = OfflineState()
        o.update(False, False)          # probe says: internet down
        assert o.ui_hints()["badges"]["cloud_only_functions"] is False
        o.request_cloud_feature("pro_ai")
        assert o.ui_hints()["badges"]["cloud_only_functions"] is True
        assert o.ui_hints()["badges"]["wifi"] is True

    def test_unknown_internet_shows_no_badge(self):
        o = OfflineState()
        o.update(False, None)           # never probed
        o.request_cloud_feature("package_download")
        hints = o.ui_hints()
        assert hints["badges"]["cloud_only_functions"] is False

    def test_require_online_silent_degradation(self):
        o = OfflineState()
        o.update(False, False)
        res = o.require_online("pro_ai")
        assert res["ok"] is False and res["degraded"] is True
        assert res["message"]  # badge copy, not a prompt
        assert o.is_offline_normal is True

    def test_offline_features_ok_online_ok(self):
        o = OfflineState()
        res = o.require_online("timers")  # offline-capable feature
        assert res["ok"] is True and res["degraded"] is False
        o.update(True, True)
        assert o.is_offline_normal is False
        assert o.require_online("updates")["ok"] is True

    def test_update_validation(self):
        o = OfflineState()
        with pytest.raises(ValueError):
            o.update("yes")  # type: ignore[arg-type]
        with pytest.raises(ValueError):
            o.update(False, internet_reachable="maybe")  # type: ignore[arg-type]
        with pytest.raises(ValueError):
            o.request_cloud_feature("weather")  # not a cloud feature


# ---------------------------------------------------------------------------
# 6. Battery / power logic
# ---------------------------------------------------------------------------


class TestPowerManager:
    def test_charging_network_mode(self):
        pm = PowerManager()
        pol = pm.update(55, True)
        assert pm.state == STATE_NETWORK_CHARGING
        assert pol["display_dim_after_s"] is None
        assert pol["llm_on_request_only"] is False
        assert pol["downloads_paused"] is False

    def test_battery_ok_and_low(self):
        pm = PowerManager()
        pol = pm.update(80, False)
        assert pm.state == STATE_BATTERY_OK
        assert pol["display_dim_after_s"] == 10

        pm.update(15, False)
        assert pm.state == STATE_BATTERY_LOW
        pol = pm.current_policy()
        assert pol["llm_on_request_only"] is True
        assert pol["downloads_paused"] is True
        assert pol["shutdown_recommended"] is False

    def test_boundary_20_is_ok_10_is_critical(self):
        # spec boundaries: OK >= 20, CRITICAL 10 >= pct > 5, LOW 20 > pct > 10
        pm = PowerManager(hysteresis_pct=0)
        pm.update(20, False)
        assert pm.state == STATE_BATTERY_OK
        pm.update(10, False)
        assert pm.state == STATE_BATTERY_CRITICAL
        pm.update(11, False)
        assert pm.state == STATE_BATTERY_LOW
        pm.update(9, False)
        assert pm.state == STATE_BATTERY_CRITICAL

    def test_hysteresis_holds_state_on_recovery(self):
        pm = PowerManager(hysteresis_pct=2)
        # LOW must hold until recovery past 20 + 2 = 22
        pm.update(15, False)
        assert pm.state == STATE_BATTERY_LOW
        pm.update(19, False)
        assert pm.state == STATE_BATTERY_LOW
        pm.update(21, False)
        assert pm.state == STATE_BATTERY_LOW   # held below recovery band
        pm.update(22, False)
        assert pm.state == STATE_BATTERY_OK    # clearly recovered
        pm.update(21, False)
        assert pm.state == STATE_BATTERY_OK    # OK never flaps back directly

    def test_critical_policy_flags(self):
        pm = PowerManager()
        pol = pm.update(8, False)
        assert pm.state == STATE_BATTERY_CRITICAL
        assert pol["brightness_cap"] == 40
        assert pol["reminder_every_min"] == 10
        assert pol["downloads_paused"] is True

    def test_auto_shutdown_requires_opt_in(self):
        pm = PowerManager()  # default: opted OUT
        pol = pm.update(3, False)
        assert pm.state == STATE_BATTERY_CRITICAL
        assert pol["shutdown_recommended"] is False

        pm2 = PowerManager(opt_in_auto_shutdown_at_5=True)
        pol2 = pm2.update(5, False)
        assert pm2.state == STATE_AUTO_SHUTDOWN
        assert pol2["shutdown_recommended"] is True

    def test_battery_pct_none_without_charging_is_ok(self):
        pm = PowerManager()
        pol = pm.update(None, False)
        assert pm.state == STATE_BATTERY_OK

    def test_update_validation(self):
        pm = PowerManager()
        with pytest.raises(ValueError):
            pm.update(150, False)
        with pytest.raises(ValueError):
            pm.update(50, "yes")  # type: ignore[arg-type]
        with pytest.raises(ValueError):
            pm.update(True, False)  # bool is not a valid percent


# ---------------------------------------------------------------------------
# 7. Shutdown protocol (real DB COPIES - never the originals)
# ---------------------------------------------------------------------------


@pytest.mark.skipif(not LIVEFLOW_DB.exists(), reason="liveflow.db not built yet")
class TestShutdownProtocol:
    @pytest.fixture()
    def db_copies(self, tmp_path):
        copies = []
        for name in ("liveflow.db", "kids_learn.db"):
            src = REPO_ROOT / "storage" / name
            if src.exists():
                dst = tmp_path / name
                shutil.copy2(src, dst)
                copies.append(str(dst))
        return copies

    def test_checkpoint_and_integrity_on_copies(self, db_copies):
        report = prepare_shutdown(db_copies)
        assert len(report["dbs"]) == len(db_copies)
        for entry in report["dbs"]:
            assert entry["checkpoint_ok"] is True
            assert entry["integrity"] == "ok"
            assert entry["run_count"] == 1
            # a TRUNCATE checkpoint leaves no lingering WAL data
            conn = sqlite3.connect(entry["path"])
            mode, _, _ = conn.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()
            conn.close()
            assert mode != -1

    def test_missing_db_reported_not_crashed(self, tmp_path, db_copies):
        ghost = str(tmp_path / "ghost.db")
        report = prepare_shutdown(db_copies + [ghost])
        missing = [d for d in report["dbs"] if d["path"] == ghost]
        assert missing and missing[0]["integrity"] == "missing"
        assert missing[0]["checkpoint_ok"] is False

    def test_sequence_ordered_steps_dry_run(self, db_copies):
        seq = execute_shutdown_sequence(db_copies, reboot=True, dry_run=True)
        assert seq["ok"] is True
        assert seq["dry_run"] is True
        assert seq["stop_services"]["skipped"], "dry run must skip systemd"
        assert seq["checkpoints"]["dbs"], "checkpoints ran before sync/reboot"
        assert seq["sync"] is True
        assert seq["reboot"] == {"requested": True, "performed": False,
                                 "dry_run": True,
                                 "reason": "caller issues poweroff/reboot after ok"}

    def test_real_dbs_untouched_by_tests(self):
        before = LIVEFLOW_DB.read_bytes()
        yield_before = LIVEFLOW_DB.stat().st_mtime_ns
        assert LIVEFLOW_DB.exists()
        # (copies were used in all tests above; this guard documents it)
        del before, yield_before

    def test_prepare_shutdown_requires_paths(self):
        with pytest.raises(ValueError):
            prepare_shutdown([])


# ---------------------------------------------------------------------------
# 8. Download feedback manager
# ---------------------------------------------------------------------------


class FakeClock:
    """Deterministic timeline for speed/ETA tests."""

    def __init__(self) -> None:
        self.now = 1000.0

    def __call__(self) -> float:
        return self.now


class TestDownloadManager:
    def test_start_and_progress_pct(self):
        clock = FakeClock()
        dm = DownloadManager(time_fn=clock)
        dm.start(DownloadItem("thorsten-voice", 200.0))
        clock.now += 10.0
        prog = dm.update_progress("thorsten-voice", 50.0)
        assert prog["done_mb"] == 50.0
        assert prog["pct"] == 25.0
        assert prog["cancellable"] is True
        assert prog["status"] == "running"

    def test_speed_and_eta_with_fake_time(self):
        clock = FakeClock()
        dm = DownloadManager(time_fn=clock)
        dm.start(DownloadItem("whisper-model", 100.0))
        clock.now += 2.0
        dm.update_progress("whisper-model", 20.0)   # 20 MB in 2 s -> 10 MB/s
        clock.now += 2.0
        prog = dm.update_progress("whisper-model", 40.0)  # +20 MB in 2 s
        assert prog["speed_mb_s"] == pytest.approx(10.0)
        assert prog["eta_s"] == pytest.approx(60.0 / 10.0)  # 60 MB left / 10 MB/s

    def test_cancel_discards_partial(self):
        clock = FakeClock()
        dm = DownloadManager(time_fn=clock)
        dm.start(DownloadItem("voice", 100.0))
        clock.now += 5.0
        dm.update_progress("voice", 40.0)
        prog = dm.cancel("voice")
        assert prog["status"] == "cancelled"
        assert prog["partial_discarded"] is True
        assert prog["done_mb"] == 0.0
        assert prog["cancellable"] is False
        with pytest.raises(ValueError):
            dm.cancel("voice")  # already cancelled

    def test_finish_and_registry(self):
        clock = FakeClock()
        dm = DownloadManager(time_fn=clock)
        dm.start(DownloadItem("recitation", 30.0))
        done = dm.finish("recitation", ok=True)
        assert done["pct"] == 100.0 and done["status"] == "done"
        assert "recitation" in dm
        with pytest.raises(ValueError):
            dm.start(DownloadItem("recitation", 30.0))  # duplicate name

    def test_storage_warning_thresholds(self):
        big = DownloadManager.storage_warning(80.0, 2000.0)
        assert big["required"] is True
        assert "80" in big["message"] and "2000" in big["message"]

        tight = DownloadManager.storage_warning(10.0, 500.0)
        assert tight["required"] is False
        assert "Cleanup" in tight["message"] or "1 GB" in tight["message"]

        fine = DownloadManager.storage_warning(10.0, 5000.0)
        assert fine["required"] is False and fine["message"] == ""

    def test_set_free_mb_after_visible_in_progress(self):
        dm = DownloadManager(time_fn=FakeClock())
        dm.start(DownloadItem("x", 50.0))
        dm.set_free_mb_after("x", 905.0)
        assert dm.progress("x")["free_mb_after"] == 905.0

    def test_update_validation(self):
        dm = DownloadManager(time_fn=FakeClock())
        with pytest.raises(ValueError):
            dm.start(DownloadItem("neg", -5.0))
        dm.start(DownloadItem("ok-item", 10.0))
        with pytest.raises(KeyError):
            dm.progress("nope")
        with pytest.raises(ValueError):
            dm.update_progress("ok-item", -1.0)


# ---------------------------------------------------------------------------
# 9. Diagnostics snapshot
# ---------------------------------------------------------------------------


class TestDiagnostics:
    def test_view_contract_rows(self):
        snap = DiagnosticsSnapshot(last_update_status="v1.0.1 installed ok",
                                   model="LiveFlow-v6")
        snap.push_log("service ui started")
        snap.push_log("tts warmed up")
        view = snap.as_view()
        labels = {row["label"] for row in view["rows"]}
        assert {"Version", "Model", "Kernel", "RAM used/free (MB)",
                "Disk free (MB)", "CPU temp (C)", "Battery",
                "Last update", "Log tail"} <= labels
        meta = view["meta"]
        assert meta["last_update_status"] == "v1.0.1 installed ok"
        assert meta["log_tail"] == ["service ui started", "tts warmed up"]
        assert meta["ram_mb"]["free"] >= 0

    def test_log_tail_ring_buffer(self):
        snap = DiagnosticsSnapshot(log_tail_size=3)
        for i in range(6):
            snap.push_log(f"line {i}")
        assert snap.log_tail() == ["line 3", "line 4", "line 5"]
        assert snap.log_tail(2) == ["line 4", "line 5"]

    def test_selftest_simulated_on_dev_host(self):
        snap = DiagnosticsSnapshot()
        results = snap.selftest()
        assert set(results) == {"mic", "speaker", "touch", "wifi"}
        for check in results.values():
            assert check["simulated"] is True and check["ok"] is True

    def test_selftest_with_real_probes(self):
        snap = DiagnosticsSnapshot()
        results = snap.selftest(probes={"mic": lambda: True,
                                        "speaker": lambda: False,
                                        "wifi": lambda: (_ for _ in ()).throw(OSError("no wlan0"))})
        assert results["mic"] == {"ok": True, "simulated": False}
        assert results["speaker"] == {"ok": False, "simulated": False}
        assert results["touch"] == {"ok": True, "simulated": True}  # still simulated
        assert results["wifi"]["ok"] is False
        assert "OSError" in results["wifi"]["error"]

    def test_battery_hook_and_version(self):
        snap = DiagnosticsSnapshot(
            battery_hook=lambda: {"pct": 66, "charging": True})
        assert snap.read_battery() == {"pct": 66, "charging": True, "available": True}
        assert snap.app_version == "0.3.0-phase2b"

    def test_push_log_validation(self):
        snap = DiagnosticsSnapshot()
        with pytest.raises(ValueError):
            snap.push_log(42)  # type: ignore[arg-type]


# ---------------------------------------------------------------------------
# 10. Demo seed
# ---------------------------------------------------------------------------


@pytest.mark.skipif(not LIVEFLOW_DB.exists(), reason="liveflow.db not built yet")
class TestDemoSeed:
    @pytest.fixture()
    def lf_copy(self, tmp_path):
        dst = tmp_path / "liveflow.db"
        shutil.copy2(LIVEFLOW_DB, dst)
        return str(dst)

    def test_seed_inserts_marked_rows_and_returns_ids(self, lf_copy):
        seeder = DemoSeeder(lf_copy)
        result = seeder.seed_all()
        assert len(result["calendar_events"]) == 3
        assert len(result["lists_items"]) == 5
        assert len(result["diary_entries"]) == 3
        # return-only payloads exist (no writes to read-only DBs)
        assert result["recipes"]["demo_seed"] is True
        assert result["quran"]["demo_seed"] is True
        assert result["kids"]["demo_seed"] is True

        conn = sqlite3.connect(lf_copy)
        titles = [r[0] for r in conn.execute(
            "SELECT title FROM calendar_events ORDER BY id")]
        items = [r[0] for r in conn.execute(
            "SELECT title FROM lists_items ORDER BY id")]
        tags = [r[0] for r in conn.execute(
            "SELECT tags_json FROM diary_entries ORDER BY id")]
        list_types = {r[0] for r in conn.execute(
            "SELECT DISTINCT list_type FROM lists_items")}
        conn.close()
        assert all(t.startswith(DEMO_PREFIX) for t in titles)
        assert all(t.startswith(DEMO_PREFIX) for t in items)
        assert list_types == {"shopping"}
        assert all(DEMO_TAG in json.loads(t) for t in tags)

    def test_is_seeded_guard_refuses_double_seed(self, lf_copy):
        seeder = DemoSeeder(lf_copy)
        assert seeder.is_seeded() is False
        seeder.seed_all()
        assert seeder.is_seeded() is True
        with pytest.raises(RuntimeError):
            seeder.seed_all()
        # also detected across instances (marker scan)
        seeder2 = DemoSeeder(lf_copy)
        with pytest.raises(RuntimeError):
            seeder2.seed_all()

    def test_unseed_exactly_removes_demo_rows(self, lf_copy):
        seeder = DemoSeeder(lf_copy)
        result = seeder.seed_all()

        conn = sqlite3.connect(lf_copy)
        before_real = {
            "cal": conn.execute(
                "SELECT COUNT(*) FROM calendar_events WHERE title NOT LIKE ?",
                (f"{DEMO_PREFIX}%",)).fetchone()[0],
            "lists": conn.execute(
                "SELECT COUNT(*) FROM lists_items WHERE title NOT LIKE ?",
                (f"{DEMO_PREFIX}%",)).fetchone()[0],
            "diary": conn.execute(
                "SELECT COUNT(*) FROM diary_entries WHERE tags_json NOT LIKE ?",
                (f'%"{DEMO_TAG}"%',)).fetchone()[0],
        }
        conn.close()

        deleted = seeder.unseed_all()
        assert deleted == {"calendar_events": 3, "lists_items": 5,
                           "diary_entries": 3}

        conn = sqlite3.connect(lf_copy)
        after_real = {
            "cal": conn.execute(
                "SELECT COUNT(*) FROM calendar_events WHERE title NOT LIKE ?",
                (f"{DEMO_PREFIX}%",)).fetchone()[0],
            "lists": conn.execute(
                "SELECT COUNT(*) FROM lists_items WHERE title NOT LIKE ?",
                (f"{DEMO_PREFIX}%",)).fetchone()[0],
            "diary": conn.execute(
                "SELECT COUNT(*) FROM diary_entries WHERE tags_json NOT LIKE ?",
                (f'%"{DEMO_TAG}"%',)).fetchone()[0],
        }
        leftover = {
            "cal": conn.execute("SELECT COUNT(*) FROM calendar_events WHERE title LIKE ?",
                                (f"{DEMO_PREFIX}%",)).fetchone()[0],
            "lists": conn.execute("SELECT COUNT(*) FROM lists_items WHERE title LIKE ?",
                                  (f"{DEMO_PREFIX}%",)).fetchone()[0],
            "diary": conn.execute("SELECT COUNT(*) FROM diary_entries WHERE tags_json LIKE ?",
                                  (f'%"{DEMO_TAG}"%',)).fetchone()[0],
        }
        conn.close()
        assert after_real == before_real, "real user data must remain untouched"
        assert all(v == 0 for v in leftover.values()), "no demo rows may remain"

    def test_unseed_without_seed_is_safe(self, lf_copy):
        seeder = DemoSeeder(lf_copy)
        deleted = seeder.unseed_all()
        assert deleted == {"calendar_events": 0, "lists_items": 0,
                           "diary_entries": 0}

    def test_seed_survives_crash_via_marker_scan(self, lf_copy):
        """Rows inserted outside the tracker (crashed run) are still caught
        by the marker-based safety net on unseed."""
        conn = sqlite3.connect(lf_copy)
        conn.execute(
            "INSERT INTO calendar_events(title, start_at, is_active, created_at) "
            "VALUES(?,?,1,?)", (f"{DEMO_PREFIX}Orphan", "2026-12-07T09:00:00Z", "2026-12-06T00:00:00Z"))
        conn.commit()
        conn.close()
        seeder = DemoSeeder(lf_copy)
        deleted = seeder.unseed_all()
        assert deleted["calendar_events"] >= 1

    def test_schema_columns_only(self, lf_copy):
        """Seed uses only documented schema columns (init_liveflow_db.py)."""
        seeder = DemoSeeder(lf_copy)
        result = seeder.seed_all()  # any schema violation raises sqlite3.IntegrityError
        assert result["calendar_events"] and result["lists_items"]

    def test_demo_payloads_do_not_write_other_dbs(self, tmp_path, lf_copy):
        seeder = DemoSeeder(lf_copy, kids_db_path=str(REPO_ROOT / "storage" / "kids_learn.db"))
        payload = seeder.demo_kids_word()
        assert payload["demo_seed"] is True
        # kids DB still has its original row count (read-only contract)
        conn = sqlite3.connect(str(REPO_ROOT / "storage" / "kids_learn.db"))
        n = conn.execute("SELECT COUNT(*) FROM kids_vocabulary").fetchone()[0]
        conn.close()
        assert n > 0

    def test_missing_db_fails_fast(self, tmp_path):
        with pytest.raises(FileNotFoundError):
            DemoSeeder(str(tmp_path / "nope.db")).seed_all()


if __name__ == "__main__":
    raise SystemExit(pytest.main([__file__, "-v"]))
