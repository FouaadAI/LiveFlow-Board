"""LiveFlow OS - setup/package_manager.py

Package manager (Phase 3b, item 10): piper voices, whisper models, quran
reciters, adhan tones.

Design contract (mirrors the audio-policy note in tools/build_sacred_dbs.py):
  - CATALOG built from liveflow.db language_packs (voice_id -> size_mb),
    fixed whisper model sizes, reciters table (24 rows; per-reciter total
    computed as ~30 MB/surah x surahs to fetch) and the adhan tone registry
    from sacred_islam.db db_meta keys tone_*.
  - install(kind, name): creates a DownloadItem via the injected
    download_manager (simulated instantly to 100 % progress when absent).
    This module NEVER writes liveflow.db itself - the persistent effect is
    expressed as a returned SQL statement string (parameterized) plus a
    callback injection (install_callback) for the caller.
  - install_quran_reciter(reciter_id, surahs): per-surah download plan.
  - uninstall(kind, name): same callback/SQL shape with DELETE semantics.
  - disk checks via shutil.disk_usage; all downloads cancellable through
    DownloadManager.cancel() with the identical progress report shape.

No network calls happen here: bytes are fetched by the device runtime, this
module only plans/simulates/reports.
"""

from __future__ import annotations

import shutil
import sqlite3
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Tuple, Union

from setup.download_manager import DownloadItem, DownloadManager

KINDS = ("piper_voice", "whisper_model", "quran_reciter", "adhan_tone")

WHISPER_MODELS: Tuple[Tuple[float, float, float], ...] = (
    # (tiny_mb, base_mb, small_mb) reference sizes for whisper.cpp ggml
)
WHISPER_MODEL_SIZES_MB: Dict[str, float] = {
    "tiny": 75.0,
    "base": 142.0,
    "small": 466.0,
}

RECITER_MB_PER_SURAH = 30.0      # approx 64 kbps mp3, full surah
RECITER_TOTAL_SURAHS = 114

# adhan/tone registry mirrors build_sacred_dbs db_meta tone_* entries
ADHAN_TONES: Dict[str, str] = {
    "adhan_makkah": "audio/adhan/adhan_makkah.mp3",
    "adhan_madinah": "audio/adhan/adhan_madinah.mp3",
    "short": "audio/tones/tone_short.mp3",
    "long_calm": "audio/tones/tone_long_calm.mp3",
}
ADHAN_TONE_SIZE_MB = 0.6


def _utcnow_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _announce(voice: Any, text: str) -> None:
    if not voice:
        return
    try:
        announce = getattr(voice, "announce", None)
        if callable(announce):
            announce(text)
        elif callable(voice):
            voice(text)
    except Exception:
        pass


@dataclass
class PackageEntry:
    """One catalog row."""
    kind: str
    name: str
    total_mb: float
    detail: str = ""
    meta: Dict[str, Any] = field(default_factory=dict)


@dataclass
class InstallPlan:
    """Result of an install request: one or many download items + SQL hint."""
    kind: str
    name: str
    total_mb: float
    items: List[str] = field(default_factory=list)        # download item names
    sql_statements: List[str] = field(default_factory=list)  # parameterized hint
    sql_params: List[Tuple] = field(default_factory=list)
    simulated: bool = False
    target_dir: str = ""


class PackageManager:
    """Catalog + download planning over injected DownloadManager."""

    def __init__(self, download_manager: Any = None, voice: Any = None,
                 liveflow_db: Optional[Union[str, Path]] = None,
                 sacred_db: Optional[Union[str, Path]] = None,
                 install_callback: Optional[Callable[[str, str, Dict[str, Any]], Any]] = None,
                 target_dir: str = "user_data/packages") -> None:
        """
        download_manager: DownloadManager-like object (needs
            start/update_progress/finish/cancel/progress). When None, an
            internal DownloadManager simulates installs instantly.
        liveflow_db / sacred_db: optional paths for catalog sources.
        install_callback: kind, name, meta -> called after each install for
            the caller's persistence (e.g. language_packs.piper_installed=1).
        """
        self.voice = voice
        self.liveflow_db = Path(liveflow_db) if liveflow_db else None
        self.sacred_db = Path(sacred_db) if sacred_db else None
        self.install_callback = install_callback
        self.target_dir = target_dir.rstrip("/\\")
        self._dm: DownloadManager = download_manager if download_manager is not None \
            else DownloadManager()
        self._owns_dm = download_manager is None
        self._installed: Dict[str, Dict[str, Any]] = {}  # "kind:name" -> meta
        self._uninstalled: set = set()

    # ------------------------------------------------------------------
    # catalog sources
    # ------------------------------------------------------------------
    @staticmethod
    def _read_rows(db_path: Optional[Path], sql: str, params: Tuple = ()
                   ) -> List[Tuple]:
        if db_path is None or not db_path.exists():
            return []
        try:
            conn = sqlite3.connect(str(db_path))
            try:
                return conn.execute(sql, params).fetchall()
            finally:
                conn.close()
        except sqlite3.Error:
            return []

    def _piper_entries(self) -> List[PackageEntry]:
        rows = self._read_rows(
            self.liveflow_db,
            "SELECT lang_code, english_name, piper_voice_id, file_size_mb, "
            "piper_installed FROM language_packs WHERE piper_voice_id IS NOT NULL "
            "AND piper_voice_id <> ''")
        entries = []
        for lang_code, english_name, voice_id, size_mb, installed in rows:
            entries.append(PackageEntry(
                kind="piper_voice", name=str(voice_id),
                total_mb=float(size_mb or 0) or 60.0,
                detail=f"Piper voice for {english_name} ({lang_code})",
                meta={"lang_code": lang_code, "already_flagged": bool(installed)}))
        return entries

    def _whisper_entries(self) -> List[PackageEntry]:
        return [PackageEntry(kind="whisper_model", name=model, total_mb=mb,
                             detail=f"whisper.cpp ggml '{model}' model")
                for model, mb in WHISPER_MODEL_SIZES_MB.items()]

    def _reciter_rows(self) -> List[Tuple]:
        return self._read_rows(
            self.sacred_db,
            "SELECT reciter_id, name_en, is_downloaded FROM reciters ORDER BY reciter_id")

    def _reciter_entries(self) -> List[PackageEntry]:
        entries: List[PackageEntry] = []
        for reciter_id, name_en, _downloaded in self._reciter_rows():
            entries.append(PackageEntry(
                kind="quran_reciter", name=str(reciter_id),
                total_mb=round(RECITER_MB_PER_SURAH * RECITER_TOTAL_SURAHS, 1),
                detail=f"Recitation set: {name_en} (114 surahs)",
                meta={"per_surah_mb": RECITER_MB_PER_SURAH}))
        return entries

    def _adhan_entries(self) -> List[PackageEntry]:
        meta_rows = {}
        if self.sacred_db is not None and self.sacred_db.exists():
            meta_rows = {k: v for k, v in self._read_rows(
                self.sacred_db, "SELECT key, value FROM db_meta WHERE key LIKE 'tone_%'")}
        entries = []
        for name, rel_path in ADHAN_TONES.items():
            key = f"tone_{name}"
            value = meta_rows.get(key, rel_path)
            entries.append(PackageEntry(kind="adhan_tone", name=name,
                                        total_mb=ADHAN_TONE_SIZE_MB,
                                        detail=f"Tone file {value}",
                                        meta={"rel_path": value}))
        return entries

    def available(self) -> List[PackageEntry]:
        """Full installable catalog (all four kinds)."""
        catalog = self._piper_entries() + self._whisper_entries() \
            + self._reciter_entries() + self._adhan_entries()
        for e in catalog:
            if f"{e.kind}:{e.name}" in self._installed:
                e.meta["installed"] = True
        return catalog

    def available_dict(self) -> List[Dict[str, Any]]:
        """Rendered catalog rows for the package UI."""
        return [{"kind": e.kind, "name": e.name, "total_mb": e.total_mb,
                 "detail": e.detail, "installed": e.meta.get("installed", False)}
                for e in self.available()]

    # ------------------------------------------------------------------
    # disk checks
    # ------------------------------------------------------------------
    def disk_free_mb(self, path: Optional[str] = None) -> float:
        target = path or self.target_dir
        try:
            usage = shutil.disk_usage(target if Path(target).exists()
                                      else Path(target).anchor or "/")
            return round(usage.free / (1024 * 1024), 1)
        except (OSError, ValueError):
            try:  # dev-host fallback: current working drive
                usage = shutil.disk_usage(Path.cwd().anchor)
                return round(usage.free / (1024 * 1024), 1)
            except OSError:
                return 0.0

    def disk_check(self, total_mb: float) -> Dict[str, Any]:
        """Pre-flight storage guard (>50 MB warn, <1 GB cleanup hint)."""
        free = self.disk_free_mb()
        out: Dict[str, Any] = {"free_mb": free, "ok": True, "warning": None}
        if free < total_mb:
            out["ok"] = False
            out["warning"] = (f"not enough free space: {free:g} MB free, "
                              f"{total_mb:g} MB required")
        elif total_mb > 50.0 and free < 1000.0:
            out["warning"] = ("below 1 GB free; cleanup hint: remove old "
                              "voices or recitations")
        elif free < 1000.0:
            out["warning"] = ("below 1 GB free; cleanup hint: remove old "
                              "voices or recitations")
        return out

    # ------------------------------------------------------------------
    # install / uninstall
    # ------------------------------------------------------------------
    def _piper_sql(self, name: str) -> Tuple[str, Tuple]:
        return ("UPDATE language_packs SET piper_installed=1 "
                "WHERE piper_voice_id=?", (name,))

    def install(self, kind: str, name: str) -> InstallPlan:
        """Plan + start one package download; returns the plan.

        - With an injected download_manager the caller drives progress
          (update/finish) and the item is cancellable as usual.
        - Without one, the internal manager simulates: progress jumps to
          100 % immediately (status 'done').
        - Persistence happens via install_callback + the returned
          parameterized SQL statement (never written by this module).
        """
        if kind not in KINDS:
            raise ValueError(f"kind must be one of {KINDS}")
        if not isinstance(name, str) or not name.strip():
            raise ValueError("name must be a non-empty string")
        name = name.strip()
        entry = next((e for e in self.available()
                      if e.kind == kind and e.name == name), None)
        if entry is None:
            raise ValueError(f"unknown package {kind}/{name}")
        check = self.disk_check(entry.total_mb)
        if not check["ok"]:
            raise RuntimeError(check["warning"])
        item_name = f"{kind}:{name}"
        item = DownloadItem(name=item_name, total_mb=entry.total_mb,
                            url=None)
        self._dm.start(item)
        if self._owns_dm:
            item.done_mb = entry.total_mb
            self._dm.update_progress(item_name, entry.total_mb)
            self._dm.finish(item_name, True)
            simulated = True
        else:
            simulated = False
            self._dm.update_progress(item_name, 0.0)
        meta = {"total_mb": entry.total_mb, "detail": entry.detail,
                "started_at": _utcnow_iso(), "target": self.target_dir,
                **entry.meta}
        self._installed[item_name] = meta
        self._uninstalled.discard(item_name)
        plan = InstallPlan(kind=kind, name=name, total_mb=entry.total_mb,
                           items=[item_name], simulated=simulated,
                           target_dir=self.target_dir)
        if kind == "piper_voice":
            plan.sql_statements.append(self._piper_sql(name)[0])
            plan.sql_params.append(self._piper_sql(name)[1])
        if self.install_callback is not None:
            try:
                self.install_callback(kind, name, meta)
            except Exception:
                pass
        _announce(self.voice, f"Paket {name} wird installiert")
        return plan

    def install_quran_reciter(self, reciter_id: str,
                              surahs: Optional[List[int]] = None
                              ) -> Dict[str, Any]:
        """Per-surah download plan for one reciter (default all 114).

        Each surah becomes its own DownloadItem so pauses/cancels stay
        granular; sizes come from the 30 MB/surah catalog formula.
        """
        if not isinstance(reciter_id, str) or not reciter_id.strip():
            raise ValueError("reciter_id must be a non-empty string")
        reciter_id = reciter_id.strip()
        rows = self._reciter_rows()
        if not any(r[0] == reciter_id for r in rows):
            raise ValueError(f"unknown reciter '{reciter_id}'")
        if surahs is None:
            surahs = list(range(1, RECITER_TOTAL_SURAHS + 1))
        if not isinstance(surahs, list) or not surahs \
                or not all(isinstance(s, int) and 1 <= s <= 114 for s in surahs):
            raise ValueError("surahs must be a list of ints 1..114")
        check = self.disk_check(round(len(surahs) * RECITER_MB_PER_SURAH, 1))
        if not check["ok"]:
            raise RuntimeError(check["warning"])
        item_names: List[str] = []
        if len(surahs) == RECITER_TOTAL_SURAHS:
            plan = self.install("quran_reciter", reciter_id)
            item_names = plan.items
            return {"reciter_id": reciter_id, "surahs": surahs,
                    "items": item_names,
                    "total_mb": round(len(surahs) * RECITER_MB_PER_SURAH, 1),
                    "per_surah": None, "simulated": plan.simulated,
                    "spoken_summary": (f"Rezitation {reciter_id}: "
                                       f"{len(surahs)} Suren werden geladen")}
        # partial install: per-surah items
        for s in surahs:
            item_name = f"quran_reciter:{reciter_id}:{s:03d}"
            item = DownloadItem(name=item_name,
                                total_mb=round(RECITER_MB_PER_SURAH, 3))
            self._dm.start(item)
            if self._owns_dm:
                self._dm.update_progress(item_name, item.total_mb)
                self._dm.finish(item_name, True)
            else:
                self._dm.update_progress(item_name, 0.0)
            self._installed[item_name] = {
                "reciter_id": reciter_id, "surah": s,
                "total_mb": RECITER_MB_PER_SURAH, "started_at": _utcnow_iso()}
            item_names.append(item_name)
        if self.install_callback is not None:
            try:
                self.install_callback("quran_reciter", reciter_id,
                                      {"surahs": surahs,
                                       "total_mb": round(len(surahs)
                                                         * RECITER_MB_PER_SURAH, 1)})
            except Exception:
                pass
        _announce(self.voice, f"Rezitation {reciter_id}: {len(surahs)} Suren")
        return {"reciter_id": reciter_id, "surahs": surahs,
                "items": item_names,
                "total_mb": round(len(surahs) * RECITER_MB_PER_SURAH, 1),
                "per_surah": RECITER_MB_PER_SURAH,
                "simulated": bool(self._owns_dm),
                "spoken_summary": (f"Rezitation {reciter_id}: "
                                   f"{len(surahs)} Suren werden geladen")}

    def uninstall(self, kind: str, name: str) -> Dict[str, Any]:
        """Remove a package from the registry; returns delete-SQL hint for
        the caller (e.g. UPDATE language_packs SET piper_installed=0)."""
        if kind not in KINDS:
            raise ValueError(f"kind must be one of {KINDS}")
        if not isinstance(name, str) or not name.strip():
            raise ValueError("name must be a non-empty string")
        name = name.strip()
        item_name = f"{kind}:{name}"
        if item_name not in self._installed:
            raise ValueError(f"package {kind}/{name} is not installed")
        del self._installed[item_name]
        self._uninstalled.add(item_name)
        sql: Optional[str] = None
        params: Tuple = ()
        if kind == "piper_voice":
            sql, params = ("UPDATE language_packs SET piper_installed=0 "
                           "WHERE piper_voice_id=?", (name,))
        if self.install_callback is not None:
            try:
                self.install_callback(f"uninstall_{kind}", name, {})
            except Exception:
                pass
        _announce(self.voice, f"Paket {name} entfernt")
        return {"kind": kind, "name": name, "uninstalled": True,
                "sql_statements": [sql] if sql else [], "sql_params": [params] if sql else [],
                "spoken_summary": f"Paket {name} entfernt"}

    # ------------------------------------------------------------------
    # status / progress
    # ------------------------------------------------------------------
    def installed(self) -> List[Dict[str, Any]]:
        rows = []
        for item_name, meta in sorted(self._installed.items()):
            kind, _, rest = item_name.partition(":")
            rows.append({"key": item_name, "kind": kind, "name": rest,
                         **meta})
        return rows

    def progress(self, item_name: str) -> Dict[str, Any]:
        """DownloadManager-shape progress row for one install item."""
        if not isinstance(item_name, str) or not item_name.strip():
            raise ValueError("item_name must be a non-empty string")
        return self._dm.progress(item_name)

    def cancel(self, item_name: str) -> Dict[str, Any]:
        """Cancel a running install; same report shape as download_manager."""
        if not isinstance(item_name, str) or not item_name.strip():
            raise ValueError("item_name must be a non-empty string")
        report = self._dm.cancel(item_name)
        self._installed.pop(item_name, None)
        return report
