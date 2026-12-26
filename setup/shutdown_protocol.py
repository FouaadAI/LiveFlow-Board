"""LiveFlow OS - setup/shutdown_protocol.py

Clean shutdown/reboot WAL protocol (Phase 2b, item 7).

Data-safety contract (liveflow_os_reference.md §3c): before a shutdown or
reboot, ALL SQLite databases get a WAL checkpoint TRUNCATE + integrity
check, then the storage is synced - microSD/WAL corruption protection.

  prepare_shutdown(db_paths)      - checkpoint+integrity per existing DB
  execute_shutdown_sequence(...)  - documented order:
      1. stop services (systemd unit names)
      2. WAL checkpoints on all DBs
      3. sync filesystem
      4. (optionally) reboot
  systemd interactions run via subprocess and are SKIPPED unless running
  on Linux AND dry_run=False. Tests always use dry_run=True (default).
  Never mutates the real storage DBs - callers pass copies; the module
  itself never writes outside the given paths.

Phase 5 addition (additive): poweroff_command(dry_run=True) returns the
EXACT systemctl command list that WOULD run for poweroff/reboot (ordered
service stops -> checkpoint marker -> sync -> poweroff/reboot). It never
executes anything by default; execution stays the caller's concern.
"""

from __future__ import annotations
import os
import sqlite3
import subprocess  # nosec B404 - only fixed-argument systemd calls, guarded
import sys
from typing import Any, Dict, List, Optional

LIVEFLOW_UNITS = [
    "liveflow-ui.service",
    "liveflow-stt.service",
    "liveflow-tts.service",
    "liveflow-llm.service",
    "liveflow-timers.service",
    "liveflow-sync.service",
]

SYSTEMCTL = "/usr/bin/systemctl"


def _on_linux() -> bool:
    return sys.platform.startswith("linux") and os.path.exists(SYSTEMCTL)


def prepare_shutdown(db_paths: List[str]) -> Dict[str, Any]:
    """Checkpoint + integrity-check every EXISTING sqlite database.

    Returns {'dbs': [{'path', 'checkpoint_ok', 'integrity', 'run_count'}, ...]}.
    Missing paths are reported with checkpoint_ok=False and reason, never
    silently ignored. Uses PRAGMA wal_checkpoint(TRUNCATE) so the -wal file
    is emptied and can be dropped safely at power-cut.
    """
    if not isinstance(db_paths, (list, tuple)) or not db_paths:
        raise ValueError("db_paths must be a non-empty list of paths")
    results: List[Dict[str, Any]] = []
    for raw in db_paths:
        if not isinstance(raw, (str, os.PathLike)):
            raise ValueError(f"db path must be a string, got {type(raw).__name__}")
        path = os.fspath(raw)
        entry: Dict[str, Any] = {"path": path, "checkpoint_ok": False,
                                 "integrity": None, "run_count": 0}
        results.append(entry)
        if not os.path.exists(path):
            entry["integrity"] = "missing"
            continue
        try:
            conn = sqlite3.connect(path)
            try:
                # TRUNCATE: all WAL frames back into the main DB file
                mode, _, _ = conn.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()
                entry["checkpoint_ok"] = (mode != -1)  # -1 would signal busy/failure
                row = conn.execute("PRAGMA integrity_check").fetchone()
                entry["integrity"] = row[0] if row else "unknown"
                entry["run_count"] += 1
            finally:
                conn.close()
        except sqlite3.Error as exc:
            entry["integrity"] = f"error: {type(exc).__name__}: {exc}"
    return {"dbs": results}


def _stop_services(units: List[str], dry_run: bool) -> Dict[str, Any]:
    if dry_run:
        return {"stopped": [], "skipped": list(units), "dry_run": True}
    if not _on_linux():
        return {"stopped": [], "skipped": list(units), "reason": "not linux/systemd"}
    failed: List[str] = []
    stopped: List[str] = []
    unit_args = [u for u in units if isinstance(u, str) and u.strip()]
    try:
        proc = subprocess.run(  # nosec B603 - fixed binary, fixed args, no shell
            [SYSTEMCTL, "stop", *unit_args],
            capture_output=True, text=True, timeout=60, check=False)
        if proc.returncode == 0:
            stopped = list(unit_args)
        else:
            failed = list(unit_args)
    except (OSError, subprocess.SubprocessError) as exc:
        failed = list(unit_args)
        return {"stopped": [], "skipped": [], "failed": failed,
                "error": f"{type(exc).__name__}: {exc}"}
    return {"stopped": stopped, "failed": failed, "skipped": []}


def _sync_filesystem(dry_run: bool) -> bool:
    if dry_run:
        return True
    try:
        proc = subprocess.run(  # nosec B603 - fixed binary, no shell
            ["/bin/sync"], capture_output=True, timeout=30, check=False)
        return proc.returncode == 0
    except OSError:
        os.sync()  # python fallback
        return True


def execute_shutdown_sequence(db_paths: List[str],
                              reboot: bool = False,
                              dry_run: bool = True,
                              units: Optional[List[str]] = None) -> Dict[str, Any]:
    """Run the ordered shutdown sequence and return a step report.

    Steps (order is contractual, see liveflow_os_reference.md §3c):
      1. stop service units (systemd)
      2. WAL checkpoint TRUNCATE + integrity check on every DB
      3. sync filesystem buffers
      4. reboot (optional; skipped when reboot=False)

    dry_run=True (default, and forced in tests) performs NO systemd/sync
    side effects. dry_run=False on non-Linux hosts degrades to no-ops with
    a 'skipped' report instead of raising - dev-host friendly.
    NOTE: the actual 'shutdown -h now' invocation is intentionally NOT
    performed by this module; the caller (system_guard, Phase 3) triggers
    it after this sequence returns ok. Reboot uses the same guarded path.
    """
    if not isinstance(db_paths, (list, tuple)) or not db_paths:
        raise ValueError("db_paths must be a non-empty list of paths")
    if not isinstance(dry_run, bool) or not isinstance(reboot, bool):
        raise ValueError("reboot and dry_run must be bool")
    units = list(units) if units is not None else list(LIVEFLOW_UNITS)

    steps: Dict[str, Any] = {}
    # step 1: stop services
    steps["stop_services"] = _stop_services(units, dry_run)
    # step 2: WAL checkpoints BEFORE anything final
    checkpoints = prepare_shutdown(db_paths)
    steps["checkpoints"] = checkpoints
    all_ok = all(d["checkpoint_ok"] and d["integrity"] in ("ok", "missing")
                 for d in checkpoints["dbs"])
    # step 3: sync (only when checkpoints succeeded; dry_run always ok)
    steps["sync"] = _sync_filesystem(dry_run or not all_ok)
    # step 4: reboot marker (real reboot is issued by the caller/systemd)
    steps["reboot"] = {"requested": reboot,
                       "performed": False,  # never inside this function
                       "dry_run": dry_run,
                       "reason": "caller issues poweroff/reboot after ok"}
    steps["ok"] = all_ok
    steps["dry_run"] = dry_run
    return steps


def prepare_reboot(db_paths: List[str], dry_run: bool = True) -> Dict[str, Any]:
    """Convenience wrapper: same safeguards, reboot=True."""
    return execute_shutdown_sequence(db_paths, reboot=True, dry_run=dry_run)


# -------------------------------------------------------------------------
# Phase 5 addition: exact poweroff/reboot command plan (never executed here)
# -------------------------------------------------------------------------
_ORDERED_UNIT_STOPS = [
    # UI first (no more screen interaction), then the pipeline services,
    # then long-running core; sync last so it cannot re-open DBs mid-run.
    "liveflow-ui.service",
    "liveflow-stt.service",
    "liveflow-tts.service",
    "liveflow-llm.service",
    "liveflow-timers.service",
    "liveflow-sync.service",
]


def poweroff_command(dry_run: bool = True, reboot: bool = False,
                     units: Optional[List[str]] = None) -> List[str]:
    """Return the exact systemd commands that WOULD run for poweroff/reboot.

    Contractual order (liveflow_os_reference.md §3c, microSD/WAL protection):
      1. systemctl stop <unit> for every LiveFlow service (UI first,
         sync last)
      2. checkpoint marker: WAL checkpoint TRUNCATE on all DBs runs AFTER
         the services stopped and BEFORE sync/poweroff (the checkpoints
         themselves are prepared by prepare_shutdown()/the caller)
      3. sync
      4. systemctl poweroff (or systemctl reboot)

    Returns a plain list of strings, one per planned command, in order.
    dry_run=True (default) never executes anything; even with dry_run=False
    this function renders ONLY the plan - execution remains the caller's
    responsibility. Tests assert the ordering of the returned list.
    """
    if not isinstance(dry_run, bool) or not isinstance(reboot, bool):
        raise ValueError("dry_run and reboot must be bool")
    unit_list = list(units) if units is not None else list(_ORDERED_UNIT_STOPS)
    if not all(isinstance(u, str) and u.strip() for u in unit_list):
        raise ValueError("units must be a list of non-empty strings")

    commands: List[str] = []
    # 1) ordered service stops
    for unit in unit_list:
        commands.append(f"systemctl stop {unit}")
    # 2) checkpoint marker: strictly AFTER all service stops
    commands.append("# WAL checkpoint TRUNCATE (all DBs) after service stops, "
                    "before sync")
    # 3) filesystem sync before the final power transition
    commands.append("sync")
    # 4) final power action
    final = "reboot" if reboot else "poweroff"
    commands.append(f"systemctl {final}")
    return commands
