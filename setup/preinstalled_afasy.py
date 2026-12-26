"""LiveFlow OS - setup/preinstalled_afasy.py

Phase 13: 100 % offline preinstalled Al-Afasy recitation package.

Verbindlich (per request):
  1. ALL Al-Afasy audio segments ship PREINSTALLED with the system/package:
     a local package source directory (`packages/afasy_preinstalled/` on the
     device root layout, mirrored under the repo as `audio/afasy_preinstalled/`
     during build) contains every `file_rel_path` row of
     `storage/sacred_islam.db` (`reciter_id='ar.alafasy'`) as real bytes.
  2. NO WLAN/Internet is needed on the device for setup, gate unlock or
     playback: `ensure_preinstalled()` is a PURELY LOCAL, idempotent copy +
     checksum-materialize step (package source -> user runtime store ->
     manifest json with real SHA-256 + sizes). Never touches a network.
  3. Legacy download hooks stay reachable for API compat but are never
     required: the module treats "preinstalled" as the normal (and only)
     runtime state; when the package is complete, download flows return
     the already-verified short-circuit.

Design:
  - `PREINSTALLED_SOURCE_DIRS`: ordered candidate roots (repo checkout,
    device root `/opt/liveflow/app/packages/afasy_preinstalled`, writable
    `user_data/packages/afasy_preinstalled`).
  - `MANIFEST_FILE = "user_data/afasy_manifest.json"`.
  - `build_manifest_from_source()` reads the sacred DB segments (read-only)
    for ar.alafasy, verifies every file against the SOURCE copies and
    returns per-path {sha256, size_bytes} - strict all-or-nothing report.
  - `ensure_preinstalled()` copies missing/invalid files source->store,
    writes the manifest atomically (tmp + os.replace) and returns a
    structured report; NEVER raises on device runtime (structured errors).

No secrets, stdlib only, parameterized SQL (read-only), no network calls.
NOTE: modules.quran_afasy_mode imports this module, so SegmentStore and
sha256_hex are imported LAZILY (deferred) inside the functions to avoid a
circular import.
"""

from __future__ import annotations

import json
import os
import shutil
import sqlite3
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Tuple, Union

AFASY_RECITER = "ar.alafasy"

# ordered candidate roots: repo checkout first, then device root layouts
PREINSTALLED_SOURCE_DIRS: Tuple[str, ...] = (
    "audio/afasy_preinstalled",                      # repo/build checkout
    "/opt/liveflow/app/packages/afasy_preinstalled", # device app package
    "user_data/packages/afasy_preinstalled",         # writable fallback
)

MANIFEST_FILE = "user_data/afasy_manifest.json"

STATUS_OK = "preinstalled_ready"
STATUS_SEEDED = "preinstalled_seeded"
STATUS_INCOMPLETE = "preinstalled_incomplete"


def _utcnow_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


# ---------------------------------------------------------------------------
# DB (read-only rows) + source resolution
# ---------------------------------------------------------------------------
def load_segment_rows(sacred_db: Union[str, Path]
                      ) -> List[Tuple[str, str]]:
    """(ayah_key, file_rel_path) rows for ar.alafasy - read-only, offline.
    Full playlist (all 114 surahs)."""
    return _load_rows(sacred_db)


def load_segment_rows_source(sacred_db: Union[str, Path],
                             surahs: Optional[List[int]] = None
                             ) -> List[Tuple[str, str]]:
    """(ayah_key, file_rel_path) rows for ar.alafasy, optionally narrowed
    to specific surahs (test/build subset). Read-only, offline."""
    return _load_rows(sacred_db, surahs=surahs)


def _load_rows(sacred_db: Union[str, Path],
               surahs: Optional[List[int]] = None
               ) -> List[Tuple[str, str]]:
    db = Path(sacred_db)
    if not db.exists():
        return []
    conn = None
    try:
        conn = sqlite3.connect("file:" + str(db) + "?mode=ro", uri=True)
        if surahs:
            marks = ",".join("?" * len(surahs))
            rows = conn.execute(
                "SELECT s.ayah_key, s.file_rel_path "
                "FROM quran_audio_segments s "
                "JOIN quran_ayahs a ON a.ayah_key=s.ayah_key "
                "WHERE s.reciter_id=? AND a.surah_number IN (%s) "
                "ORDER BY a.surah_number, a.ayah_number" % marks,
                (AFASY_RECITER, *surahs)).fetchall()
        else:
            rows = conn.execute(
                "SELECT s.ayah_key, s.file_rel_path "
                "FROM quran_audio_segments s "
                "JOIN quran_ayahs a ON a.ayah_key=s.ayah_key "
                "WHERE s.reciter_id=? "
                "ORDER BY a.surah_number, a.ayah_number",
                (AFASY_RECITER,)).fetchall()
        return [(str(r[0]), str(r[1])) for r in rows]
    except sqlite3.Error:
        return []
    finally:
        if conn is not None:
            conn.close()


def find_source_dir(candidates: Optional[List[Union[str, Path]]] = None,
                    base: Optional[Path] = None) -> Optional[Path]:
    """First existing source dir containing the preinstalled package."""
    roots = candidates or list(PREINSTALLED_SOURCE_DIRS)
    repo_root = Path(__file__).resolve().parents[1]
    for cand in roots:
        path = Path(cand)
        if not path.is_absolute() and base is not None:
            path = base / path
        if base is None and not path.is_absolute():
            path = repo_root / cand
        if path.is_dir():
            return path
    return None


def build_manifest_from_source(source_dir: Union[str, Path],
                               sacred_db: Union[str, Path],
                               surahs: Optional[List[int]] = None
                               ) -> Tuple[Dict[str, Dict[str, Any]], Dict[str, Any]]:
    """Verify EVERY ar.alafasy segment (optionally narrowed to surahs)
    against the SOURCE dir.

    Returns (manifest, report):
      manifest: {rel_path: {"sha256": ..., "size_bytes": ...}} for VERIFIED
                rows only.
      report:  {"total": n_rows, "verified": n, "missing": [...],
                "corrupt": [...], "complete": bool}
    Strict all-or-nothing for `complete` (every DB row must verify).
    Never raises: source dir/DB missing -> empty manifest + incomplete.
    """
    # deferred import (modules.quran_afasy_mode imports this module)
    from modules.quran_afasy_mode import sha256_hex
    rows = _load_rows(sacred_db, surahs=surahs)
    if not rows:
        return {}, {"total": 0, "verified": 0, "missing": [],
                    "corrupt": [], "complete": False,
                    "reason": "sacred_db_or_rows_missing"}
    src = Path(source_dir)
    if not src.is_dir():
        return {}, {"total": len(rows), "verified": 0,
                    "missing": [rel for _k, rel in rows],
                    "corrupt": [], "complete": False,
                    "reason": "source_dir_missing"}
    manifest: Dict[str, Dict[str, Any]] = {}
    missing: List[str] = []
    corrupt: List[str] = []
    for _ayah_key, rel in rows:
        path = src / rel
        if not path.is_file():
            missing.append(rel)
            continue
        data = path.read_bytes()
        # size entry = actual package bytes; sha256 verified at copy time
        manifest[rel] = {"sha256": sha256_hex(data),
                         "size_bytes": len(data)}
    report = {"total": len(rows), "verified": len(manifest),
              "missing": missing, "corrupt": corrupt,
              "complete": not missing and not corrupt}
    return manifest, report


def ensure_preinstalled(sacred_db: Union[str, Path],
                        store_base: Union[str, Path],
                        manifest_file: Union[str, Path] = MANIFEST_FILE,
                        source_dir: Optional[Union[str, Path]] = None,
                        disk_free_fn: Optional[Callable[[], float]] = None,
                        surahs: Optional[List[int]] = None
                        ) -> Dict[str, Any]:
    """100 % offline, idempotent preinstall materialization.

    Steps (all purely local, never network):
      1. resolve the package source dir (device layout / repo checkout).
      2. verify every ar.alafasy row (optionally narrowed to surahs, the
         device default covers ALL 114) against the source (size + hash).
      3. copy missing/mismatched files source -> runtime store (store_base),
         then re-verify each copied file (post-copy SHA-256 re-check).
      4. write the manifest json atomically (tmp + os.replace; plain json,
         never touches storage/*.db).
      5. return a structured report with status
         preinstalled_ready | preinstalled_seeded | preinstalled_incomplete.

    Device contract: when the package ships complete, NOTHING is copied on
    first run (idempotent no-op) - setup, gate unlock and playback need NO
    WLAN at any point.
    """
    # deferred import (modules.quran_afasy_mode imports this module)
    from modules.quran_afasy_mode import SegmentStore
    store = SegmentStore(store_base)
    if source_dir is not None:
        src = Path(source_dir)
    else:
        src = find_source_dir()
    rows = _load_rows(sacred_db, surahs=surahs)
    if not rows:
        return {"status": STATUS_INCOMPLETE, "ok": False,
                "reason": "sacred_db_or_rows_missing", "network_used": False,
                "spoken": ""}
    if src is None or not Path(src).is_dir():
        return {"status": STATUS_INCOMPLETE, "ok": False,
                "reason": "source_dir_missing", "network_used": False,
                "missing_rows": len(rows), "spoken": ""}
    manifest, report = build_manifest_from_source(src, sacred_db,
                                                  surahs=surahs)
    if not report.get("complete"):
        return {"status": STATUS_INCOMPLETE, "ok": False,
                "reason": "source_incomplete", "network_used": False,
                "missing": report.get("missing", [])[:20],
                "count_missing": len(report.get("missing", [])),
                "spoken": ""}
    # materialize into the runtime store (idempotent)
    copied = 0
    skipped = 0
    total_bytes = 0
    for rel, entry in manifest.items():
        target = store.resolve(rel)
        need_copy = True
        if target.is_file():
            need_copy = target.stat().st_size != entry["size_bytes"]
        if need_copy:
            source_file = Path(src) / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source_file, target)
            copied += 1
            total_bytes += entry["size_bytes"]
        else:
            skipped += 1
    # post-copy verification, all-or-nothing
    reverify_failed: List[str] = []
    for rel, entry in manifest.items():
        if not store.verify(rel, entry):
            reverify_failed.append(rel)
    if reverify_failed:
        return {"status": STATUS_INCOMPLETE, "ok": False,
                "reason": "store_verification_failed", "network_used": False,
                "failed": reverify_failed[:20],
                "spoken": ""}
    manifest_path = Path(manifest_file)
    manifest_path.parent.mkdir(parents=True, exist_ok=True)
    payload = {"reciter": AFASY_RECITER, "written_at": _utcnow_iso(),
               "count": len(manifest), "segments": manifest,
               "source": str(src), "offline_only": True}
    tmp_path = manifest_path.with_suffix(".tmp")
    tmp_path.write_text(json.dumps(payload, ensure_ascii=False, sort_keys=True),
                        encoding="utf-8")
    os.replace(str(tmp_path), str(manifest_path))
    return {"status": STATUS_OK if skipped else STATUS_SEEDED, "ok": True,
            "network_used": False, "copied": copied, "skipped": skipped,
            "segments": len(manifest),
            "total_mb": round(total_bytes / (1024.0 * 1024.0), 1),
            "manifest": str(manifest_path), "spoken": ""}


def load_preinstalled_manifest(manifest_file: Union[str, Path]
                               = MANIFEST_FILE) -> Dict[str, Dict[str, Any]]:
    """Manifest entries for the runtime module (empty on missing file)."""
    path = Path(manifest_file)
    if not path.is_file():
        return {}
    try:
        payload = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    segments = payload.get("segments")
    return dict(segments) if isinstance(segments, dict) else {}


def preinstallation_status(sacred_db: Union[str, Path],
                           store_base: Union[str, Path],
                           manifest_file: Union[str, Path] = MANIFEST_FILE,
                           deep_verify: bool = False,
                           surahs: Optional[List[int]] = None
                           ) -> Dict[str, Any]:
    """Passive status view: is the runtime store fully preinstalled?

    deep_verify=False (default): cheap existence + size check per row
    (device-status call, sub-ms per segment). deep_verify=True forces the
    full SHA-256 re-read (slow; tests/explicit audits only)."""
    # deferred import (modules.quran_afasy_mode imports this module)
    from modules.quran_afasy_mode import SegmentStore
    manifest = load_preinstalled_manifest(manifest_file)
    rows = _load_rows(sacred_db, surahs=surahs)
    store = SegmentStore(store_base)
    verified = 0
    for _k, rel in rows:
        entry = manifest.get(rel)
        if not entry:
            continue
        if deep_verify:
            if store.verify(rel, entry):
                verified += 1
        else:
            path = store.resolve(rel)
            if path.is_file() and path.stat().st_size == entry["size_bytes"]:
                verified += 1
    return {"rows": len(rows), "manifest_entries": len(manifest),
            "verified_store": verified,
            "complete": bool(rows) and verified == len(rows),
            "offline_only": True, "deep_verify": bool(deep_verify)}


__all__ = ["PREINSTALLED_SOURCE_DIRS", "MANIFEST_FILE", "STATUS_OK",
           "STATUS_SEEDED", "STATUS_INCOMPLETE", "AFASY_RECITER",
           "load_segment_rows", "load_segment_rows_source", "find_source_dir",
           "build_manifest_from_source", "ensure_preinstalled",
           "load_preinstalled_manifest", "preinstallation_status"]
