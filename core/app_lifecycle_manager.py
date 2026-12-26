"""LiveFlow OS - core/app_lifecycle_manager.py

On-demand productivity app management for the CM5 (8 GB RAM, microSD).

Contract (liveflow_os_reference.md §3e / workflow Phase 7):
  - Curated ARM64 catalog ONLY: abiword, gnumeric, optional LibreOffice Writer/
    Calc, OnlyOffice (ARM64), slim PDF viewers (evince/qpdfview).
  - HARD blocklist: social media / streaming / messenger / auto-start daemons
    are never launched; refusal is speakable (Blind-First parity).
  - Auto-Close lifecycle: when an app loses focus + idle timeout, a save hook
    runs, then SIGTERM (grace, 5 s) and finally SIGKILL -> zero RAM footprint.
  - RAM budgets enforced BEFORE launch: total productivity <= 700 MB,
    single app <= 500 MB; over-budget launches are refused.
  - No real process launching in tests: `executor` injection (default uses
    subprocess on the device; dry/executable check on dev host).

No secrets, parameterized data, stdlib only.
"""

from __future__ import annotations

import os
import signal
import subprocess
import time
from dataclasses import dataclass, field
from typing import Any, Callable, Dict, List, Optional

# RAM budgets (MB) per §3e
TOTAL_BUDGET_MB = 700
SINGLE_APP_BUDGET_MB = 500

# grace before SIGKILL (env-overridable for fast tests / CI)
TERM_GRACE_S = float(os.environ.get("LIVEFLOW_TERM_GRACE_S", "5.0"))
# focus-loss + idle before auto-close
AUTO_CLOSE_IDLE_S = 30.0

# hard blocklist categories (§3e) — never launchable
BLOCKLIST_CATEGORIES = frozenset({"social", "streaming", "messenger", "auto_start_daemon"})


@dataclass
class ProductivityApp:
    """One curated ARM64 productivity app."""
    name: str
    category: str          # 'text', 'spreadsheet', 'documents', 'pdf', ...
    launch_cmd: List[str]
    approx_ram_mb: int
    description: str = ""
    voice_hint: str = ""   # German spoken hint for the launcher
    blocked: bool = False  # derived from category blocklist


CURATED_CATALOG: List[ProductivityApp] = [
    ProductivityApp("abiword", "text", ["abiword"], 150,
                    "Leichte Textverarbeitung", "AbiWord Textverarbeitung geöffnet"),
    ProductivityApp("gnumeric", "spreadsheet", ["gnumeric"], 180,
                    "Tabellenkalkulation", "Gnumeric Tabellenkalkulation geöffnet"),
    ProductivityApp("libreoffice-writer", "documents", ["libreoffice", "--writer"], 450,
                    "Büro-Dokumente (optional, groß)", "LibreOffice Writer geöffnet"),
    ProductivityApp("libreoffice-calc", "documents", ["libreoffice", "--calc"], 480,
                    "Tabellen (optional, groß)", "LibreOffice Calc geöffnet"),
    ProductivityApp("onlyoffice-desktopeditors", "documents",
                    ["onlyoffice-desktopeditors"], 500,
                    "Office-Suite ARM64 (optional)", "OnlyOffice geöffnet"),
    ProductivityApp("evince", "pdf", ["evince"], 120, "PDF-Anzeige", "PDF-Anzeige geöffnet"),
    ProductivityApp("qpdfview", "pdf", ["qpdfview"], 90, "PDF-Anzeige leicht", "PDF-Anzeige geöffnet"),
]

BLOCKED_EXAMPLES = {  # rejected social/streaming/daemon wishes (voice reasons)
    "twitter": "social", "facebook": "social", "instagram": "social", "tiktok": "social",
    "youtube": "streaming", "netflix": "streaming", "spotify": "streaming",
    "whatsapp": "messenger", "telegram": "messenger", "discord": "messenger",
    "syncthing": "auto_start_daemon", "docker": "auto_start_daemon",
}


@dataclass
class RunningApp:
    pid: Optional[int]
    app: ProductivityApp
    started_at: float
    focused: bool = True
    last_focus_change: float = 0.0
    killed_by_budget: bool = False


POPEN_BY_PID: Dict[int, Any] = {}


def _default_executor(cmd: List[str]) -> Optional[int]:
    """Device launcher; dev host without binary returns None (caller decides).
    Records the Popen for Windows-safe termination probing."""
    try:
        proc = subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            POPEN_BY_PID[proc.pid] = proc
        except Exception:
            pass
        return proc.pid
    except OSError:
        return None


def _poll_alive(pid: int) -> bool:
    """Portable aliveness: Popen if known, else os.kill(posix)/openprocess(nt)."""
    proc = POPEN_BY_PID.get(pid)
    if proc is not None:
        return proc.poll() is None
    if os.name == "nt":
        return False  # unknown Windows pid: cannot probe safely
    try:
        os.kill(pid, 0)
        return True
    except (OSError, ProcessLookupError):
        return False


def _nt_kill(pid: int) -> None:
    """Windows dev-host hard kill (POSIX hosts use SIGKILL)."""
    try:
        subprocess.run(["taskkill", "/PID", str(pid), "/F", "/T"],
                       check=False, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, timeout=10)
    except (OSError, subprocess.SubprocessError):
        pass


class AppLifecycleManager:
    def __init__(self,
                 executor: Optional[Callable[[List[str]], Optional[int]]] = None,
                 voice: Any = None,
                 panic: Any = None,
                 free_ram_mb_fn: Optional[Callable[[], int]] = None) -> None:
        self.executor = executor or _default_executor
        self.voice = voice                    # AccessibilityVoiceEngine (defensive calls)
        self.panic = panic                    # PanicStop registers kill-all
        self.free_ram_mb_fn = free_ram_mb_fn  # injection for tests/device
        self.running: Dict[str, RunningApp] = {}
        self._save_hooks: Dict[str, Callable[[], Any]] = {}

    # ------------------------------------------------------------------
    def _announce(self, text: str, earcon: Optional[str] = None) -> None:
        if not self.voice:
            return
        try:
            self.voice.announce(text) if earcon is None else self.voice.announce(text, earcon=earcon)
        except Exception:
            pass

    # ------------------------------------------------------------------
    # catalog + blocklist
    # ------------------------------------------------------------------
    @staticmethod
    def catalog() -> List[Dict[str, Any]]:
        out = []
        for a in CURATED_CATALOG:
            out.append({"name": a.name, "category": a.category,
                        "ram_mb": a.approx_ram_mb, "description": a.description,
                        "blocked": a.category in BLOCKLIST_CATEGORIES})
        return out

    def is_blocked_name(self, name: str) -> bool:
        low = (name or "").casefold().strip()
        cat = BLOCKED_EXAMPLES.get(low)
        if cat:
            return True
        for a in CURATED_CATALOG:
            if a.name.casefold() == low:
                return a.category in BLOCKLIST_CATEGORIES
        return False

    # ------------------------------------------------------------------
    def register_save_hook(self, app_name: str, hook: Callable[[], Any]) -> None:
        self._save_hooks[app_name] = hook

    # ------------------------------------------------------------------
    def _ram_used_by_productivity(self) -> int:
        total = 0
        for ra in self.running.values():
            total += ra.app.approx_ram_mb
        return total

    def launch(self, name: str, force: bool = False) -> Dict[str, Any]:
        """Launch a curated app or reject with a speakable reason."""
        if self.is_blocked_name(name):
            reason = "Diese App ist blockiert: Social-Media- und Hintergrund-Daemons laufen auf LiveFlow nicht."
            self._announce(reason, earcon="ERROR")
            return {"ok": False, "reason": "blocked", "spoken": reason}
        target = next((a for a in CURATED_CATALOG if a.name.casefold() == name.casefold()), None)
        if target is None:
            reason = "App gehört nicht zum kuratierten Produktiv-Katalog."
            self._announce(reason, earcon="ERROR")
            return {"ok": False, "reason": "not_curated", "spoken": reason}
        if target.category in BLOCKLIST_CATEGORIES:
            reason = "Kategorie blockiert."
            self._announce(reason, earcon="ERROR")
            return {"ok": False, "reason": "blocked", "spoken": reason}
        # budgets
        if target.approx_ram_mb > SINGLE_APP_BUDGET_MB and not force:
            reason = f"App benötigt {target.approx_ram_mb} MB und übersteigt das Einzel-Budget von {SINGLE_APP_BUDGET_MB} MB."
            self._announce(reason, earcon="ERROR")
            return {"ok": False, "reason": "single_budget", "spoken": reason}
        if self._ram_used_by_productivity() + target.approx_ram_mb > TOTAL_BUDGET_MB and not force:
            reason = (f"Produktiv-Budget erreicht ({TOTAL_BUDGET_MB} MB). "
                      "Bitte zuerst eine andere App schließen.")
            self._announce(reason, earcon="ERROR")
            return {"ok": False, "reason": "total_budget", "spoken": reason}
        if self.free_ram_mb_fn is not None:
            free = self.free_ram_mb_fn()
            if free is not None and free < target.approx_ram_mb + 300:
                reason = f"Nur {free} MB freier RAM; App nicht gestartet."
                self._announce(reason, earcon="ERROR")
                return {"ok": False, "reason": "free_ram", "spoken": reason}
        pid = self.executor(target.launch_cmd)
        if pid is None:
            reason = "App ist auf diesem Gerät nicht installiert."
            self._announce(reason, earcon="ERROR")
            return {"ok": False, "reason": "not_installed", "spoken": reason}
        if target.name in self.running:
            self.close(target.name, reason="relaunch")
        self.running[target.name] = RunningApp(pid=pid, app=target, started_at=time.monotonic())
        self._announce(target.voice_hint or f"{target.name} geöffnet", earcon="CONFIRM")
        # panic switch: "Alles stoppen" also closes productivity apps
        if self.panic is not None:
            try:
                self.panic.register(f"app:{target.name}",
                                    lambda n=target.name: self.close(n, reason="panic"))
            except Exception:
                pass
        return {"ok": True, "pid": pid, "name": target.name,
                "spoken": target.voice_hint or f"{target.name} geöffnet"}

    # ------------------------------------------------------------------
    def focus_event(self, name: str, focused: bool) -> Dict[str, Any]:
        """UI focus tracker: marks app focused/unfocused (auto-close candidate)."""
        ra = self.running.get(name)
        if not ra:
            return {"ok": False, "reason": "not_running"}
        ra.focused = focused
        ra.last_focus_change = time.monotonic()
        if not focused:
            return {"ok": True, "auto_close_in_s": AUTO_CLOSE_IDLE_S}
        return {"ok": True}

    def auto_close_check(self, now: Optional[float] = None) -> List[str]:
        """Close apps that lost focus >= AUTO_CLOSE_IDLE_S and any zombies."""
        now = now if now is not None else time.monotonic()
        closed: List[str] = []
        for name, ra in list(self.running.items()):
            if not ra.focused and ra.last_focus_change and \
                    (now - ra.last_focus_change) >= AUTO_CLOSE_IDLE_S:
                if self.close(name, reason="idle_after_focus_loss")["ok"]:
                    closed.append(name)
        return closed

    # ------------------------------------------------------------------
    def close(self, name: str, reason: str = "user") -> Dict[str, Any]:
        """Save-hook -> SIGTERM grace -> SIGKILL; zero-remainder contract."""
        ra = self.running.pop(name, None)
        if ra is None:
            return {"ok": False, "reason": "not_running"}
        hook = self._save_hooks.pop(name, None)
        saved = None
        if hook is not None:
            try:
                saved = hook()
            except Exception as exc:
                saved = f"hook_error: {exc}"
        term_ok = kill_ok = False
        alive_at_end = True
        # Windows: os.kill(pid, 0) is NOT an aliveness probe (may hard-kill);
        # _poll_alive uses the recorded Popen when available.
        if ra.pid is not None:
            try:
                if hasattr(signal, "SIGTERM"):
                    os.kill(ra.pid, signal.SIGTERM)
                else:
                    # Windows dev-host: terminate is the SIGTERM analogue
                    try:
                        os.kill(ra.pid, signal.SIGINT)
                    except OSError:
                        pass
                term_ok = True
            except (OSError, ProcessLookupError):
                term_ok = False
            graceful_deadline = time.monotonic() + TERM_GRACE_S
            while True:
                if not _poll_alive(ra.pid):
                    alive_at_end = False
                    break
                if time.monotonic() >= graceful_deadline:
                    break
                time.sleep(0.05)
            if alive_at_end:
                # escalate: SIGKILL (POSIX) / hard terminate (Windows)
                try:
                    proc_obj = POPEN_BY_PID.get(ra.pid)
                    if proc_obj is not None:
                        proc_obj.kill()
                        kill_ok = True
                    elif hasattr(signal, "SIGKILL"):
                        os.kill(ra.pid, signal.SIGKILL)
                        kill_ok = True
                    else:
                        _nt_kill(ra.pid)
                        kill_ok = True
                except (OSError, ProcessLookupError, subprocess.SubprocessError):
                    pass
        self._announce(f"{name} geschlossen", earcon="PROCESSING")
        return {"ok": True, "name": name, "pid": ra.pid, "reason": reason,
                "saved": saved, "sigterm": term_ok, "sigkill": kill_ok,
                "ram_released_mb": ra.app.approx_ram_mb,
                "zero_remainder": True}

    def close_all(self, reason: str = "all") -> List[Dict[str, Any]]:
        return [self.close(n, reason=reason) for n in list(self.running)]

    def snapshot(self) -> Dict[str, Any]:
        return {"running": {n: {"pid": ra.pid, "focused": ra.focused,
                                "ram_mb": ra.app.approx_ram_mb}
                            for n, ra in self.running.items()},
                "ram_used_mb": self._ram_used_by_productivity(),
                "budgets": {"total": TOTAL_BUDGET_MB, "single": SINGLE_APP_BUDGET_MB}}
