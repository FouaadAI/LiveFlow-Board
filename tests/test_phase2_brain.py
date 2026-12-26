"""LiveFlow OS - Phase 2 gate tests (Gate-Check 2).

Covers:
  - core/fast_router.py    : 0-ms deterministic routing, multilingual triggers,
                              parameter extraction, NO-LLM latency budget
  - core/context_guard.py  : hard token budget, automatic JSON checkpoints in
                              liveflow.db (session_checkpoints), context slimming
  - core/agent_self_monitor.py: temperature state machine with hysteresis,
                              RAM guard, LLM profile selection, pause/resume hooks

Run: python -m pytest tests/test_phase2_brain.py -v
"""

from __future__ import annotations

import json
import sqlite3
import sys
import time
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO_ROOT))

from core.fast_router import FastRouter, RouteDecision, parse_duration, parse_quran_ref, parse_list_item, parse_prayer_name
from core.context_guard import ContextGuard, estimate_tokens, DEFAULT_MAX_INPUT_TOKENS
from core.agent_self_monitor import (AgentSelfMonitor, STATE_NORMAL, STATE_THROTTLE,
                                      STATE_PAUSE, LLM_PROFILE_NORMAL, LLM_PROFILE_THROTTLE,
                                      LLM_PROFILE_PAUSE)

LIVEFLOW_DB = REPO_ROOT / "storage" / "liveflow.db"

# ---------------------------------------------------------------------------
# fast_router
# ---------------------------------------------------------------------------

class TestFastRouter:
    def setup_method(self):
        self.router = FastRouter()

    def test_german_recipe(self):
        d = self.router.route("Zeig mir ein Rezept für Kibbeh")
        assert d.intent == "recipes_search"
        assert d.confidence >= 0.7
        assert d.route_latency_ms < 5.0

    def test_english_recipe_with_servings(self):
        d = self.router.route("I want a cake recipe for 4 people")
        assert d.intent == "recipes_search"
        assert d.params.get("servings") == 4

    def test_arabic_add_to_list(self):
        d = self.router.route("أضف حليب إلى قائمة المشتريات")
        assert d.intent == "lists_add"
        assert d.params.get("title"), "item title must be extracted"
        assert d.route_latency_ms < 5.0

    def test_english_add_to_list_with_amount(self):
        d = self.router.route("add 2 kg rice to the shopping list")
        assert d.intent == "lists_add"
        assert d.params.get("title").lower().find("rice") >= 0
        assert d.params.get("amount") == 2.0
        assert d.params.get("unit") == "kg"

    def test_timer_german(self):
        d = self.router.route("Stelle einen Timer auf 5 Minuten")
        assert d.intent == "timer_set"
        assert d.params.get("duration_sec") == 300

    def test_quran_reference(self):
        d = self.router.route("Öffne Sure 2:255 im Mushaf")
        assert d.intent == "quran_open"
        assert d.params.get("surah") == 2
        assert d.params.get("ayah") == 255

    def test_quran_by_arabic_name(self):
        d = self.router.route("Zeig mir Sure Al-Mulk")
        assert d.intent == "quran_open"
        assert d.params.get("surah") == 67

    def test_prayer_time_arabic(self):
        d = self.router.route("Wann ist das Maghrib-Gebet heute?")
        assert d.intent == "prayer_times"
        assert d.params.get("prayer") == "maghrib"

    def test_kids_mode(self):
        d = self.router.route("Kindermodus für ABC lernen")
        assert d.intent == "kids_open"

    def test_system_status(self):
        d = self.router.route("Wie ist mein Akkustand und die Temperatur?")
        assert d.intent == "system_status"

    def test_unknown_stays_unknown(self):
        d = self.router.route("Erzähl mir einen Witz über Pinguine")
        assert d.intent == "unknown"
        assert d.confidence <= 0.5 or d.params == {}

    def test_no_llm_latency_budget(self):
        """1000 route() calls must stay well under 5 ms average (0-ms guarantee)."""
        probes = ["Timer auf 10 Minuten", "أذكار الصباح", "rezept für hummus",
                  "sure 1:1 öffnen", "einkaufsliste milch", "batterie status"]
        t0 = time.perf_counter()
        for _ in range(1000):
            for p in probes:
                self.router.route(p)
        avg_ms = (time.perf_counter() - t0) / (1000 * len(probes)) * 1000
        assert avg_ms < 5.0, f"router too slow: {avg_ms:.2f} ms avg"

    def test_route_decision_is_dataclass(self):
        d = self.router.route("Timer auf 5 Minuten")
        assert isinstance(d, RouteDecision)


# ---------------------------------------------------------------------------
# context_guard
# ---------------------------------------------------------------------------

@pytest.mark.skipif(not LIVEFLOW_DB.exists(), reason="liveflow.db required")
class TestContextGuard:
    def setup_method(self, tmp_path=None):
        # RULE: real storage/*.db are NEVER mutated by tests (Phase 8/9),
        # so ContextGuard runs against a schema copy in tmp
        import shutil, tempfile
        base = Path(tempfile.mkdtemp(prefix="lfctx-"))
        dst = base / "liveflow.db"
        shutil.copy2(LIVEFLOW_DB, dst)
        self._tmpdir = base
        self.guard = ContextGuard(dst)

    def test_token_estimate_positive(self):
        assert estimate_tokens("hello world") > 0
        assert estimate_tokens("مرحبا بالعالم") > 0
        assert estimate_tokens("") == 0

    def test_begin_session(self):
        sid = self.guard.begin_session("Build the recipes module")
        assert sid.startswith("sess-")

    def test_checkpoint_after_4_steps(self):
        self.guard.begin_session("Test goal")
        cp_made = False
        for i in range(4):
            self.guard.push("user", f"step {i} dialogue text")
            self.guard.complete_step(f"did step {i}")
            if getattr(self.guard, "_last_checkpoint", False):
                cp_made = True
        assert cp_made, "checkpoint must fire at the 4th completed step"

    def test_checkpoint_over_token_trigger(self):
        self.guard.begin_session("Test big dialogue")
        big = "word " * 2000  # ~600 tokens per push
        res = self.guard.push("user", big)
        res2 = self.guard.push("assistant", big)
        assert self.guard.state.token_budget_used > 1100
        assert res2["checkpoint"] or res["checkpoint"]

    def test_checkpoint_persisted_in_db(self):
        self.guard.begin_session("DB persistence goal")
        self.guard.push("user", "first turn")
        self.guard.complete_step("first done")
        info = self.guard.create_checkpoint(pending_action="verify table row")
        assert info["checkpoint_id"].startswith("cp-")
        conn = sqlite3.connect(str(self.guard.db_path))
        row = conn.execute(
            "SELECT session_id, step_index, active_goal, completed_steps_json, pending_action, "
            "token_budget_used FROM session_checkpoints WHERE checkpoint_id=?",
            (info["checkpoint_id"],)).fetchone()
        conn.close()
        assert row is not None
        assert row[0] == self.guard.session_id
        assert row[2] == "DB persistence goal"
        assert json.loads(row[3]) == ["first done"]
        assert row[4] == "verify table row"

    def test_load_checkpoint_roundtrip(self):
        self.guard.begin_session("roundtrip goal")
        self.guard.complete_step("step A")
        info = self.guard.create_checkpoint(pending_action="step B")
        loaded = self.guard.load_checkpoint(info["checkpoint_id"])
        assert loaded["active_goal"] == "roundtrip goal"
        assert loaded["completed_steps"] == ["step A"]
        assert loaded["pending_action"] == "step B"

    def test_multi_step_micro_context_within_budget(self):
        self.guard.begin_session("multi-step task")
        for i in range(6):
            self.guard.push("user", "x " * 300)   # ~75 tokens each
            self.guard.complete_step(f"done {i}")
        ctx = self.guard.build_llm_context("run the next micro step")
        assert estimate_tokens(ctx) <= DEFAULT_MAX_INPUT_TOKENS
        assert "GOAL: multi-step task" in ctx

    def test_hard_budget_drop_completed(self):
        self.guard.begin_session("budget test")
        for i in range(10):
            self.guard.push("user", "y " * 5000)  # > 1000 tokens each
            self.guard.complete_step(f"d{i}")
        ctx = self.guard.build_llm_context("next step prompt " * 200)
        assert estimate_tokens(ctx) <= DEFAULT_MAX_INPUT_TOKENS


# ---------------------------------------------------------------------------
# agent_self_monitor
# ---------------------------------------------------------------------------

class FakeThermal:
    def __init__(self, temps):
        self.temps = list(temps)
        self.idx = 0

    def __call__(self):
        t = self.temps[min(self.idx, len(self.temps) - 1)]
        self.idx += 1
        return t


class TestAgentSelfMonitor:
    def _monitor(self, temps, paused_calls, resumed_calls):
        monitor = AgentSelfMonitor(
            llm_pause_hook=lambda: paused_calls.append(1),
            llm_resume_hook=lambda: resumed_calls.append(1),
            thermal_reader=FakeThermal(temps))
        return monitor

    def test_normal_state(self):
        paused, resumed = [], []
        m = self._monitor([50.0, 55.0], paused, resumed)
        m.read_ram = lambda: (31510, 5000)
        m.read_disk_free = lambda: 10_000_000
        eff = m.evaluate()
        assert eff["state"] == STATE_NORMAL
        assert eff["llm_profile"] == {"max_tokens": 350, "threads": 3}
        assert not eff["llm_paused"]
        assert not paused

    def test_throttle_at_65(self):
        paused, resumed = [], []
        m = self._monitor([65.0], paused, resumed)
        eff = m.evaluate()
        assert eff["state"] == STATE_THROTTLE
        assert eff["llm_profile"] == {"max_tokens": 160, "threads": 2}
        assert not eff["llm_paused"], "65C is throttle, not pause"

    def test_pause_at_75_with_hook(self):
        paused, resumed = [], []
        m = self._monitor([75.0], paused, resumed)
        eff = m.evaluate()
        assert eff["state"] == STATE_PAUSE
        assert eff["llm_profile"] == {"max_tokens": 0, "threads": 0}
        assert eff["llm_paused"] and eff["fast_router_fallback"]
        assert len(paused) == 1, "pause hook must fire exactly once"

    def test_hysteresis_resume_below_62(self):
        paused, resumed = [], []
        m = self._monitor([76.0, 70.0, 65.0, 61.0, 61.0], paused, resumed)
        # keep RAM-guard out of the picture (deterministic state-machine test)
        m.read_ram = lambda: (31510, 5000)
        m.read_disk_free = lambda: 10_000_000
        m.evaluate()
        assert m.state == STATE_PAUSE
        m.evaluate(); m.evaluate()   # still paused (>=62 keeps pause under hysteresis)
        assert m.state == STATE_PAUSE
        eff = m.evaluate()           # 61 < 62 -> resume
        assert m.state == STATE_NORMAL
        assert eff["llm_profile"] == {"max_tokens": 350, "threads": 3}
        assert resumed, "resume hook must fire"

    def test_guard_llm_turn(self):
        # deterministic free-RAM (host RAM state must not influence this gate test)
        class M(AgentSelfMonitor):
            def read_ram(self):
                return (31510, 5000)  # plenty free
        m = M(thermal_reader=FakeThermal([50.0]))
        assert m.guard_llm_turn(500) == 350
        m2 = M(thermal_reader=FakeThermal([68.0]))
        assert m2.guard_llm_turn(500) == 160
        m3 = M(thermal_reader=FakeThermal([80.0]))
        assert m3.guard_llm_turn(500) == 0

    def test_ram_guard_forces_fallback(self):
        m = AgentSelfMonitor(
            llm_pause_hook=lambda: None,
            thermal_reader=FakeThermal([50.0]),
            battery_hook=None)
        # monkeypatch read_ram to simulate exhausted RAM
        m.read_ram = lambda: (7800, 392)  # 392 MB free < LLM budget
        eff = m.evaluate()
        assert eff["llm_paused"] and eff["fast_router_fallback"], (
            "not enough RAM for the 2.5GB LLM: 0ms fast-router fallback required")

    def test_read_system_fills_defaults(self):
        m = AgentSelfMonitor(thermal_reader=FakeThermal([60.0]))
        read = m.read_system()
        assert read.ram_free_mb > 0
        assert read.disk_free_mb > 0


if __name__ == "__main__":
    raise SystemExit(pytest.main([__file__, "-v"]))
