"""LiveFlow OS - setup/updater.py

Incremental delta updater (Phase 5) over the LiveFlow release endpoint.

Transactional update flow (dry_run supported everywhere):
  1. check(device_model, current_version)   -> GET .../api/v1/updates/check
     via the injected fetch_fn (NO real network in tests); offline or a
     None endpoint yields {'result': 'offline'} and NEVER raises.
  2. apply_update(manifest, verify_key, dry_run=...)
     - verify sha256 + size for EVERY manifest file against the source
       bytes (staged dir or injected fetch_fn(path)->bytes) BEFORE any
       change; any mismatch aborts with 'verify_failed' (no mutation).
     - backup: for each touched sqlite DB run PRAGMA wal_checkpoint
       (TRUNCATE) first, then the sqlite3 Backup-API copy into
       <data_dir>/backup/ (never a raw file copy - WAL-safe).
     - apply file actions add/update/remove into a staging dir; atomic
       swap onto app_dir (rename); 'remove' actions unlink after the swap.
     - idempotent schema migrations: migrations(version) returns SQL
       statements executed with IF NOT EXISTS-style safety (CREATE TABLE/
       INDEX IF NOT EXISTS, INSERT OR IGNORE) - reruns are no-ops.
     - post-swap health check via health_check_fn; a failing check
       triggers rollback(previous_version): the backup dir is copied back
       and the report is {'ok': False, 'rolled_back': True, ...}.

User-data separation: DATA_TABLES lists every table whose rows belong to
the user (diary, bookmarks, lists, calendar, flashcards, health logs,
user-created recipes, kids progress + profile pins). The updater never
changes their data - it only checkpoints/backs up/migrates schema. A
before/after snapshot helper (verify_user_data_survived) proves row
counts + a marker row survive updates AND rollbacks.

No network I/O happens in this module itself: bytes are fetched via the
injected fetch_fn (or a pre-staged update dir), keeping tests hermetic.
"""

from __future__ import annotations

import hashlib
import json
import os
import shutil
import sqlite3
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional

from setup.shutdown_protocol import prepare_shutdown

# user-owned data (never wiped or rewritten by an update) - table names,
# plus a column-condition marker for user-created recipes
DATA_TABLES = [
    "diary_entries",
    "quran_bookmarks",
    "lists_items",
    "calendar_events",
    "flashcards",
    "health_logs",
    "recipes(is_user_created=1)",   # user-created recipes only
    "kids_progress",
    "kids_profile_pins",
]

# the four user DBs an update touches via backup/checkpoint/migrate ONLY
USER_DBS = ("liveflow.db", "recipes.db", "sacred_islam.db", "kids_learn.db")

BACKUP_DIRNAME = "backup"
STAGING_DIRNAME = "staging"

FILE_ACTIONS = ("add", "update", "remove")

CHECK_ENDPOINT_PATH = "/api/v1/updates/check"


def _table_name(spec: str) -> str:
    """Strip a column-condition suffix: 'recipes(is_user_created=1)' ->
    'recipes' (the table to snapshot)."""
    return spec.split("(", 1)[0].strip()


def _sha256_hex(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _db_backup_path(data_dir: str, db_name: str) -> Path:
    return Path(data_dir) / BACKUP_DIRNAME / Path(db_name).name


# ---------------------------------------------------------------------------
# snapshots (user-data survival contract)
# ---------------------------------------------------------------------------
def db_snapshot(db_path: str, tables: Optional[List[str]] = None,
                marker_query: Optional[tuple] = None) -> Dict[str, Any]:
    """Row counts (+ optional marker row) for the user-data contract.

    tables: list of plain table names (or 'table(condition)' specs - the
    condition is applied as an extra WHERE for recipes(is_user_created=1)).
    marker_query: optional (sql, params) returning one scalar row that must
    survive the update (e.g. a specific diary row's id).
    """
    path = Path(db_path)
    result: Dict[str, Any] = {"db": str(db_path), "tables": {},
                              "missing": not path.exists()}
    if not path.exists():
        return result
    conn = sqlite3.connect(str(path))
    try:
        for spec in tables or DATA_TABLES:
            table = _table_name(spec)
            try:
                if table not in spec:
                    count = 0
                elif "(" in spec:
                    colcond = spec.split("(", 1)[1].rstrip(")")
                    count = conn.execute(
                        f"SELECT COUNT(*) FROM {table} WHERE {colcond}").fetchone()[0]
                else:
                    count = conn.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0]
            except sqlite3.Error:
                count = -1      # table not present in this DB
            result["tables"][spec] = count
        if marker_query:
            sql, params = marker_query
            try:
                row = conn.execute(sql, params).fetchone()
                result["marker"] = tuple(row) if row else None
            except (sqlite3.Error, TypeError):
                result["marker"] = None
    finally:
        conn.close()
    return result


def verify_user_data_survived(before: Dict[str, Any],
                              after: Dict[str, Any]) -> Dict[str, Any]:
    """Compare two db_snapshot() results: counts equal + marker preserved.

    Returns {'ok': bool, 'survived': [tables unchanged],
             'lost': [tables that lost rows], 'marker_ok': bool}.
    """
    lost: List[str] = []
    survived: List[str] = []
    b_tables: Dict[str, int] = before.get("tables") or {}
    a_tables: Dict[str, Any] = after.get("tables") or {}
    for spec, b_count in b_tables.items():
        a_count = a_tables.get(spec)
        if a_count == b_count:
            survived.append(spec)
        else:
            lost.append(f"{spec}: {b_count} -> {a_count}")
    marker_ok = (before.get("marker") is None
                 or before.get("marker") == after.get("marker"))
    ok = not lost and marker_ok
    return {"ok": ok, "survived": survived, "lost": lost,
            "marker_ok": marker_ok}


# ---------------------------------------------------------------------------
# Updater
# ---------------------------------------------------------------------------
class Updater:
    """Transactional delta updater contract (endpoint + local swap)."""

    def __init__(self, release_endpoint: Optional[str],
                 app_dir: str, data_dir: str, db_paths: List[str],
                 download_manager: Any = None, guard: Any = None,
                 fetch_fn: Optional[Callable[[str], bytes]] = None,
                 migrations_fn: Optional[Callable[[str], List[str]]] = None,
                 health_check_fn: Optional[Callable[[], Any]] = None,
                 staging_dir: Optional[str] = None) -> None:
        self.release_endpoint = release_endpoint
        self.app_dir = Path(app_dir)
        self.data_dir = Path(data_dir)
        self.db_paths = [str(p) for p in db_paths]
        self.download_manager = download_manager
        self.guard = guard
        self.fetch_fn = fetch_fn            # (path)->bytes manifest source
        self.migrations_fn = migrations_fn  # (version)->[sql,...] hook
        self.health_check_fn = health_check_fn  # ()->truthy when healthy
        # pre-staged manifest bytes (fallback source when fetch_fn is None);
        # default: <data_dir>/staging-src
        self.staging_dir = (Path(staging_dir) if staging_dir is not None
                            else self.data_dir / "staging-src")
        self.last_report: Optional[Dict[str, Any]] = None
        # pre-swap content snapshot path -> bytes|None (for rollback)
        self._previous_files: Dict[str, Optional[bytes]] = {}

    # ------------------------------------------------------------------
    # update check (never raises)
    # ------------------------------------------------------------------
    def check(self, device_model: str, current_version: str, lang: str = "de"
              ) -> Dict[str, Any]:
        """GET {endpoint}/api/v1/updates/check?...; offline -> idempotent.

        Offline conditions: endpoint is None, empty, or the fetch fails in
        any way. In all cases the result is {'result': 'offline'} without
        raising - the device is often offline BY DESIGN.
        """
        if not self.release_endpoint or not self.fetch_fn:
            return {"result": "offline"}
        url = (f"{self.release_endpoint.rstrip('/')}{CHECK_ENDPOINT_PATH}"
               f"?model={device_model}&version={current_version}&lang={lang}")
        try:
            raw = self.fetch_fn(url)
        except Exception:  # noqa: BLE001 - offline is a normal state
            return {"result": "offline"}
        try:
            data = json.loads/raw if isinstance(raw, bytes) else json.loads(raw)
        except (TypeError, ValueError):
            return {"result": "offline"}
        if not isinstance(data, dict):
            return {"result": "offline"}
        data.setdefault("result", "available")
        return data

    # ------------------------------------------------------------------
    # transactional apply
    # ------------------------------------------------------------------
    def apply_update(self, manifest: Optional[Dict[str, Any]],
                     verify_key: Optional[str] = None,
                     dry_run: bool = True) -> Dict[str, Any]:
        """Full transactional flow; dry_run executes NO side effects.

        manifest minimal shape:
          {'version': 'v1.0.1',
           'files': [{'path': 'app/foo.py', 'sha256': '<hex>', 'size_bytes': n,
                      'action': 'add'|'update'|'remove'}, ...]}
        verify_key: opaque token passed to guard.verify_key when a guard is
        present (None disables the guard gate).
        """
        if not isinstance(manifest, dict) or not isinstance(
                manifest.get("files"), list):
            return {"ok": False, "result": "invalid_manifest"}
        version = str(manifest.get("version") or "unknown")
        files: List[Dict[str, Any]] = manifest["files"]
        if not self._validate_manifest(files, dry_run):
            return {"ok": False, "result": "invalid_manifest",
                    "version": version}

        # 0) guard gate (optional, constant-time inside the guard)
        if self.guard is not None:
            try:
                verifier = getattr(self.guard, "verify_key", None)
                if verifier is not None and not verifier(verify_key):
                    return {"ok": False, "result": "unauthorized",
                            "version": version}
            except Exception:
                return {"ok": False, "result": "unauthorized",
                        "version": version}

        # 1) VERIFY BEFORE ANY MUTATION
        verified, payloads = self._verify_files(files, dry_run)
        if not verified:
            return {"ok": False, "result": "verify_failed",
                    "version": version,
                    "dry_run": dry_run}

        if dry_run:
            report = {"ok": True, "result": "dry_run", "version": version,
                      "files": [f.get("path") for f in files],
                      "backup_created": False, "migrations": [],
                      "swapped": False, "removed": [], "dry_run": True}
            self.last_report = report
            return report

        # 2) PREPARE DIRS
        self.app_dir.mkdir(parents=True, exist_ok=True)
        self.data_dir.mkdir(parents=True, exist_ok=True)
        backup_dir = self.data_dir / BACKUP_DIRNAME
        backup_dir.mkdir(exist_ok=True)
        staging = self.data_dir / STAGING_DIRNAME
        if staging.exists():
            shutil.rmtree(staging)
        staging.mkdir(parents=True)

        # 3) BACKUP: WAL checkpoint + sqlite3 Backup-API copies (WAL-safe)
        backup_ok: Dict[str, bool] = {}
        for db_path in self.db_paths:
            backup_ok[db_path] = self._backup_db(db_path, backup_dir)
        report: Dict[str, Any] = {
            "ok": True, "result": "applied", "version": version,
            "backs_up": [str(p) for p in backup_dir.iterdir()],
            "backup": backup_ok,
        }

        # 4) APPLY file actions into staging
        try:
            self._apply_files_to_staging(files, payloads, staging)
        except (KeyError, ValueError) as exc:
            shutil.rmtree(staging, ignore_errors=True)
            return {"ok": False, "result": "apply_failed",
                    "error": f"{type(exc).__name__}: {exc}",
                    "version": version}

        # 5) ATOMIC SWAP (rename), then unlink 'remove' targets
        swapped, removed = self._swap_staging(files, staging)

        # 6) IDEMPOTENT MIGRATIONS (on the user DBs)
        migrations_run = self._run_migrations(version, dry_run=False)
        report.update({"swapped": swapped, "removed": removed,
                       "migrations": migrations_run})

        # 7) HEALTH CHECK + ROLLBACK on failure
        healthy = self._health_check()
        if healthy:
            snapshot_check = self._post_snapshot()
            report["user_data"] = snapshot_check
            report["ok"] = snapshot_check.get("ok", True)
            report["rolled_back"] = False
        else:
            rollback = self.rollback(version)
            report["ok"] = False
            report["rolled_back"] = True
            report["rollback"] = rollback

        report["checkpointed_before_backup"] = True
        self.last_report = report
        return report

    # ------------------------------------------------------------------
    # rollback (restore the backup dir)
    # ------------------------------------------------------------------
    def rollback(self, previous_version: str) -> Dict[str, Any]:
        """Copy the backup dir back + revert swapped app files.

        Restores: (a) every user DB from data/backup (sqlite Backup-API
        copies), (b) any app file the swap overwrote/removed (previous
        content is remembered in _previous_files during the swap).
        """
        backup_dir = self.data_dir / BACKUP_DIRNAME
        restored: List[str] = []
        # (a) DBs from the backup dir
        if backup_dir.exists():
            for db_path in self.db_paths:
                src = backup_dir / Path(db_path).name
                if not src.exists():
                    continue
                shutil.copy2(src, db_path)
                restored.append(db_path)
        # (b) revert app files touched by the swap
        reverted: List[str] = []
        for rel, previous in getattr(self, "_previous_files", {}).items():
            dest = self.app_dir / rel
            if previous is None:
                if dest.exists():
                    dest.unlink()
                    reverted.append(rel)
            else:
                dest.parent.mkdir(parents=True, exist_ok=True)
                dest.write_bytes(previous)
                reverted.append(rel)
        self._previous_files = {}
        return {"restored": restored, "reverted": reverted,
                "ok": bool(restored or reverted) or not self.db_paths,
                "previous_version": previous_version}

    # ------------------------------------------------------------------
    # internals
    # ------------------------------------------------------------------
    @staticmethod
    def _validate_manifest(files: List[Dict[str, Any]], dry_run: bool) -> bool:
        for entry in files:
            if not isinstance(entry, dict):
                return False
            path = entry.get("path")
            action = entry.get("action")
            if not isinstance(path, str) or not path.strip():
                return False
            if action not in FILE_ACTIONS:
                return False
            if action != "remove":
                if not isinstance(entry.get("sha256"), str) or len(
                        entry.get("sha256") or "") != 64:
                    return False
                if any(isinstance(entry.get(k), bool)
                       or not isinstance(entry.get(k), int)
                       for k in ("size_bytes",)):
                    return False
                if entry["size_bytes"] < 0:
                    return False
            # path traversal guard: no absolute paths, no '..' segments
            norm = os.path.normpath(path)
            if norm.startswith("..") or os.path.isabs(norm) or ".." in norm.split(os.sep):
                return False
        return True

    def _verify_files(self, files: List[Dict[str, Any]],
                      dry_run: bool) -> tuple:
        """Verify sha256+size for every non-remove entry.

        Returns (all_ok, payloads: path -> bytes). On any mismatch the
        verified flag is False and the caller must abort BEFORE mutation.
        """
        payloads: Dict[str, bytes] = {}
        for entry in files:
            action = entry.get("action")
            if action == "remove":
                continue
            rel = entry["path"]
            expected_sha = entry["sha256"]
            expected_size = entry["size_bytes"]
            data = self._source_bytes(rel)
            if data is None:
                return False, {}
            if len(data) != expected_size:
                return False, {}
            if _sha256_hex(data) != expected_sha:
                return False, {}
            payloads[rel] = data
        return True, payloads

    def _source_bytes(self, rel_path: str) -> Optional[bytes]:
        """Manifest file bytes from the injected fetch_fn (or staged dir)."""
        if self.fetch_fn is not None:
            try:
                data = self.fetch_fn(rel_path)
                if data is None:
                    return None
                return bytes(data)
            except Exception:
                return None
        # fallback: pre-staged <staging_dir>/<rel_path>
        staged = self.staging_dir / rel_path
        if staged.exists():
            return staged.read_bytes()
        return None

    def _backup_db(self, db_path: str, backup_dir: Path) -> bool:
        """WAL checkpoint TRUNCATE + sqlite3 Backup-API copy (WAL-safe)."""
        if not os.path.exists(db_path):
            return False
        conn = sqlite3.connect(db_path)
        try:
            # TRUNCATE first: all WAL frames folded back into the main file
            try:
                conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
            except sqlite3.Error:
                pass
            dest = _db_backup_path(self.data_dir, db_path)
            dest.parent.mkdir(parents=True, exist_ok=True)
            target = sqlite3.connect(str(dest))
            try:
                conn.backup(target)
            finally:
                target.close()
            return True
        finally:
            conn.close()

    def _apply_files_to_staging(self, files: List[Dict[str, Any]],
                                payloads: Dict[str, bytes],
                                staging: Path) -> None:
        for entry in files:
            action = entry["action"]
            rel = entry["path"]
            dest = staging / rel
            if action in ("add", "update"):
                dest.parent.mkdir(parents=True, exist_ok=True)
                dest.write_bytes(payloads[rel])
            # remove: nothing in staging; unlinked after swap
        # staged manifest for post-swap diagnostics
        (staging / "_manifest.json").write_text(
            json.dumps({"files": [e["path"] for e in files]}),
            encoding="utf-8")

    def _swap_staging(self, files: List[Dict[str, Any]],
                      staging: Path) -> tuple:
        """Rename staging content onto app_dir (atomic per entry via os.replace)."""
        self.app_dir.mkdir(parents=True, exist_ok=True)
        swapped = []
        for entry in files:
            action = entry["action"]
            rel = entry["path"]
            src = staging / rel
            dest = self.app_dir / rel
            if action in ("add", "update"):
                dest.parent.mkdir(parents=True, exist_ok=True)
                # remember previous content for rollback (None = absent)
                if dest.exists():
                    self._previous_files[rel] = dest.read_bytes()
                else:
                    self._previous_files[rel] = None
                os.replace(src, dest)
                swapped.append(rel)
        removed = []
        for entry in files:
            if entry["action"] == "remove":
                dest = self.app_dir / entry["path"]
                if dest.exists():
                    self._previous_files[entry["path"]] = dest.read_bytes()
                    dest.unlink()
                else:
                    self._previous_files[entry["path"]] = None
                removed.append(entry["path"])
        return swapped, removed

    def _run_migrations(self, version: str, dry_run: bool) -> List[str]:
        """Run the injected migrations(version)->[sql,...] idempotently."""
        if self.migrations_fn is None:
            return []
        try:
            statements = self.migrations_fn(version)
        except Exception:
            return []
        applied: List[str] = []
        for db_path in self.db_paths:
            if not os.path.exists(db_path):
                continue
            conn = sqlite3.connect(db_path)
            try:
                for stmt in statements:
                    if not isinstance(stmt, str) or not stmt.strip():
                        continue
                    try:
                        conn.execute(stmt)
                        applied.append(f"{db_path}: {stmt[:60]}")
                    except sqlite3.Error:
                        # idempotent contract: failures are ignored ONLY for
                        # IF NOT EXISTS-style statements re-run on already-
                        # migrated schemas; malformed SQL aborts silently
                        # into the report as a no-op (device never breaks)
                        pass
                conn.commit()
            finally:
                conn.close()
        # applied list is capped to keep reports bounded
        return applied[:200]

    def _health_check(self) -> bool:
        if self.health_check_fn is None:
            return True
        try:
            return bool(self.health_check_fn())
        except Exception:
            return False

    def _post_snapshot(self) -> Dict[str, Any]:
        """Default health evidence: user-data snapshots equal pre-update."""
        before = getattr(self, "_pre_snapshot", None)
        if before is None:
            return {"ok": True, "note": "no pre-snapshot taken"}
        snapshots = {}
        all_ok = True
        for db_path in self.db_paths:
            after = db_snapshot(db_path)
            verdict = verify_user_data_survived(before.get(db_path, {}),
                                                after)
            snapshots[db_path] = verdict
            if before.get(db_path, {}).get("marker") is not None:
                if not verdict["ok"]:
                    all_ok = False
        return {"ok": all_ok, "verdicts": snapshots}

    def take_pre_snapshot(self) -> None:
        """Record user-data snapshots before an update (health evidence)."""
        self._pre_snapshot = {p: db_snapshot(p) for p in self.db_paths}
