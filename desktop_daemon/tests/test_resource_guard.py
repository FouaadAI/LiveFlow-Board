"""Resource guard tests (Phase 4, plan SS6.5): windowed escalation,
honest None handling, flap-free de-escalation, level-change events
and the LaneManager effects (Lane C pause, Lane A FPS override,
Lane A stop at level 3 with NO auto-restart).

All timing is driven by a fake clock + FakeSampler: `drive` steps the
guard in 2-second increments, exactly like the production thread.
"""

from __future__ import annotations

from conftest import make_fake_manager
from liveflow_daemon.runtime.event_hub import EventHub
from liveflow_daemon.runtime.resource_guard import FakeSampler, ResourceGuard


class FakeClock:
    def __init__(self):
        self.now = 0.0

    def __call__(self) -> float:
        return self.now

    def advance(self, seconds: float) -> None:
        self.now += seconds


def make_guard(sampler=None, hub=None):
    clock = FakeClock()
    guard = ResourceGuard(
        sampler or FakeSampler(cpu=10.0, ram=20.0),
        hub=hub, interval_s=2.0, window_s=10.0, clock=clock,
    )
    return guard, clock


def drive(guard: ResourceGuard, clock: FakeClock, seconds: float,
          step_s: float = 2.0) -> None:
    elapsed = 0.0
    while elapsed < seconds:
        clock.advance(step_s)
        guard.step()
        elapsed += step_s


# -- escalation -------------------------------------------------------------------


def test_no_escalation_before_the_window_is_full():
    guard, clock = make_guard(FakeSampler(cpu=99.0, ram=10.0))
    drive(guard, clock, 8)  # samples span 6 s < the 10 s window so far
    assert guard.level == 0
    drive(guard, clock, 2)  # window full of sustained 99 % CPU
    assert guard.level == 2


def test_escalation_level1_cpu_and_ram():
    guard, clock = make_guard(FakeSampler(cpu=80.0, ram=10.0))
    drive(guard, clock, 12)
    assert guard.level == 1

    guard, clock = make_guard(FakeSampler(cpu=10.0, ram=85.0))
    drive(guard, clock, 12)
    assert guard.level == 1


def test_escalation_level2_cpu_level3_ram():
    guard, clock = make_guard(FakeSampler(cpu=95.0, ram=10.0))
    drive(guard, clock, 12)
    assert guard.level == 2

    guard, clock = make_guard(FakeSampler(cpu=10.0, ram=95.0))
    drive(guard, clock, 12)
    assert guard.level == 3


def test_none_values_never_escalate():
    guard, clock = make_guard(FakeSampler(cpu=None, ram=None, gpu=None))
    drive(guard, clock, 40)
    assert guard.level == 0
    payload = guard.status_payload()
    assert payload["cpu_percent"] is None
    assert payload["ram_percent"] is None
    assert payload["gpu_percent"] is None
    assert payload["sampler"] == "fake"

    # A None CPU does not block the RAM rule (and vice versa): each
    # metric is judged on its own measurements only.
    guard, clock = make_guard(FakeSampler(cpu=None, ram=95.0))
    drive(guard, clock, 12)
    assert guard.level == 3


def test_short_spike_does_not_escalate():
    sampler = FakeSampler(cpu=10.0, ram=10.0)
    guard, clock = make_guard(sampler)
    drive(guard, clock, 12)
    sampler.set(cpu=99.0, ram=10.0)
    drive(guard, clock, 4)  # spike inside the window, not sustained
    sampler.set(cpu=10.0, ram=10.0)
    drive(guard, clock, 12)
    assert guard.level == 0


# -- de-escalation -------------------------------------------------------------------


def test_deescalation_is_stepwise_without_flapping():
    sampler = FakeSampler(cpu=95.0, ram=10.0)
    guard, clock = make_guard(sampler)
    drive(guard, clock, 12)
    assert guard.level == 2
    sampler.set(cpu=10.0, ram=10.0)
    drive(guard, clock, 8)
    assert guard.level == 2  # calm window not yet fulfilled
    drive(guard, clock, 6)
    assert guard.level == 1  # exactly one step down
    drive(guard, clock, 6)
    assert guard.level == 1  # no second step without another window
    drive(guard, clock, 4)
    assert guard.level == 0


# -- events + status -------------------------------------------------------------------


def test_level_change_publishes_daemon_status_event():
    hub = EventHub()
    guard, clock = make_guard(FakeSampler(cpu=80.0, ram=10.0), hub=hub)
    subscription = hub.subscribe()
    try:
        drive(guard, clock, 12)
        event = subscription.queue.get(timeout=5)
        assert event["type"] == "daemon.status"
        assert event["domain"] == "system"
        assert event["payload"]["level"] == 1
        assert event["payload"]["previous_level"] == 0
        assert "cpu" in event["payload"]["reason"]
        assert event["payload"]["cpu_percent"] == 80.0
        assert subscription.queue.empty()  # exactly one change event
    finally:
        subscription.close()


def test_status_payload_reports_latest_sample():
    guard, clock = make_guard(FakeSampler(cpu=42.5, ram=33.0, gpu=None))
    guard.step()
    payload = guard.status_payload()
    assert payload == {
        "cpu_percent": 42.5, "ram_percent": 33.0, "gpu_percent": None,
        "level": 0, "level_since": payload["level_since"],
        "sampler": "fake",
    }
    assert payload["level_since"] is not None


def test_system_sampler_is_honest_on_this_platform():
    from liveflow_daemon.runtime.resource_guard import SystemSampler

    sampler = SystemSampler()
    assert sampler.name in ("proc", "windows-ctypes")
    sample = sampler.sample()
    # RAM is measurable on both supported platforms; the first CPU
    # read may be None (baseline), GPU is honestly None in v1.
    assert sample.ram_percent is not None
    assert 0.0 <= sample.ram_percent <= 100.0
    assert sample.gpu_percent is None


# -- manager effects -------------------------------------------------------------------


def test_manager_effects_level1_pauses_lane_c(tmp_path):
    clock = FakeClock()
    manager = make_fake_manager(tmp_path, guard_clock=clock)
    manager.guard._sampler.set(cpu=80.0, ram=10.0)
    drive(manager.guard, clock, 12)
    assert manager.guard.level == 1
    assert manager.lane_c.guard_paused is True
    assert manager.lane_c.status_payload()["paused_by_guard"] is True
    assert manager.degradation_level == 1
    assert manager.resources_payload()["level"] == 1
    # Level 1 does not touch Lane A.
    assert manager.lane_a.effective_fps_cap == 50.0


def test_manager_effects_level2_caps_lane_a_fps(tmp_path):
    clock = FakeClock()
    manager = make_fake_manager(tmp_path, guard_clock=clock)
    manager.guard._sampler.set(cpu=95.0, ram=10.0)
    drive(manager.guard, clock, 12)
    assert manager.guard.level == 2
    assert manager.lane_a.effective_fps_cap == 5.0
    assert manager.lane_a.status_payload()["fps_cap"] == 5.0
    # De-escalation back to 0 lifts both the cap and the Lane C pause.
    manager.guard._sampler.set(cpu=10.0, ram=10.0)
    drive(manager.guard, clock, 40)
    assert manager.guard.level == 0
    assert manager.lane_a.effective_fps_cap == 50.0
    assert manager.lane_c.guard_paused is False


def test_manager_effects_level3_stops_lane_a_without_auto_restart(tmp_path):
    clock = FakeClock()
    manager = make_fake_manager(tmp_path, guard_clock=clock)
    manager.lane_a.start()
    assert manager.lane_a.status_payload()["camera_on"] is True
    manager.guard._sampler.set(cpu=10.0, ram=95.0)
    drive(manager.guard, clock, 12)
    assert manager.guard.level == 3
    lane_a = manager.lane_a.status_payload()
    assert lane_a["camera_on"] is False
    assert lane_a["state"] == "off"
    # Full recovery to level 0 must NOT restart the camera (D4).
    manager.guard._sampler.set(cpu=10.0, ram=10.0)
    drive(manager.guard, clock, 60)
    assert manager.guard.level == 0
    assert manager.lane_a.status_payload()["camera_on"] is False
    manager.shutdown()
