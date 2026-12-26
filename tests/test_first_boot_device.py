"""LiveFlow v6 - First-Boot-Geraet Smoke-Tests (Arbeitsauftrag 05:27).

Covers:
  1. Frisch-gekauft-Isolation: prepare_fresh_runtime clone-based, force
     first_boot_completed='0' (reset=True really resets), originals
     under storage/ never mutated (quick_check + hash compare).
  2. Real First-Boot flow (setup/first_boot.py over the live schema):
     every step accepted via HTTP; language drives RTL/LTR; theme +
     blind mode persist; finish writes user_profile + system_meta.
  3. Real Gemma LLM (core/llm_gemma.py with llama-server over the
     downloaded Q4_K_M GGUF): available() true, DE/EN replies real and
     thinking is stripped (no reasoning leak into replies).
  4. After finish: the normal kiosk works (mushaf reachable when the
     gate is armed, all module APIs 200).
  5. Python 3.9+-safe stdlib only (urllib, no external deps in tests).

Rules: no network beyond 127.0.0.1 (loopback only); the suite launches
the llama-server for the LLM test only when its binary + GGUF exist
(tests skip honest instead of faking).
"""

from __future__ import annotations

import json
import sqlite3
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[1]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

import tools.first_boot_device as fbd        # noqa: E402
from setup.first_boot import is_first_boot   # noqa: E402
from modules import i18n                     # noqa: E402

STORAGE = REPO_ROOT / "storage"
LIVEFLOW_DB = STORAGE / "liveflow.db"

pytestmark = pytest.mark.skipif(
    not LIVEFLOW_DB.exists(), reason="storage/liveflow.db not built")


# --------------------------------------------------------------------------
# helpers
# --------------------------------------------------------------------------
def _clone(tmp_path: Path) -> dict:
    """Isolated fresh runtime inside tmp_path (never the repo default)."""
    return fbd.prepare_fresh_runtime(runtime_dir=tmp_path / "rt",
                                     reset=True)


class Harness:
    """Fresh first-boot device on 127.0.0.1:<free> with its own runtime."""

    def __init__(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        self.runtime = tmp_path / "rt"
        self.monkeypatch = monkeypatch
        monkeypatch.setattr(fbd, "STORAGE", STORAGE)
        monkeypatch.setattr(fbd, "RUNTIME", self.runtime)
        monkeypatch.setattr(fbd, "_laptop_temp", lambda: 55.0)
        self.paths = fbd.prepare_fresh_runtime(runtime_dir=self.runtime,
                                               reset=True)
        (self.gemma, self.ui, self.wizard, self.gate,
         self.voice) = fbd.compose(self.paths, self.runtime)
        self.fb_ctx = {
            "ui": self.ui, "wizard": self.wizard, "gemma": self.gemma,
            "voice": self.voice, "gate": self.gate,
            "emergency_card": self.ui.services["emergency_card"],
            "goal_store": self.ui.services["emergency_trigger"].store,
            "first_boot_flag": lambda: self._flag(),
        }
        import threading
        from http.server import ThreadingHTTPServer
        self.server = ThreadingHTTPServer(("127.0.0.1", 0),
                                          fbd.make_outer_handler(self.fb_ctx))
        self.server.daemon_threads = True
        self.port = self.server.server_address[1]
        self.base = f"http://127.0.0.1:{self.port}"
        self.thread = threading.Thread(target=self.server.serve_forever,
                                       daemon=True)
        self.thread.start()

    def _flag(self) -> bool:
        conn = sqlite3.connect(f"file:{self.paths['liveflow']}?mode=ro",
                               uri=True)
        try:
            return is_first_boot(conn)
        finally:
            conn.close()

    def get(self, path: str):
        try:
            with urllib.request.urlopen(self.base + path, timeout=30) as r:
                return r.status, json.loads(r.read().decode("utf-8"))
        except urllib.error.HTTPError as exc:
            try:
                return exc.code, json.loads(exc.read().decode("utf-8"))
            except (ValueError, TypeError):
                return exc.code, {}

    def post(self, path: str, body: dict):
        req = urllib.request.Request(
            self.base + path, data=json.dumps(body, ensure_ascii=False)
            .encode("utf-8"), headers={"Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                return r.status, json.loads(r.read().decode("utf-8"))
        except urllib.error.HTTPError as exc:
            try:
                return exc.code, json.loads(exc.read().decode("utf-8"))
            except (ValueError, TypeError):
                return exc.code, {}

    def stop(self) -> None:
        try:
            self.server.shutdown()
            self.server.server_close()
        finally:
            self.gemma.stop()


@pytest.fixture()
def engine(tmp_path, monkeypatch):
    h = Harness(tmp_path, monkeypatch)
    try:
        yield h
    finally:
        h.stop()


@pytest.fixture(scope="module")
def originals_untouched_guard():
    import hashlib
    def _hash(p):
        digest = hashlib.sha256()
        with open(p, "rb") as fh:
            for chunk in iter(lambda: fh.read(1 << 20), b""):
                digest.update(chunk)
        return digest.hexdigest()
    dbs = [LIVEFLOW_DB, STORAGE / "recipes.db", STORAGE / "sacred_islam.db",
           STORAGE / "kids_learn.db"]
    before = {str(p): (_hash(p) if p.exists() else None) for p in dbs}
    yield before
    after = {str(p): (_hash(p) if p.exists() else None) for p in dbs}
    assert before == after, "storage originals changed!!"


# ==========================================================================
# 1. frisch-gekauft-Isolation
# ==========================================================================
class TestFreshState:
    def test_reset_forces_first_boot(self, tmp_path):
        paths = fbd.prepare_fresh_runtime(
            runtime_dir=tmp_path / "rt1", reset=True)
        assert fbd._first_boot_flag(paths["liveflow"]) is True
        # completing setup flips the flag; a NEW reset brings it back
        conn = sqlite3.connect(str(paths["liveflow"]))
        conn.execute("UPDATE system_meta SET value='1', updated_at='z' "
                     "WHERE key='first_boot_completed'")
        conn.commit()
        conn.close()
        assert fbd._first_boot_flag(paths["liveflow"]) is False
        paths2 = fbd.prepare_fresh_runtime(
            runtime_dir=tmp_path / "rt1", reset=True)
        assert fbd._first_boot_flag(paths2["liveflow"]) is True

    def test_originals_never_mutated(self, engine,
                                     originals_untouched_guard):
        # drive a whole wizard (writes go into the RUNTIME copies only)
        for path, body in (("/api/boot/language", {"lang": "de"}),
                           ("/api/boot/finish", {})):
            engine.post(path, body)
        conn = sqlite3.connect(f"file:{LIVEFLOW_DB}?mode=ro", uri=True)
        try:
            row = conn.execute(
                "SELECT religion_mode FROM user_profile WHERE id=1"
            ).fetchone()
            assert row is not None and row[0] == "none"
        finally:
            conn.close()


# ==========================================================================
# 2. real wizard flow over HTTP
# ==========================================================================
class TestWizardFlow:
    FULL = (
        ("/api/boot/language", {"lang": "ar"}),
        ("/api/boot/theme", {"theme": "dark", "font_scale": "large"}),
        ("/api/boot/blind", {"enabled": False}),
        ("/api/boot/profile", {"display_name": "Ahmet",
                               "timezone": "Europe/Berlin"}),
        ("/api/boot/religion", {"mode": "islam"}),
        ("/api/boot/emergency", {"blood_group": "A+",
                                 "allergies": ["Pollen"]}),
        ("/api/boot/network", {"wlan": False}),
    )

    def test_state_starts_at_language(self, engine):
        status, state = engine.get("/api/boot/state")
        assert status == 200
        assert state["step"] == "language"
        assert state["first_boot_flag"] is True
        assert state["dir"] == "ltr"
        assert len(state["languages"]) == 40

    def test_all_steps_advance_and_rtl(self, engine):
        for path, body in self.FULL:
            status, res = engine.post(path, body)
            assert status == 200, path
        # after the arabic choice: dir flips to RTL for ALL later steps
        status, state = engine.get("/api/boot/state")
        assert state["dir"] == "rtl"
        assert state["step"] == "finish"

    def test_language_validation_400(self, engine):
        status, _ = engine.post("/api/boot/language", {"lang": "klingon"})
        assert status == 400

    def test_theme_validation_400(self, engine):
        status, _ = engine.post("/api/boot/theme", {"theme": "neon"})
        assert status == 400

    def test_religion_validation_400(self, engine):
        status, _ = engine.post("/api/boot/religion", {"mode": "sith"})
        assert status == 400

    def test_finish_persists_profile_and_gate(self, engine):
        for path, body in self.FULL:
            engine.post(path, body)
        status, fin = engine.post("/api/boot/finish", {})
        assert status == 200 and fin["ok"] is True
        assert fin["first_boot_completed"] is True
        # runtime copy: user row + flag
        conn = sqlite3.connect(str(engine.paths["liveflow"]))
        try:
            row = conn.execute(
                "SELECT display_name, primary_lang, religion_mode "
                "FROM user_profile WHERE id=1").fetchone()
            assert row == ("Ahmet", "ar", "islam")
            flag = conn.execute(
                "SELECT value FROM system_meta WHERE "
                "key='first_boot_completed'").fetchone()
            assert flag[0] == "1"
        finally:
            conn.close()
        # the afasy setup gate is now armed on the RUNTIME copy
        assert engine.gate.islam_enabled() is True

    def test_finish_409_when_already_done(self, engine):
        engine.post("/api/boot/finish", {})
        status, res = engine.post("/api/boot/finish", {})
        assert status == 409
        assert res["reason"] == "already_configured"

    def test_emergency_goal_persists_in_runtime_emergency_db(self, engine):
        status, res = engine.post("/api/boot/emergency/goal",
                                  {"kind": "contact",
                                   "label": "Mama"})
        assert status == 200
        conn = sqlite3.connect(str(engine.paths["emergency"]))
        try:
            row = conn.execute(
                "SELECT kind, label, confirmed FROM emergency_goal "
                "WHERE id=1").fetchone()
            assert row == ("contact", "Mama", 1)
        finally:
            conn.close()


# ==========================================================================
# 3. real Gemma LLM
# ==========================================================================
class TestRealGemma:
    @pytest.fixture(scope="class")
    def brain(self):
        from core.llm_gemma import GemmaBrain
        b = GemmaBrain()
        if not b.available():
            pytest.skip("llama-server/GGUF not present (honest skip)")
        if not b.start():
            pytest.skip("llama-server could not be started (honest skip)")
        yield b
        b.stop()

    def test_binary_and_model_are_real(self, brain):
        assert brain.server_exe is not None \
            and brain.server_exe.exists()
        assert brain.model_file is not None
        assert brain.model_file.stat().st_size > 2_000_000_000   # ~2.9 GB

    def test_nctx_budget_contract(self, brain):
        assert brain.config.ctx == 2048          # n_ctx 2048 contract
        assert brain.config.threads == 3         # CM5 thread budget
        assert brain.config.temperature <= 0.6   # no-thinking defaults

    def test_thinking_stripped(self):
        from core.llm_gemma import GemmaBrain
        assert GemmaBrain._strip_thinking(
            "Thinking Process:\n1. x\nHallo!") == "Hallo!"
        assert GemmaBrain._strip_thinking("Nur Antwort.") == "Nur Antwort."

    def test_real_chat_german(self, brain):
        reply = brain.chat("Antworte mit genau: TESTBESTAETIGUNG",
                           lang="de")
        assert reply and "TESTBESTAETIGUNG" in reply

    def test_real_chat_english(self, brain):
        reply = brain.chat("Reply with exactly the word: OKECHO",
                           lang="en")
        assert reply and "OKECHO" in reply

    def test_boot_chat_route_uses_real_brain(self, engine, brain):
        req = urllib.request.Request(
            engine.base + "/api/boot/chat",
            data=json.dumps({"text": "Antworte mit: ROUTEOKE",
                             "lang": "de"}).encode("utf-8"),
            headers={"Content-Type": "application/json"})
        # CPU inference on a 2.9 GB model can take a few minutes; the
        # timeout must exceed the server's own 240 s generation budget.
        with urllib.request.urlopen(req, timeout=300) as r:
            res = json.loads(r.read().decode("utf-8"))
        assert res.get("reply") and "ROUTE OKE".replace(" ", "") \
            in res["reply"].replace(" ", "")

    def test_boot_chat_503_when_no_brain(self, engine, monkeypatch):
        monkeypatch.setattr(engine.gemma, "available", lambda: False)
        status, res = engine.post("/api/boot/chat", {"text": "hi"})
        assert status == 503


# ==========================================================================
# 4. normal kiosk after setup
# ==========================================================================
class TestKioskAfterSetup:
    def test_all_module_apis_200(self, engine):
        for path, body in TestWizardFlow.FULL:
            engine.post(path, body)
        engine.post("/api/boot/finish", {})
        for api in ("/api/theme", "/api/diagnostics", "/api/afasy",
                    "/api/lists?list_type=shopping", "/api/volume",
                    "/api/calendar/today", "/api/diary/recent",
                    "/api/briefing", "/api/scribe",
                    "/api/health/senior50",
                    "/api/kids/word?lang=de&category=animals"):
            status, _ = engine.get(api)
            assert status == 200, api

    def test_mushaf_unlocked_when_islam_chosen(self, engine):
        for path, body in TestWizardFlow.FULL:
            engine.post(path, body)
        engine.post("/api/boot/finish", {})
        status, page = engine.get("/api/mushaf/page/1")
        assert status == 200 and page["text_dir"] == "rtl"
        status, afasy = engine.get("/api/afasy/status?surah=112")
        assert status == 200 and afasy["gated"] is False

    def test_mushaf_locked_when_none_chosen(self, engine):
        engine.post("/api/boot/language", {"lang": "de"})
        engine.post("/api/boot/theme", {"theme": "light"})
        engine.post("/api/boot/profile", {"display_name": "N"})
        engine.post("/api/boot/religion", {"mode": "none"})
        engine.post("/api/boot/blind", {"enabled": False})
        engine.post("/api/boot/emergency", {})
        engine.post("/api/boot/network", {"wlan": False})
        engine.post("/api/boot/finish", {})
        status, afasy = engine.get("/api/afasy/status?surah=112")
        assert status == 200 and afasy["gated"] is True

    def test_kiosk_shell_renders(self, engine):
        # first boot => the real wizard page is delivered on "/"
        with urllib.request.urlopen(engine.base + "/", timeout=30) as r:
            html = r.read().decode("utf-8")
            assert "<!DOCTYPE html" in html
            assert 'id="w-language"' in html
        # after finish => the genuine kiosk shell (mic pill + home grid)
        for path, body in TestWizardFlow.FULL:
            engine.post(path, body)
        engine.post("/api/boot/finish", {})
        with urllib.request.urlopen(engine.base + "/", timeout=30) as r:
            html = r.read().decode("utf-8")
            assert "<!DOCTYPE html" in html
            assert 'id="mic-pill"' in html
            assert 'id="home-screen"' in html


# ==========================================================================
# 4b. echtes OS-Home: tiles + module panels + wizard TTS-Brücke
# ==========================================================================
class TestKioskHome:
    def _finish_setup(self, engine):
        for path, body in TestWizardFlow.FULL:
            engine.post(path, body)
        engine.post("/api/boot/finish", {})

    def _get_html(self, engine, path):
        with urllib.request.urlopen(engine.base + path, timeout=30) as r:
            return r.read().decode("utf-8")

    def test_home_grid_all_tiles(self, engine):
        self._finish_setup(engine)
        html = self._get_html(engine, "/")
        # FULL uses lang=ar -> the real profile-lang hook flips the shell
        assert 'dir="rtl"' in html
        for marker in ("home-grid", "home-tile", "المصحف", "الوصفات",
                       "اليوميات", "الطوارئ", 'data-action="open-module"'):
            assert marker in html, marker

    def test_language_switches_tile_labels(self, engine):
        engine.post("/api/boot/language", {"lang": "ar"})
        engine.post("/api/boot/theme", {"theme": "dark"})
        engine.post("/api/boot/blind", {"enabled": False})
        engine.post("/api/boot/profile", {"display_name": "ع"})
        engine.post("/api/boot/religion", {"mode": "islam"})
        engine.post("/api/boot/emergency", {})
        engine.post("/api/boot/network", {"wlan": False})
        engine.post("/api/boot/finish", {})
        html = self._get_html(engine, "/")
        assert 'dir="rtl"' in html          # RTL layout at the real OS home
        assert "المصحف" in html             # module.mushaf in arabic
        assert "الوصفات" in html            # module.recipes in arabic

    def test_module_panel_fetches_real_api(self, engine):
        self._finish_setup(engine)
        html = self._get_html(engine, "/module/briefing")
        assert 'id="module-panel"' in html
        assert 'data-view="briefing"' in html
        assert "/api/briefing" in html

    def test_module_panel_unknown_falls_back_to_grid(self, engine):
        self._finish_setup(engine)
        html = self._get_html(engine, "/module/does_not_exist")
        assert "home-grid" in html and 'id="module-panel"' not in html

    def test_wizard_page_delivered_before_finish(self, engine):
        # fresh engine fixture: first-boot state -> wizard not the kiosk
        html = self._get_html(engine, "/")
        assert 'id="w-language"' in html
        assert 'id="home-screen"' not in html

    def test_tts_bridge_route(self, engine):
        self._finish_setup(engine)
        req = urllib.request.Request(
            engine.base + "/api/boot/tts",
            data=json.dumps({"text": "Beispieltext", "lang": "de"})
            .encode("utf-8"), headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=30) as r:
            res = json.loads(r.read().decode("utf-8"))
        assert res.get("ok") is True and "spoken_by_piper" in res

    def test_tts_bridge_validation_400(self, engine):
        self._finish_setup(engine)
        req = urllib.request.Request(
            engine.base + "/api/boot/tts",
            data=json.dumps({"lang": "de"}).encode("utf-8"),
            headers={"Content-Type": "application/json"})
        try:
            urllib.request.urlopen(req, timeout=30)
            status = 200
        except urllib.error.HTTPError as exc:
            status = exc.code
        assert status == 400


# ==========================================================================
# 5. i18n parity for new keys (40-Sprachen-Regel)
# ==========================================================================
class TestSetupI18nKeys:
    KEYS = ("setup.title", "setup.choose_lang", "setup.choose_theme",
            "setup.blind_question", "setup.profile_prompt",
            "setup.religion_prompt", "setup.emergency_prompt",
            "setup.network_prompt", "setup.finish_prompt",
            "setup.finish_done", "offline.normal_hint")

    @pytest.mark.parametrize("key", KEYS)
    def test_key_resolves_core7_not_keyecho(self, key):
        for lang in ("de", "en", "en-GB", "ar", "fr", "es", "tr"):
            val = i18n.t(key, lang)
            assert val != key, (key, lang)
            assert val.strip(), (key, lang)

    @pytest.mark.parametrize("key", KEYS)
    def test_key_all_40_fallback(self, key):
        for lang in i18n.LANG_40:
            assert i18n.t(key, lang).strip()

    def test_rtl_flag_for_ar(self):
        assert i18n.is_rtl("ar") and not i18n.is_rtl("de")


# ==========================================================================
# 6. windows-compat / utf8
# ==========================================================================
class TestWindowsContract:
    def test_pythonutf8_preflight(self):
        import os
        assert os.environ.get("PYTHONUTF8") == "1" or \
            sys.getdefaultencoding().casefold() == "utf-8"
