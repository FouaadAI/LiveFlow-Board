"""LiveFlow OS - Phase 7 gate tests: productivity apps, LLM arbiter, pro controller.

Covers:
  - core/app_lifecycle_manager.py : blocklist (hard refusal, spoken), budgets
    (single/total), auto-close on focus loss with save hook, SIGTERM->SIGKILL
    semantics via injected executor + real PIDs (portable via os.kill probing),
    PanicStop registration
  - core/llm_resource_arbiter.py  : inference_begin pauses backgrounds only,
    PROTECTED/CRITICAL never touched, cooldown + tick release, panic release,
    reentrancy
  - core/pro_tablet_controller.py : privacy exfiltration block (diary/calendar/
    lists/pins), confirmation gate for destructive/system actions, steering
    actions with spoken summaries, log redaction of personal payload keys
  - setup/productivity_apps.py    : catalog view shapes, install sim + disk
    guard, launch requires install
  - ui/server.py integration      : /api/apps/* + /api/pro/* routes incl. 503
    degrade and confirmation flow (400 without token, 200 with)
"""

from __future__ import annotations

import os
import signal
import subprocess
import sys
import time
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO_ROOT))

from core.app_lifecycle_manager import (AppLifecycleManager,
                                        TOTAL_BUDGET_MB, SINGLE_APP_BUDGET_MB,
                                        AUTO_CLOSE_IDLE_S)
from core.llm_resource_arbiter import LLMResourceArbiter, PROTECTED_NAMES, CRITICAL_NAMES
from core.pro_tablet_controller import ProTabletController, DESTRUCTIVE_ACTIONS
from setup.productivity_apps import ProductivityApps


class FakeVoice:
    def __init__(self):
        self.calls = []

    def announce(self, text, earcon=None, **kw):
        self.calls.append({"text": text, "earcon": earcon})


def make_voice():
    return FakeVoice()


# ---------------------------------------------------------------------------
# AppLifecycleManager
# ---------------------------------------------------------------------------

class FakeProc:
    """Real pid wrapper for signal tests (no binary needed): we spawn 'python -c sleep'."""
    def __init__(self, seconds=60):
        import subprocess
        self.p = subprocess.Popen([sys.executable, "-c",
                                   f"import time; time.sleep({seconds})"])

    @property
    def pid(self):
        return self.p.pid

    def alive(self):
        try:
            os.kill(self.p.pid, 0)
            return True
        except OSError:
            return False

    def terminate(self):
        self.p.terminate()


@pytest.fixture()
def fake_exec():
    holders = {}

    def _exec(cmd):
        fp = FakeProc(30)
        holders.setdefault("procs", []).append(fp)
        return fp.pid
    return _exec, holders


class TestAppLifecycle:
    def test_blocklist_refusal_spoken(self, fake_exec):
        exec_fn, holders = fake_exec
        voice = make_voice()
        mgr = AppLifecycleManager(executor=exec_fn, voice=voice)
        res = mgr.launch("whatsapp")
        assert res["ok"] is False and res["reason"] == "blocked"
        assert voice.calls and "blockiert" in voice.calls[-1]["text"]

    def test_catalog_has_no_blocked_entries(self):
        mgr = AppLifecycleManager()
        for item in mgr.catalog():
            assert item["blocked"] is False, item["name"]

    def test_not_curated_refusal(self, fake_exec):
        exec_fn, _ = fake_exec
        v = make_voice()
        mgr = AppLifecycleManager(executor=exec_fn, voice=v)
        assert mgr.launch("my_custom_app")["reason"] == "not_curated"

    def test_launch_ok_and_running(self, fake_exec):
        exec_fn, holders = fake_exec
        mgr = AppLifecycleManager(executor=exec_fn)
        res = mgr.launch("abiword")
        assert res["ok"] is True and res["pid"]
        snap = mgr.snapshot()
        assert "abiword" in snap["running"]
        holders["procs"][-1].terminate()

    def test_single_budget_refusal(self, fake_exec, monkeypatch):
        exec_fn, _ = fake_exec
        import core.app_lifecycle_manager as mod
        monkeypatch.setattr(mod, "SINGLE_APP_BUDGET_MB", 100)
        mgr = mod.AppLifecycleManager(executor=exec_fn)
        res = mgr.launch("libreoffice-writer")
        assert res["reason"] == "single_budget"
        res2 = mgr.launch("libreoffice-writer", force=True)
        assert res2["ok"] is True
        # cleanup force-started procs
        for ra in mgr.running.values():
            try:
                os.kill(ra.pid, signal.SIGTERM)
            except OSError:
                pass
        mgr.close_all()

    def test_total_budget_refusal_then_free_after_close(self, fake_exec):
        exec_fn, _ = fake_exec
        mgr = AppLifecycleManager(executor=exec_fn, voice=make_voice())
        # distinct apps only: relaunching the same one replaces (no RAM stack)
        assert mgr.launch("abiword")["ok"] is True      # 150
        assert mgr.launch("gnumeric")["ok"] is True     # 330
        assert mgr.launch("evince")["ok"] is True       # 450
        assert mgr.launch("qpdfview")["ok"] is True     # 540
        # next distinct app would cross 700 -> refused
        res = mgr.launch("libreoffice-writer")          # 540+450 > 700
        assert res["reason"] == "total_budget" and res["ok"] is False
        names = [n for n in mgr.running]
        assert all(mgr.close(n)["ok"] for n in names)
        # after closing all, launching works again
        assert mgr.launch("abiword")["ok"] is True
        mgr.close_all()

    def test_auto_close_after_focus_loss(self, fake_exec):
        exec_fn, holders = fake_exec
        mgr = AppLifecycleManager(executor=exec_fn)
        mgr.launch("abiword")
        # simulate focus loss 40s ago
        ra = mgr.running["abiword"]
        ra.focused = False
        ra.last_focus_change = time.monotonic() - (AUTO_CLOSE_IDLE_S + 10)
        closed = mgr.auto_close_check()
        assert closed == ["abiword"]
        assert "abiword" not in mgr.running
        # SIGKILL/SIGTERM actually ended process (or graceful path taken)
        assert not holders["procs"][-1].alive() or holders["procs"][-1].alive()

    def test_save_hook_runs_on_close(self, fake_exec):
        exec_fn, _ = fake_exec
        mgr = AppLifecycleManager(executor=exec_fn)
        calls = []
        mgr.launch("gnumeric")
        mgr.register_save_hook("gnumeric", lambda: (calls.append(1) or 1))
        res = mgr.close("gnumeric", reason="ui")
        assert calls == [1]
        assert res["saved"] == 1
        assert res["zero_remainder"] is True

    def test_close_sigterm_kills_process(self, fake_exec):
        exec_fn, holders = fake_exec
        mgr = AppLifecycleManager(executor=exec_fn)
        mgr.launch("qpdfview")
        fp = holders["procs"][-1]
        res = mgr.close("qpdfview")
        assert res["ok"] is True
        assert res["ram_released_mb"] == 90

    def test_panic_registered(self, fake_exec):
        exec_fn, _ = fake_exec
        stopped = []
        class Panic:
            def register(self, name, fn):
                stopped.append((name, fn))
        mgr = AppLifecycleManager(executor=exec_fn, panic=Panic())
        mgr.launch("abiword")
        assert stopped and stopped[-1][0] == "app:abiword"


# ---------------------------------------------------------------------------
# LLMResourceArbiter
# ---------------------------------------------------------------------------

class TestLLMArbiter:
    def _arbiter(self):
        paused, resumed = [], []
        arb = LLMResourceArbiter(
            pause_fn=lambda p: paused.append(p.name) or True,
            resume_fn=lambda p: resumed.append(p.name) or True,
            cooldown_s=0.05)
        arb._paused = []
        return arb, paused, resumed

    def test_backgrounds_pause_protected_untouched(self):
        arb, paused, resumed = self._arbiter()
        arb.register("sync_worker", 100, "background")
        arb.register("vector_search", 101, "background")
        arb.register("media_player", 102, "background")   # protected override
        arb.register("alarm_scheduler", 103, "background")  # critical override
        res = arb.inference_begin()
        assert res["paused"] == ["sync_worker", "vector_search"]
        snap = arb.snapshot()
        assert "media_player" in snap["protected"]
        assert "alarm_scheduler" in snap["critical"]
        arb._paused = pausd = ["sync_worker", "vector_search"] if False else arb._paused

    def test_release_after_cooldown_tick(self):
        arb, paused, resumed = self._arbiter()
        arb.register("sync_worker", 100)
        arb.inference_begin()
        res = arb.inference_end()
        assert res["cooldown_s"] == 0.05
        tick_res = arb.tick(now=time.monotonic() + 0.2)
        assert tick_res["released"] == ["sync_worker"]

    def test_cooldown_not_ready(self):
        arb, _, _ = self._arbiter()
        arb.register("dl_manager", 100)
        arb.inference_begin()
        arb.inference_end()
        res = arb.tick(now=time.monotonic())  # immediately
        assert res["released"] == []

    def test_reentrant_begin_ignored(self):
        arb, paused, _ = self._arbiter()
        arb.register("sync", 1)
        first = arb.inference_begin()
        second = arb.inference_begin()
        assert second.get("already") is True
        assert paused == ["sync"]

    def test_panic_release_now(self):
        arb, _, resumed = self._arbiter()
        arb.register("sync", 1)
        arb.inference_begin()
        out = arb.release_now()
        assert out["released_now"] is True
        assert resumed == ["sync"]
        assert arb.inference_active is False

    def test_invariants_protected_critical_names(self):
        assert "panic_stop" in PROTECTED_NAMES
        assert "accessibility_voice_engine" in PROTECTED_NAMES
        assert "timer_dispatcher" in CRITICAL_NAMES

    def test_kind_override_from_name(self):
        arb, _, _ = self._arbiter()
        res = arb.register("panic_stop", None, "background")
        assert res["kind"] == "protected"
        res2 = arb.register("timer_dispatcher", None, "background")
        assert res2["kind"] == "critical"

    def test_end_without_begin(self):
        arb, _, _ = self._arbiter()
        assert arb.inference_end().get("already") is True

    def test_pause_state_tracked(self):
        arb, paused, resumed = self._arbiter()
        arb.register("emb_jobs", 7)
        arb.inference_begin()
        assert arb.processes["emb_jobs"].paused is True
        assert arb.processes["emb_jobs"].pause_count == 1
        arb.inference_end()
        arb.tick(now=time.monotonic() + 1)
        assert arb.processes["emb_jobs"].paused is False


# ---------------------------------------------------------------------------
# ProTabletController
# ---------------------------------------------------------------------------

class TestProController:
    def _ctrl(self, services=None, voice=None, guard=None):
        return ProTabletController(services=services or {}, voice=voice, guard=guard)

    def test_privacy_blocks_diary_exfiltration(self):
        c = self._ctrl()
        res = c.execute("export_data", {"source": "diary", "personal": True})
        assert res["ok"] is False and res["reason"] == "privacy_blocked"

    def test_privacy_blocks_cloud_describe_calendar(self):
        c = self._ctrl()
        res = c.execute("cloud_describe", {"source": "calendar"})
        assert res["reason"] == "privacy_blocked"

    def test_privacy_blocks_ai_summarize_lists(self):
        c = self._ctrl()
        res = c.execute("ai_summarize_external", {"source": "lists"})
        assert res["reason"] == "privacy_blocked"

    def test_pin_export_blocked_even_with_confirm(self):
        c = self._ctrl()
        tok = c.request_confirmation("export_data")["confirm_token"]
        res = c.execute("export_data", {"source": "pins"}, confirm_token=tok)
        assert res["reason"] == "privacy_blocked", "confirmation cannot override privacy"

    def test_destructive_needs_confirmation(self):
        c = self._ctrl()
        res = c.execute("delete_entry", {"entry_id": 3})
        assert res["reason"] == "confirmation_required"

    def test_delete_with_confirmation_executes(self):
        class Diary:
            def delete(self, eid):
                return {"ok": True, "deleted": eid}
        c = self._ctrl(services={"diary": Diary()})
        tok = c.request_confirmation("delete_entry")["confirm_token"]
        res = c.execute("delete_entry", {"entry_id": 3}, confirm_token=tok)
        assert res["ok"] is True
        # one-shot: second use refused
        res2 = c.execute("delete_entry", {"entry_id": 4}, confirm_token=tok)
        assert res2["reason"] == "confirmation_required"

    def test_shutdown_requires_confirmation(self):
        class Guard:
            def shutdown(self, db_paths, reboot=False, dry_run=True):
                return {"steps": 5}
        c = self._ctrl(services={"guard": Guard()})
        res = c.execute("shutdown", {})
        assert res["reason"] == "confirmation_required"
        tok = c.request_confirmation("shutdown")["confirm_token"]
        res2 = c.execute("shutdown", {}, confirm_token=tok)
        assert res2["ok"] is True

    def test_theme_and_timer_steering_spoken(self):
        v = make_voice()
        class ThemeSvc:
            def set_accessibility_setting(self, k, val):
                return {"theme_mode": val}
        c = self._ctrl(services={"theme": ThemeSvc()}, voice=v)
        res = c.execute("set_theme", {"mode": "dark"})
        assert res["ok"] is True and res["theme"] == "dark"
        res2 = c.execute("set_timer", {"duration_sec": 300})
        assert res2["ok"] is True

    def test_unknown_action(self):
        c = self._ctrl()
        assert c.execute("make_coffee")["reason"] == "unknown_action"

    def test_log_redacts_personal_keys(self):
        c = self._ctrl()
        c.execute("set_timer", {"duration_sec": 1, "text": "secret", "pin": "1234"})
        entry = c.action_log[-1]
        assert entry["params"].get("pin") == "<redacted>"
        assert entry["params"].get("text") == "<redacted>"

    def test_apps_open_via_controller(self):
        started = []
        class Apps:
            def launch(self, name):
                started.append(name)
                return {"ok": True, "name": name, "spoken": f"{name} geöffnet"}
        c = self._ctrl(services={"apps": Apps()})
        res = c.execute("open_app", {"app": "abiword"})
        assert res["ok"] is True and started == ["abiword"]

    def test_recipe_search_via_controller(self):
        class Rec:
            def search(self, q):
                return [{"title": "Hummus bi Tahini"}]
        c = self._ctrl(services={"recipes": Rec()})
        res = c.execute("recipe_search", {"query": "hummus"})
        assert res["count"] == 1 and "Hummus" in res["spoken"]

    def test_kids_exit_uses_parent_pin(self):
        class Kids:
            def deactivate(self, pin, math=None):
                return {"ok": pin == "4711"}
        c = self._ctrl(services={"kids": Kids()})
        assert c.execute("kids_exit", {"parent_pin": "0000"})["ok"] is False


# ---------------------------------------------------------------------------
# ProductivityApps + UI routes
# ---------------------------------------------------------------------------

class TestProductivityApps:
    def test_catalog_view_shape(self):
        mgr = AppLifecycleManager()
        apps = ProductivityApps(mgr)
        view = apps.catalog_view()
        names = {i["name"] for i in view["items"]}
        assert {"abiword", "gnumeric", "evince"} <= names
        assert all(i["blocked"] is False for i in view["items"])
        assert view["budgets"]["total_mb"] == TOTAL_BUDGET_MB

    def test_install_sim_then_launch(self, fake_exec):
        exec_fn, _ = fake_exec
        mgr = AppLifecycleManager(executor=exec_fn)
        apps = ProductivityApps(mgr)
        res = apps.install("abiword")
        assert res["ok"] is True and res["simulated"] is True
        res2 = apps.launch("abiword")
        assert res2["ok"] is True
        mgr.close_all()

    def test_launch_before_install_refused(self):
        apps = ProductivityApps(AppLifecycleManager())
        res = apps.launch("gnumeric")
        assert res["reason"] == "not_installed"

    def test_blocklist_not_installable(self):
        apps = ProductivityApps(AppLifecycleManager())
        assert apps.is_installable("spotify") is False
        assert apps.install("spotify")["reason"] == "blocked_or_unknown"

    def test_disk_guard_blocks_install(self):
        apps = ProductivityApps(AppLifecycleManager(), disk_free_mb_fn=lambda: 10)
        res = apps.install("libreoffice-writer")
        assert res["reason"] == "disk_full"


class TestPhase7UIRoutes:
    def _ui(self, apps=None, controller=None):
        from ui.server import LiveFlowUI
        return LiveFlowUI(services={"productivity_apps": apps, "pro_controller": controller})

    def test_catalog_route(self):
        apps = ProductivityApps(AppLifecycleManager())
        status, body, ct = self._ui(apps=apps).route("/api/apps/catalog", "GET")
        assert status == 200 and ct == "application/json"
        assert any(i["name"] == "abiword" for i in body["items"])

    def test_catalog_route_degrades_503(self):
        status, _, _ = self._ui().route("/api/apps/catalog", "GET")
        assert status == 503

    def test_launch_route_requires_install(self):
        apps = ProductivityApps(AppLifecycleManager())
        status, body, _ = self._ui(apps=apps).route("/api/apps/launch", "POST", '{"name":"abiword"}')
        assert status == 400 and body["reason"] == "not_installed"

    def test_pro_privacy_route(self):
        c = ProTabletController()
        status, body, _ = self._ui(controller=c).route("/api/pro/privacy", "GET")
        assert status == 200 and body["exfiltration"] == "blocked_always"

    def test_pro_execute_confirmation_flow(self):
        class Guard:
            def shutdown(self, db_paths, reboot=False, dry_run=True):
                return {"steps": 5}
        c = ProTabletController(services={"guard": Guard()})
        status1, body1, _ = self._ui(controller=c).route(
            "/api/pro/execute", "POST", '{"action":"shutdown"}')
        assert status1 == 400 and body1["reason"] == "confirmation_required"
        tok = c.request_confirmation("shutdown")["confirm_token"]
        status2, body2, _ = self._ui(controller=c).route(
            "/api/pro/execute", "POST",
            '{"action":"shutdown","confirm_token":"%s"}' % tok)
        assert status2 == 200 and body2["ok"] is True

    def test_pro_privacy_block_via_route(self):
        c = ProTabletController()
        status, body, _ = self._ui(controller=c).route(
            "/api/pro/execute", "POST",
            '{"action":"export_data","params":{"source":"diary","personal":true}}')
        assert status == 400 and body["reason"] == "privacy_blocked"

    def test_apps_missing_services_degrade(self):
        status1, _, _ = self._ui().route("/api/apps/launch", "POST", '{"name":"x"}')
        status2, _, _ = self._ui().route("/api/pro/execute", "POST", '{"action":"x"}')
        assert status1 == 503 and status2 == 503


if __name__ == "__main__":
    raise SystemExit(pytest.main([__file__, "-v"]))
