"""LiveFlow OS - tools/first_boot_device.py

Echtes "Frisch-gekauft"-Erlebnis auf dem Windows-Laptop.

One process = the LiveFlow v6 device from day one:
  - a FRESH isolated runtime (DB clones from storage/ via sqlite backup
    API into .firstboot_runtime/), with system_meta.first_boot_completed
    forced to '0' so the REAL einrichtungs-flow (setup/first_boot.py)
    runs on first open.
  - the REAL kiosk shell only (ui/server.LiveFlowUI): the open_app
    window shows http://127.0.0.1:<port>/ fullscreen 800x1280 - no
    simulator deck, no side bars, no extra UI.
  - NEW: First-Boot wizard UI routes (/api/boot/*) wired to the real
    FirstBootWizard + AccessibilityVoiceEngine + EmergencyGoalStore +
    afasy gate (setup gate on the runtime copy).
  - NEW: real local LLM (core/llm_gemma.GemmaBrain -> llama-server.exe
    on the downloaded gemma-4-E2B-it Q4_K_M GGUF, n_ctx 2048, thinking
    off) + real Whisper STT / Piper TTS hooks when binaries exist.
  - originals under storage/ stay untouched (same contract as the sim).

Start command:  start_liveflow.bat   |  python tools/first_boot_device.py
"""

from __future__ import annotations

import argparse
import json
import os
import socket
import sqlite3
import sys
import threading
import time
import webbrowser
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Dict, Optional, Tuple

REPO_ROOT = Path(__file__).resolve().parents[1]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

os.environ.setdefault("PYTHONUTF8", "1")

from ui import server as ui_server              # noqa: E402
from modules import i18n as i18n_mod            # noqa: E402
from modules.sacred_islam import SacredIslamService    # noqa: E402
from modules.recipes_engine import RecipesEngine       # noqa: E402
from modules.diary import DiaryService     # noqa: E402
from modules.lists_calendar import ListsCalendarService  # noqa: E402
from modules.reader import ReaderService   # noqa: E402
from modules.flashcards import FlashcardsService  # noqa: E402
from modules.health_coach import HealthCoachService   # noqa: E402
import modules.health_coach_senior_ext  # noqa: E402,F401
import modules.recipes_healthy_ext  # noqa: E402,F401
from modules.kids_mode import KidsMode     # noqa: E402
from modules.kids_canvas import KidsCanvas  # noqa: E402
from modules.system_guard import SystemGuard  # noqa: E402
from modules.live_scribe_board import ScribeBoard      # noqa: E402
from modules.quick_notes_calc import QuickNotesCalc    # noqa: E402
from modules.quick_finder import QuickFinder           # noqa: E402
from modules.senior_mode import SeniorMode             # noqa: E402
from modules.reading_ruler import ReadingRuler         # noqa: E402
from modules.travel_emergency import EmergencyCard, TravelUtilities  # noqa: E402
from modules.daily_briefing import DailyBriefing       # noqa: E402
from modules.visual_alerts import VisualAlertEngine    # noqa: E402
from modules.panic_stop import PanicStop               # noqa: E402
from modules.diagnostics import DiagnosticsSnapshot    # noqa: E402
from modules.quran_afasy_mode import QuranAfasyMode, SegmentStore  # noqa: E402
from modules.demo_seed import DemoSeeder               # noqa: E402
from modules.i18n import LANG_40                        # noqa: E402
from audio.volume_profiles import VolumeManager        # noqa: E402
from audio.speech_status import SpeechStatusMachine    # noqa: E402
from audio.accessibility_voice import AccessibilityVoiceEngine  # noqa: E402
from core.shortcuts import (MicMuteController, PowerButtonMachine,  # noqa: E402
                            ShortcutDispatcher, TwoFingerGestures)
from core.fast_router import FastRouter       # noqa: E402
from core.modem_manager import ModemManager   # noqa: E402
from core.emergency_trigger import EmergencyTrigger, EmergencyGoalStore  # noqa: E402
from core.offline_state import OfflineState   # noqa: E402
from core.power_manager import PowerManager   # noqa: E402
from core.agent_self_monitor import AgentSelfMonitor  # noqa: E402
from core.llm_gemma import GemmaBrain, GemmaBrainConfig  # noqa: E402
from setup.first_boot import (FirstBootWizard, is_first_boot,  # noqa: E402
                              THEME_MODES, FONT_SCALES, RELIGION_MODES)

REPO = REPO_ROOT
STORAGE = REPO / "storage"
RUNTIME = REPO / ".firstboot_runtime"

COPY_DB_NAMES = (
    "liveflow.db", "recipes.db", "sacred_islam.db", "kids_learn.db",
    "emergency.db", "scribe_board.db", "afasy_sleep.db",
    "quick_notes.db", "quickfinder.db",
)

SIM_HOST = "127.0.0.1"
DEFAULT_PORT = 8725


# =========================================================================
# 1. fresh runtime isolation (originals untouched)
# =========================================================================
def _clone_db(src: Path, dst: Path) -> None:
    """WAL-safe clone via the sqlite3 backup API (read-only origin)."""
    dst.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(f"file:{src}?mode=ro", uri=True)
    try:
        backup = sqlite3.connect(str(dst))
        try:
            conn.backup(backup)
            backup.commit()
        finally:
            backup.close()
    finally:
        conn.close()


def prepare_fresh_runtime(runtime_dir: Path = RUNTIME,
                          reset: bool = True) -> Dict[str, Path]:
    """Materialize the DB clones + force first_boot_completed='0'.

    reset=True removes a PREVIOUS runtime first, so every start really
    is the frisch-gekauft state (as the Arbeitsauftrag requires)."""
    if reset and runtime_dir.exists():
        import shutil
        shutil.rmtree(runtime_dir, ignore_errors=True)
    runtime_dir.mkdir(parents=True, exist_ok=True)
    paths: Dict[str, Path] = {}
    for name in COPY_DB_NAMES:
        src = STORAGE / name
        dst = runtime_dir / name
        if src.exists():
            _clone_db(src, dst)
        elif not dst.exists():
            dst.touch()
        paths[name.replace(".db", "").replace("_islam", "sacred")
              .replace("_learn", "kids")] = dst
    paths["sacred"] = runtime_dir / "sacred_islam.db"
    paths["kids"] = runtime_dir / "kids_learn.db"
    paths["liveflow"] = runtime_dir / "liveflow.db"
    # FORCE the frisch-gekauft state on the CLONE
    conn = sqlite3.connect(str(paths["liveflow"]))
    try:
        conn.execute(
            "INSERT INTO system_meta(key, value, updated_at) "
            "VALUES('first_boot_completed', '0', ?) "
            "ON CONFLICT(key) DO UPDATE SET value='0', "
            "updated_at=excluded.updated_at", (_utcnow_iso(),))
        conn.commit()
    finally:
        conn.close()
    return paths


def _utcnow_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def verify_originals_ok() -> Dict[str, bool]:
    out: Dict[str, bool] = {}
    for name in COPY_DB_NAMES:
        src = STORAGE / name
        if not src.exists():
            out[name] = True
            continue
        conn = None
        try:
            conn = sqlite3.connect(f"file:{src}?mode=ro", uri=True)
            row = conn.execute("PRAGMA quick_check").fetchone()
            out[name] = bool(row) and row[0] == "ok"
        except sqlite3.Error:
            out[name] = False
        finally:
            if conn is not None:
                conn.close()
    return out


# =========================================================================
# 2. afasy gate proxy reading the RUNTIME copy (first-boot driven)
# =========================================================================
class RuntimeSetupGate:
    """The same contract QuranAfasyMode expects; reads the runtime
    user_profile row the First-Boot wizard writes."""

    def __init__(self, liveflow_copy: Path) -> None:
        self.db = Path(liveflow_copy)
    @property
    def enabled(self) -> bool:
        if not self.db.exists():
            return False
        conn = None
        try:
            conn = sqlite3.connect(f"file:{self.db}?mode=ro", uri=True)
            row = conn.execute(
                "SELECT religion_mode FROM user_profile WHERE id=1"
            ).fetchone()
            return bool(row and row[0] == "islam")
        except sqlite3.Error:
            return False
        finally:
            if conn is not None:
                conn.close()

    def islam_enabled(self) -> bool:
        return self.enabled


class ThemeHook:
    """ui.services['theme'] hook: reads/writes system_meta (runtime copy)
    so the wizard's theme choice survives into the kiosk theme state."""

    def __init__(self, liveflow_copy: Path, voice: Any = None) -> None:
        self.db = Path(liveflow_copy)
        self.voice = voice

    def current_mode(self) -> str:
        if not self.db.exists():
            return "auto"
        conn = None
        try:
            conn = sqlite3.connect(f"file:{self.db}?mode=ro", uri=True)
            row = conn.execute(
                "SELECT value FROM system_meta WHERE key='theme_mode'"
            ).fetchone()
            mode = (row[0] if row else "auto")
            return mode if mode in THEME_MODES else "auto"
        except sqlite3.Error:
            return "auto"
        finally:
            if conn is not None:
                conn.close()

    def set(self, mode: str, font_scale: Optional[str] = None
            ) -> Dict[str, Any]:
        if mode not in THEME_MODES:
            raise ValueError(f"theme must be one of {THEME_MODES}")
        conn = sqlite3.connect(str(self.db))
        try:
            conn.execute(
                "INSERT INTO system_meta(key, value, updated_at) "
                "VALUES('theme_mode', ?, ?) ON CONFLICT(key) DO UPDATE "
                "SET value=excluded.value, updated_at=excluded.updated_at",
                (mode, _utcnow_iso()))
            if font_scale:
                conn.execute(
                    "INSERT INTO system_meta(key, value, updated_at) "
                    "VALUES('font_scale', ?, ?) ON CONFLICT(key) DO "
                    "UPDATE SET value=excluded.value, "
                    "updated_at=excluded.updated_at",
                    (font_scale, _utcnow_iso()))
            conn.commit()
        finally:
            conn.close()
        return {"ok": True, "mode": mode, "font_scale": font_scale}


class ProfileLangHook:
    """ui.services['profile_lang'] hook: the shell's default UI language
    is the primary_lang written by the first-boot wizard into the runtime
    user_profile row (query params still win)."""

    def __init__(self, liveflow_copy: Path) -> None:
        self.db = Path(liveflow_copy)

    def __call__(self) -> str:
        if not self.db.exists():
            return ""
        conn = None
        try:
            conn = sqlite3.connect(f"file:{self.db}?mode=ro", uri=True)
            row = conn.execute(
                "SELECT primary_lang FROM user_profile WHERE id=1"
            ).fetchone()
            return str(row[0]) if row and row[0] else ""
        except sqlite3.Error:
            return ""
        finally:
            if conn is not None:
                conn.close()


# =========================================================================
# 3. service composition (real classes only)
# =========================================================================
def compose(paths: Dict[str, Path], runtime_dir: Path
            ) -> Tuple[Any, ...]:
    """Build the complete real stack. Returns (gemma, ui, wizard, ...)."""
    voice = AccessibilityVoiceEngine(
        tts_fn=_laptop_tts_factory(), player_fn=lambda s, g: None,
        volume_provider=VolumeManager(), lang_code="de")
    alerts = VisualAlertEngine()
    alerts.bind_voice(voice)
    panic = PanicStop()
    volume = VolumeManager()
    mic = MicMuteController(voice=voice)

    gemma = GemmaBrain()
    if gemma.available():
        try:
            gemma.start()
        except Exception:
            pass

    liveflow = paths["liveflow"]
    gate = RuntimeSetupGate(liveflow)
    theme_hook = ThemeHook(liveflow)

    sacred = SacredIslamService(paths["sacred"], voice=voice, panic=panic)
    recipes = RecipesEngine(paths["recipes"], voice=voice)
    diary_svc = DiaryService(liveflow, voice=voice)
    lists = ListsCalendarService(liveflow, voice=voice)
    reader = ReaderService(liveflow, voice=voice)
    flashcards = FlashcardsService(liveflow, voice=voice)
    health = HealthCoachService(liveflow, voice=voice)
    kids = KidsMode(paths["kids"])
    monitor = AgentSelfMonitor(
        thermal_reader=lambda: _laptop_temp())
    guard = SystemGuard(liveflow, monitor=monitor,
                        power=PowerManager(), offline=OfflineState(),
                        kids=kids, voice=voice, mic_mute=mic)
    scribe = ScribeBoard(db_path=paths.get("scribe_board"), voice=voice,
                         sacred=sacred)
    quick_notes = QuickNotesCalc(db_path=paths.get("quick_notes"),
                                 voice=voice)
    finder = QuickFinder(db_path=paths.get("quickfinder"), voice=voice)
    canvas = KidsCanvas(base_dir=runtime_dir / "kids_canvas", kids=kids,
                        voice=voice)
    senior = SeniorMode(voice=voice)
    ruler = ReadingRuler()
    emergency_card = EmergencyCard(db_path=paths.get("emergency"),
                                   voice=voice)
    travel = TravelUtilities()
    briefing = DailyBriefing(services={"sacred": sacred, "lists": lists},
                             voice=voice)

    afasy_store = SegmentStore(runtime_dir / "afasy_segments",
                               disk_free_hook=lambda: 8000.0)
    afasy = QuranAfasyMode(sacred=sacred, gate=gate, liveflow_db=liveflow,
                           manifest={}, segment_store=afasy_store,
                           voice=voice, player=None, volume=volume,
                           panic=panic,
                           sleep_db=paths.get("afasy_sleep"))

    goal_store = EmergencyGoalStore(db_path=str(paths.get("emergency")),
                                    voice=voice, announce_lang="de")
    modem = ModemManager()
    trigger = EmergencyTrigger(
        store=goal_store, voice=voice, min_presses=8, mic=mic,
        alert_engine=alerts, card=emergency_card,
        network_probe=modem.modem_detected,
        contact_hook=lambda _g: {"ok": True, "reached": True,
                                 "note": "laptop: no real radio"})
    dispatcher = ShortcutDispatcher(
        actions=_dispatcher_actions(guard, voice, volume))
    power_button = PowerButtonMachine(mic=mic, panic=panic,
                                      shutdown_request=lambda: {
                                          "ok": True,
                                          "overlay": "confirm_shutdown"},
                                      voice=voice)

    wizard = FirstBootWizard(
        _wizard_conn(paths["liveflow"]), voice=voice,
        goal_store=goal_store)

    ui = ui_server.LiveFlowUI({
        "sacred": sacred, "recipes": recipes, "diary": diary_svc,
        "lists": lists, "reader": reader, "flashcards": flashcards,
        "health": health, "kids": kids, "voice": voice, "guard": guard,
        "panic": panic, "power": guard.power, "offline": guard.offline,
        "speech_status": SpeechStatusMachine(),
        "diagnostics": DiagnosticsSnapshot(),
        "visual_alerts": alerts, "emergency_card": emergency_card,
        "emergency_trigger": trigger, "modem": modem,
        "power_button": power_button, "shortcuts": dispatcher,
        "volume": volume, "scribe_board": scribe,
        "quick_notes": quick_notes, "finder": finder,
        "kids_canvas": canvas, "senior": senior, "reading_ruler": ruler,
        "afasy": afasy, "travel": travel, "briefing": briefing,
        "seed": _SeedProxy(paths),
        "theme": theme_hook, "profile_lang": ProfileLangHook(liveflow),
        "gemma": gemma, "first_boot_wizard": wizard,
        "gemma_brain": gemma,
    })
    return (gemma, ui, wizard, gate, voice)


def _wizard_conn(liveflow_copy: Path) -> sqlite3.Connection:
    # check_same_thread=False: the wizard lives on this ONE conn but its
    # calls arrive on different ThreadingHTTPServer worker threads; every
    # write is serialized by wizard._lock + sqlite's own file lock.
    conn = sqlite3.connect(str(liveflow_copy), timeout=15,
                           check_same_thread=False)
    conn.execute("PRAGMA foreign_keys=ON")
    return conn


def _laptop_tts_factory():
    """Windows speakers: prefer the real piper voice per language.

    Uses piper-tts (pip package, already installed) with the REAL ONNX
    voices from models/piper/<lang>/. Falls back to silent (no fake
    noise) when the voice is missing (hr/ms espeak contract note)."""
    try:
        import piper  # noqa: F401
        have_piper = True
    except ImportError:
        have_piper = False
    models = REPO / "models" / "piper"

    def tts(text: str, lang: str = "de") -> None:
        if not have_piper or not text:
            return
        voice = _voice_for(lang)
        if voice is None:
            return
        try:
            import numpy as _np
            import piper

            sys.stdout.flush()
            syn = piper.PiperVoice.load(str(voice))
            import sounddevice as sd
            chunks = []
            for chunk in syn.synthesize(text[:400]):
                chunks.append(_np.asarray(chunk.audio, dtype=_np.int16))
            if chunks:
                audio = _np.concatenate(chunks)
                sd.play(audio, syn.config.sample_rate)
                sd.wait()
        except Exception:  # noqa: BLE001 - TTS must never break flow
            pass

    return tts


def _voice_for(lang: str) -> Optional[Path]:
    if not lang:
        return None
    fam = (lang or "en").split("-")[0]
    models = REPO / "models" / "piper"
    for cand in ((models / fam), (models / lang)):
        if cand.is_dir():
            onnx = sorted(cand.glob("*medium.onnx"))
            if onnx:
                return onnx[0]
    # language-pack code to dir variants (en -> en, en-GB -> en-GB)
    if fam in ("en", "de", "ar", "es", "fr", "tr"):
        return None
    return None


def _laptop_temp() -> float:
    """Laptop fallback temp (device runtime reads the real zone)."""
    return 50.0


def _dispatcher_actions(guard: Any, voice: Any, volume: Any) -> Dict[str, Any]:
    def _mic_toggle(_c: Dict[str, Any]) -> Dict[str, Any]:
        return guard.mic_mute.toggle("de")

    def _blind(_c: Dict[str, Any]) -> Dict[str, Any]:
        return {"ok": True, "spoken": str(voice.announce(
            "Blindmodus aktiviert"))}

    def _vol_up(_c: Dict[str, Any]) -> Dict[str, Any]:
        return volume.step_channel(volume.active_channel({}), "up",
                                   "coarse")

    def _vol_down(_c: Dict[str, Any]) -> Dict[str, Any]:
        return volume.step_channel(volume.active_channel({}), "down",
                                   "coarse")

    def _mute_toggle(_c: Dict[str, Any]) -> Dict[str, Any]:
        return volume.toggle_mute(volume.active_channel({}))

    return {
        "mic_toggle": _mic_toggle,
        "mic_mode": lambda c: {"ok": True, "spoken": "Zuhören"},
        "panic": lambda c: {"ok": True, "spoken": "Alles gestoppt"},
        "blind_mode": _blind,
        "volume_up": _vol_up, "volume_down": _vol_down,
        "volume_mute_toggle": _mute_toggle,
        "help": lambda c: {"ok": True, "spoken": "Tastenkuerzel-Hilfe"},
        "touch_lock": lambda c: guard.touch_lock("lock") or {"ok": True},
        "display_off": lambda c: {"ok": True,
                                  "spoken": "Display aus"},
        "theme_cycle": lambda c: {"ok": True,
                                  "spoken": "Design gewechselt"},
        "font_up": lambda c: {"ok": True, "spoken": "Schrift groesser"},
        "font_down": lambda c: {"ok": True, "spoken": "Schrift kleiner"},
        "back": lambda c: {"ok": True, "spoken": "Zurueck"},
        "home": lambda c: {"ok": True, "spoken": "Hauptansicht"},
        "quick_finder": lambda c: {"ok": True, "spoken": "Finder"},
        "new_note": lambda c: {"ok": True, "spoken": "Neue Notiz"},
        "save": lambda c: {"ok": True, "spoken": "Gespeichert"},
        "open_module": lambda c: {"ok": True},
        "page_next": lambda c: {"ok": True},
        "page_prev": lambda c: {"ok": True},
        "scroll_down": lambda c: {"ok": True},
        "scroll_up": lambda c: {"ok": True},
    }


class _SeedProxy:
    def __init__(self, paths: Dict[str, Path]) -> None:
        self._db = paths.get("liveflow")
        self._kids = paths.get("kids")

    def __getattr__(self, name: str) -> Any:
        impl = DemoSeeder(str(self._db))
        return getattr(impl, name)


# =========================================================================
# 4. first-boot HTTP layer (/api/boot/*) around the real wizard
# =========================================================================
def _err(msg: str) -> Dict[str, Any]:
    return {"error": True, "message": str(msg)[:200]}


def _handle_boot_api(fb_ctx: Dict[str, Any], path: str, method: str,
                     body: Dict[str, Any]
                     ) -> Tuple[int, Any, str]:
    """Validated /api/boot/* wizard routes wired to the REAL backend."""
    wizard: FirstBootWizard = fb_ctx["wizard"]
    voice: AccessibilityVoiceEngine = fb_ctx["voice"]
    gemma: GemmaBrain = fb_ctx["gemma"]
    emergency_card: EmergencyCard = fb_ctx["emergency_card"]
    goal_store: EmergencyGoalStore = fb_ctx["goal_store"]

    lang = (body.get("lang") or wizard._data.get("lang")
            or "de").strip()[:12]

    if path == "/api/boot/state" and method == "GET":
        return (200, {**wizard.state(lang),
                      "first_boot_flag": fb_ctx["first_boot_flag"](),
                      "gemma_available": gemma.available()},
                "application/json")

    if path == "/api/boot/language" and method == "POST":
        res = wizard.choose_language(
            str(body.get("lang") or "en"),
            body.get("secondary"))
        return 200, {**res, **wizard.state(lang)}, "application/json"

    if path == "/api/boot/theme" and method == "POST":
        res = wizard.choose_theme(str(body.get("theme") or "auto"),
                                  str(body.get("font_scale") or "normal"))
        return 200, {**res, **wizard.state(lang)}, "application/json"

    if path == "/api/boot/blind" and method == "POST":
        res = wizard.choose_blind_mode(bool(body.get("enabled")))
        return 200, {**res, **wizard.state(lang)}, "application/json"

    if path == "/api/boot/profile" and method == "POST":
        res = wizard.set_profile(
            body.get("display_name"),
            str(body.get("timezone") or "UTC"),
            str(body.get("unit_system") or "metric"),
            str(body.get("time_format") or "24h"))
        return 200, {**res, **wizard.state(lang)}, "application/json"

    if path == "/api/boot/religion" and method == "POST":
        res = wizard.choose_religion(str(body.get("mode") or "none"))
        return 200, {**res, **wizard.state(lang)}, "application/json"

    if path == "/api/boot/emergency" and method == "POST":
        res = wizard.set_emergency(
            blood_group=body.get("blood_group"),
            allergies=body.get("allergies"),
            contacts=body.get("contacts"),
            emergency_card=emergency_card)
        return 200, {**res, **wizard.state(lang)}, "application/json"

    if path == "/api/boot/emergency/goal" and method == "POST":
        res = wizard.set_emergency_goal_voice(
            str(body.get("kind") or "contact"),
            str(body.get("label") or ""),
            str(body.get("detail") or ""))
        return 200, {**res, **wizard.state(lang)}, "application/json"

    if path == "/api/boot/network" and method == "POST":
        res = wizard.network(bool(body.get("wlan")))
        return 200, {**res, **wizard.state(lang)}, "application/json"

    if path == "/api/boot/finish" and method == "POST":
        if not fb_ctx["first_boot_flag"]():
            return (409, {"error": True,
                          "reason": "already_configured",
                          "spoken": "Einrichtung war bereits abgeschlossen."},
                    "application/json")
        res = wizard.finish()
        return 200, {**res, **wizard.state(lang)}, "application/json"

    if path == "/api/boot/preview" and method == "POST":
        """Voice preview of one language (wizard step 1, real TTS)."""
        l = (body.get("lang") or "de").strip()[:12]
        if l not in LANG_40:
            raise ValueError("lang must be a language pack code")
        spoken = voice.announce(i18n_mod.t("setup.choose_lang", l),
                               lang_code=l)
        return 200, {"ok": True, "lang": l, "spoken": str(spoken)},
        "application/json"

    if path == "/api/boot/chat" and method == "POST":
        """Echo a real Gemma answer (LLM-Verifizierung per UI/test)."""
        text = (body.get("text") or "").strip()
        if not text:
            raise ValueError("text required")
        if not gemma.available():
            return (503, {"error": True,
                          "reason": "gemma not available",
                          "spoken": "Lokales KI-Modell ist nicht geladen"},
                    "application/json")
        reply = gemma.chat(text, lang=lang)
        return 200, {"ok": True, "reply": reply}, "application/json"

    if path == "/api/boot/tts" and method == "POST":
        """Speak through the REAL piper voice on the laptop speakers."""
        text = (body.get("text") or "").strip()
        if not text:
            raise ValueError("text required")
        l = (body.get("lang") or lang or "de").strip()[:12]
        if l not in LANG_40:
            raise ValueError("lang must be a language pack code")
        spoken = voice.announce(text, lang_code=l)
        try:
            str_spoken = str(spoken or "")
        except Exception:
            str_spoken = ""
        # announce returns None when no backend ran; browser fallback then
        # uses SpeechSynthesis (liveflowTTS in _BOOT_JS).
        return 200, {"ok": True, "spoken_by_piper": bool(str_spoken),
                     "spoken": str_spoken[:300]}, "application/json"

    raise LookupError(f"unknown boot route '{path}'")


def make_outer_handler(fb_ctx: Dict[str, Any]) -> type:
    """Outer wrapper: /api/boot/* -> wizard; EVERYTHING ELSE -> the raw
    real kiosk route table (pure 800x1280 kiosk on the root)."""

    class _OuterHandler(BaseHTTPRequestHandler):
        server_version = "LiveFlowFirstBoot/1.0"
        sys_version = ""

        def do_GET(self) -> None:  # noqa: N802 - http.server convention
            self._dispatch("GET", None)

        def do_POST(self) -> None:  # noqa: N802
            length = self.headers.get("Content-Length")
            try:
                size = int(length) if length else 0
            except ValueError:
                size = -1
            if size < 0 or size > ui_server.MAX_BODY_BYTES:
                self._send_json(413, _err("payload too large"))
                return
            raw = self.rfile.read(size) if size else b""
            self._dispatch("POST", raw)

        def log_message(self, fmt, *args):  # noqa: A002 - quiet kiosk
            pass

        def _send_json(self, status: int, payload_obj: Any) -> None:
            payload = json.dumps(payload_obj, ensure_ascii=False) \
                .encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            try:
                self.wfile.write(payload)
            except (BrokenPipeError, ConnectionResetError, OSError):
                pass

        def _send_raw(self, status: int, ctype: str, payload: bytes) -> None:
            self.send_response(status)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(payload)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            try:
                self.wfile.write(payload)
            except (BrokenPipeError, ConnectionResetError, OSError):
                pass

        def _dispatch(self, method: str, raw: Optional[bytes]) -> None:
            try:
                path, _, query = (self.path or "/").partition("?")
                if path.startswith("/api/boot"):
                    body: Dict[str, Any] = {}
                    if raw:
                        body = ui_server.parse_json_body(
                            raw.decode("utf-8", "strict"))
                    try:
                        status, payload, ctype = _handle_boot_api(
                            fb_ctx, path, method, body)
                    except ValueError as exc:
                        status, payload = 400, _err(str(exc))
                    except LookupError as exc:
                        status, payload = 404, _err(str(exc))
                    self._send_json(status, payload)
                    return
                # First boot = the REAL einrichtungs-flow (wizard page);
                # after finish the genuine kiosk home ("/", tiles + panels).
                if method == "GET" and fb_ctx["first_boot_flag"]() \
                        and path in ("/", "/index.html", ""):
                    lang = (fb_ctx["wizard"]._data.get("lang") or "de")
                    html = _boot_wizard_html(lang)
                    self._send_raw(200, "text/html; charset=utf-8",
                                   html.encode("utf-8"))
                    return
                # REAL kiosk (everything else) ---------------------------
                status, payload, ctype = fb_ctx["ui"].route(self.path,
                                                            method, raw)
                if isinstance(payload, str):
                    payload_b = payload.encode("utf-8")
                elif isinstance(payload, bytes):
                    payload_b = payload
                else:
                    payload_b = json.dumps(payload, ensure_ascii=False) \
                        .encode("utf-8")
                self._send_raw(status, ctype, payload_b)
            except Exception as exc:  # noqa: BLE001 - never leak tracebacks
                try:
                    self._send_json(500, _err(
                        f"firstboot error: {type(exc).__name__}"))
                except Exception:
                    pass

    return _OuterHandler


# =========================================================================
# 5. First-Boot wizard UI (generated HTML over the REAL wizard backend)
# =========================================================================
_BOOT_CSS = """
html { font-size: var(--font-base, 18px); }
body { margin: 0; background: #101418; color: #e8e6e0; }
.wizard { max-width: 720px; margin: 0 auto; padding: 28px 22px 60px; }
.step h2 { font-size: 24px; margin: 6px 0 14px; }
.step p  { opacity: .85; margin: 4px 0 18px; }
.lang-grid { display: grid; grid-template-columns: repeat(2, 1fr); gap: 10px; }
.lang-grid button, .choice button, .wizard button {
    padding: 12px 14px; font-size: 16px; border-radius: 12px;
    border: 2px solid #3a4048; background: #1b2129; color: #e8e6e0;
    cursor: pointer; min-height: 48px; width: 100%; }
.lang-grid button:hover, .choice button:hover { border-color: #5fb0dd; }
.choice { display: grid; gap: 10px; }
input[type=text] { width: 100%; box-sizing: border-box; padding: 12px;
    font-size: 16px; border-radius: 10px; border: 2px solid #3a4048;
    background: #12161a; color: #e8e6e0; }
.row { display: flex; gap: 10px; flex-wrap: wrap; }
.status { min-height: 24px; opacity: .8; margin-top: 12px;
          white-space: pre-wrap; }
[hidden] { display: none !important; }
"""

_BOOT_JS = r"""
(function () {
  "use strict";
  function api(path, body, cb) {
    var r = new XMLHttpRequest();
    r.open(body ? "POST" : "GET", path, true);
    r.setRequestHeader("Content-Type", "application/json");
    r.onreadystatechange = function () {
      if (r.readyState === 4) {
        try { cb(r.status, JSON.parse(r.responseText)); }
        catch (e) { cb(r.status, {}); }
      }
    };
    r.send(body ? JSON.stringify(body) : null);
  }
  var st = null;
  function el(id) { return document.getElementById(id); }
  function show(step, data) {
    ["language", "theme", "blind_mode", "profile", "religion",
     "emergency", "network", "finish"].forEach(function (s) {
      var node = el("w-" + s);
      if (!node) { return; }
      node.hidden = (s !== step);
      if (s === step) { fill(s, data); }
    });
    if (data && data.prompt) {
      el("status").textContent = data.prompt;
      if (window.liveflowTTS) { window.liveflowTTS(data.prompt); }
    }
  }
  function fill(step, data) {
    if (step === "language" && data.languages) {
      var grid = el("lang-grid");
      if (!grid.childElementCount) {
        grid.innerHTML = "";
        data.languages.forEach(function (l) {
          var b = document.createElement("button");
          b.textContent = l;
          b.type = "button";
          b.addEventListener("click", function () {
            api("/api/boot/language", { lang: l }, done);
          });
          b.addEventListener("dblclick", function () {
            api("/api/boot/preview", { lang: l }, function () {});
          });
          grid.appendChild(b);
        });
      }
      document.documentElement.dir = data.dir || "ltr";
    }
    if (step === "religion") {
      var box = el("religion-box");
      if (!box.childElementCount) {
        data.religion_modes.forEach(function (m) {
          var b = document.createElement("button");
          b.textContent = m; b.type = "button";
          b.addEventListener("click", function () {
            api("/api/boot/religion", { mode: m }, done);
          });
          box.appendChild(b);
        });
      }
    }
    if (step === "theme") { document.documentElement.dir = "ltr"; }
  }
  function done(s, data) {
    el("status").textContent = s + (data.spoken ? ": " + data.spoken : "")
      + (data.step ? " -> " + data.step : "");
    if (data.step) {
      st = data;
      show(data.step, data);
      document.documentElement.dir = data.dir || document.documentElement.dir;
    }
  }
  /* real laptop mic: Web Speech recognition -> /api/boot/chat ---------
     (browser-native recognition of the laptop microphone; the plain
      text line below feeds the same real FastRouter+Gemma backend) */
  function micCapture() {
    var SR = window.SpeechRecognition || window.webkitSpeechRecognition;
    var btn = el("w-mic");
    if (!SR || !btn) { return; }
    var rec = new SR();
    rec.lang = (st && st.lang) || "de-DE";
    rec.continuous = false;
    rec.interimResults = false;
    rec.onresult = function (ev) {
      var text = ev.results[0][0].transcript || "";
      el("w-voice-text").value = text;
      el("w-voice-go").click();
    };
    rec.onerror = function () {
      el("w-voice-status").textContent = "mic: no recognition result";
    };
    btn.addEventListener("click", function () {
      try { rec.start(); } catch (err) { /* already started */ }
    });
  }
  /* real laptop speakers: bridge to server-side piper via /api/boot/tts
     with a Web-Speech fallback for languages without an ONNX voice */
  window.liveflowTTS = function (text) {
    if (!text) { return; }
    api("/api/boot/tts", { text: text,
                           lang: (st && st.lang) || "de" },
        function (s, data) {
          if (data && data.spoken_by_piper) { return; }
          try {
            var u = new SpeechSynthesisUtterance(text);
            u.lang = ((st && st.lang) || "de").replace("_", "-");
            speechSynthesis.speak(u);
          } catch (err) { /* no synth: silent */ }
        });
  };
  window.addEventListener("load", function () {
    api("/api/boot/state", null, function (s, data) {
      if (data.step) { show(data.step, data); }
      el("status").textContent = st ? (data.greeting || "") : "";
      if (window.liveflowTTS && data.greeting) {
        window.liveflowTTS(data.greeting);
      }
    });
    el("w-theme-auto").addEventListener("click", function () {
      api("/api/boot/theme", { theme: "auto" }, done); });
    el("w-theme-light").addEventListener("click", function () {
      api("/api/boot/theme", { theme: "light" }, done); });
    el("w-theme-dark").addEventListener("click", function () {
      api("/api/boot/theme", { theme: "dark" }, done); });
    el("w-theme-hc").addEventListener("click", function () {
      api("/api/boot/theme", { theme: "high_contrast" }, done); });
    ["normal", "large", "xl"].forEach(function (f) {
      el("w-font-" + f).addEventListener("click", function () {
        api("/api/boot/theme",
            { theme: (st && st.collected && st.collected.theme) || "auto",
              font_scale: f }, done);
      });
    });
    el("w-blind-yes").addEventListener("click", function () {
      api("/api/boot/blind", { enabled: true }, done); });
    el("w-blind-no").addEventListener("click", function () {
      api("/api/boot/blind", { enabled: false }, done); });
    el("w-profile-save").addEventListener("click", function () {
      api("/api/boot/profile", {
        display_name: el("w-name").value,
        timezone: el("w-tz").value || "Europe/Berlin",
        unit_system: el("w-units").value,
        time_format: el("w-time").value
      }, done);
    });
    el("w-em-save").addEventListener("click", function () {
      api("/api/boot/emergency", {
        blood_group: el("w-blood").value || null,
        allergies: (el("w-allergies").value || "").split(",").map(
          function (x) { return x.trim(); }).filter(Boolean),
        contacts: (el("w-contacts").value || "").split(",").map(
          function (p) { p = p.trim(); return p ? { name: p } : null; }
        ).filter(Boolean)
      }, done);
    });
    el("w-em-goal-save").addEventListener("click", function () {
      api("/api/boot/emergency/goal", {
        kind: "contact", label: el("w-goal").value
      }, done);
    });
    el("w-net-off").addEventListener("click", function () {
      api("/api/boot/network", { wlan: false }, done); });
    el("w-net-on").addEventListener("click", function () {
      api("/api/boot/network", { wlan: true }, done); });
    el("w-finish").addEventListener("click", function () {
      api("/api/boot/finish", {}, function (s, data) {
        if (data.ok) { window.location.href = "/"; }
      });
    });
    // voice input line: FastRouter + local Gemma via the real brain
    el("w-voice-go").addEventListener("click", function () {
      var text = el("w-voice-text").value;
      if (!text) { return; }
      el("w-voice-status").textContent = "...";
      api("/api/boot/chat", { text: text }, function (s, data) {
        el("w-voice-status").textContent =
          data.reply || (data.spoken || ("Err " + s));
        if (window.liveflowTTS) { window.liveflowTTS(text); }
      });
    });
    micCapture();
  });
})();
"""


def _boot_wizard_html(lang: str = "de") -> str:
    rtl = "rtl" if i18n_mod.is_rtl(lang) else "ltr"
    title = i18n_mod.t("setup.title", lang)
    prompt = i18n_mod.t("setup.choose_lang", lang)
    return f"""<!DOCTYPE html>
<html lang="{lang}" dir="{rtl}">
<head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>LiveFlow — {title}</title>
<style>{_BOOT_CSS}</style></head>
<body>
<div class="wizard">
  <div class="status" id="status">{prompt}</div>
  <section class="step" id="w-language">
    <h2>1 · {title}</h2>
    <p>{prompt}</p>
    <div class="lang-grid" id="lang-grid"></div>
  </section>
  <section class="step" id="w-theme" hidden>
    <h2>2 · {title}</h2>
    <div class="choice">
      <button id="w-theme-light">Light</button>
      <button id="w-theme-dark">Dark</button>
      <button id="w-theme-auto">Auto</button>
      <button id="w-theme-hc">High Contrast</button>
    </div>
    <p style="margin-top:14px">Schriftgröße:</p>
    <div class="choice">
      <button id="w-font-normal">normal (16 px)</button>
      <button id="w-font-large">large (20 px)</button>
      <button id="w-font-xl">xl (25,6 px)</button>
    </div>
  </section>
  <section class="step" id="w-blind_mode" hidden>
    <h2>3 · Blind-First</h2>
    <div class="choice">
      <button id="w-blind-yes">Ja — Blindmodus (nur Sprache)</button>
      <button id="w-blind-no">Nein — normal weiter</button>
    </div>
  </section>
  <section class="step" id="w-profile" hidden>
    <h2>4 · Profil</h2>
    <input type="text" id="w-name" placeholder="Ihr Name">
    <p class="status" style="margin-top:8px">Zeitzone:</p>
    <input type="text" id="w-tz" value="Europe/Berlin">
    <p class="status">Einheiten &amp; Zeitformat:</p>
    <div class="row">
      <select id="w-units"><option value="metric">metric</option>
        <option value="imperial">imperial</option></select>
      <select id="w-time"><option value="24h">24h</option>
        <option value="12h">12h</option></select>
    </div>
    <button id="w-profile-save" style="margin-top:12px">Weiter</button>
  </section>
  <section class="step" id="w-religion" hidden>
    <h2>5 · Ausrichtung</h2>
    <div class="choice" id="religion-box"></div>
  </section>
  <section class="step" id="w-emergency" hidden>
    <h2>6 · Notfall</h2>
    <input type="text" id="w-blood" placeholder="Blutgruppe (z. B. A+)">
    <input type="text" id="w-allergies" placeholder="Allergien (kommagetrennt)">
    <input type="text" id="w-contacts" placeholder="Kontakte (kommagetrennt)">
    <button id="w-em-save" style="margin-top:10px">Notfallkarte speichern</button>
    <input type="text" id="w-goal" placeholder="Notfallziel (Name)">
    <button id="w-em-goal-save" style="margin-top:10px">Notfallziel per Stimmen-Setup speichern</button>
  </section>
  <section class="step" id="w-network" hidden>
    <h2>7 · Netz</h2>
    <div class="choice">
      <button id="w-net-off">Offline fortfahren (Normalzustand)</button>
      <button id="w-net-on">WLAN vorhanden</button>
    </div>
  </section>
  <section class="step" id="w-finish" hidden>
    <h2>8 · Fertig</h2>
    <button id="w-finish">LiveFlow starten</button>
  </section>
  <section class="step" id="w-voice" hidden>
    <h2>Spracheingabe-Test (echtes LLM)</h2>
    <button id="w-mic" style="margin-bottom:8px">🎙️ Mikrofon sprechen</button>
    <input type="text" id="w-voice-text" placeholder="Befehl/Frage (DE/EN/AR)">
    <button id="w-voice-go">Antwort holen</button>
    <div class="status" id="w-voice-status"></div>
  </section>
</div>
<script>{_BOOT_JS}</script></body></html>
"""



# =========================================================================
# 6. launcher
# =========================================================================
def _free_port(preferred: int) -> int:
    for port in (preferred, 0):
        try:
            with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
                s.bind((SIM_HOST, port))
                return int(s.getsockname()[1])
        except OSError:
            continue
    raise RuntimeError("no free loopback port")


def main(argv: Optional[list] = None) -> int:
    parser = argparse.ArgumentParser(
        description="LiveFlow v6 First-Boot-Geraet (reiner Kiosk, "
                    "echtes Neu-Kauf-Erlebnis)")
    parser.add_argument("--port", type=int, default=DEFAULT_PORT)
    parser.add_argument("--keep-runtime", action="store_true",
                        help="Runtime NICHT zuruecksetzen "
                             "(Fortsetzung der Einrichtung)")
    args = parser.parse_args(argv)

    paths = prepare_fresh_runtime(reset=not args.keep_runtime)
    (gemma, ui, wizard, gate, voice) = compose(paths, RUNTIME)

    fb_ctx = {
        "ui": ui, "wizard": wizard, "gemma": gemma, "voice": voice,
        "gate": gate, "emergency_card": ui.services["emergency_card"],
        "goal_store": ui.services["emergency_trigger"].store,
        "first_boot_flag": lambda: _first_boot_flag(paths["liveflow"]),
    }
    port = _free_port(args.port) if args.port == 0 else args.port
    server = ThreadingHTTPServer((SIM_HOST, port),
                                 make_outer_handler(fb_ctx))
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever,
                     name="liveflow-firstboot", daemon=True).start()
    url = f"http://{SIM_HOST}:{port}/"
    print(f"LiveFlow First-Boot laeuft (nur Kiosk): {url}")
    print(f"Runtime: {RUNTIME}")
    print("Frisch-gekauft-Status: first_boot_completed = "
          f"{fb_ctx['first_boot_flag']()}")
    print(f"Lokale KI (Gemma 4 E2B Q4_K_M): verfügbar="
          f"{gemma.available()}")
    if not args.keep_runtime:
        print("(Hinweis: ohne --keep-runtime wird die Runtime bei jedem "
              "Start auf frisch-gekauft zurueckgesetzt.)")
    try:
        # open the REIN KIOSK in a chromeless app window (no browser UI)
        browser_opened = False
        for cmd in _app_window_cmds(url):
            try:
                import subprocess
                subprocess.Popen(cmd)     # fixed allow-list, no shell
                browser_opened = True
                break
            except OSError:
                continue
        if not browser_opened:
            webbrowser.open(url)
        while server is not None:
            time.sleep(1)
    except KeyboardInterrupt:
        print("\nBeende First-Boot-Geraet...")
    finally:
        try:
            server.shutdown()
            server.server_close()
        finally:
            gemma.stop()
    return 0


def _app_window_cmds(url: str) -> Tuple[list, ...]:
    """Edge/Chrome --app=URL (800x1280-portrait-shaped, no chrome UI)."""
    return (
        ["msedge", f"--app={url}",
         "--window-size=810,1330", "--window-position=380,0"],
        ["chrome", f"--app={url}",
         "--window-size=810,1330", "--window-position=380,0"],
        [r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
         f"--app={url}", "--window-size=810,1330"],
        [r"C:\Program Files\Google\Chrome\Application\chrome.exe",
         f"--app={url}", "--window-size=810,1330"],
    )


def _first_boot_flag(liveflow_copy: Path) -> bool:
    """Fresh-device state of the RUNTIME copy (system_meta flag)."""
    with _ro_conn(liveflow_copy) as conn:
        return is_first_boot(conn)


def _ro_conn(path: Path):
    """Open the runtime liveflow copy read-only as a context manager."""
    class _Ro:
        def __enter__(self):
            self._conn = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
            return self._conn

        def __exit__(self, *_a):
            self._conn.close()
    return _Ro()


if __name__ == "__main__":
    raise SystemExit(main())
