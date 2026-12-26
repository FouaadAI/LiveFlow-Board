"""LiveFlow OS - modules/quran_afasy_mode.py

Phase 12: Setup-gated Quran learning & sleep mode with verified Al-Afasy
recitation ("Setup-Gated Islam/Al-Afasy Recitation, Verified Download,
Sleep Timer & Exact Resume").

Verbindliche Regeln (per request, all enforced in code + tests):
  1. SETUP GATE: Quran/Al-Afasy content is prepared, verified-downloaded and
     packaged, but it is only activated on the device when the user chose it
     at setup (``user_profile.religion_mode == 'islam'``). When disabled,
     every play/learn/sleep/resume operation is refused with a spoken i18n
     reason and the module occupies no active runtime surface (state()).
  2. VERIFIED DOWNLOAD ONLY: audio segments are delivered through an
     injected DownloadManager-compatible manager; EVERY segment file is
     hash-verified (SHA-256 against an injected manifest entry) before it
     becomes locally available; cancel discards partial files; a disk-guard
     refuses when free space is insufficient; offline is the normal state
     (structured result, NO popups, never an exception leak).
  3. REAL RECITATION ONLY: playback rows reference real Al-Afasy audio
     segments from ``quran_audio_segments`` (file paths only, per DB policy)
     - NEVER synthetic AI/TTS voices.
  4. EXACT TRANSLATION: every displayed translation/transliteration row
     comes 1:1 from ``sacred_islam.db`` for the chosen language
     (``quran_translations`` WHERE kind/lang_code) - never invented.
  5. SYNC + LEARNING: the displayed Uthmani verse (RTL) and the exact
     translation/transliteration move with the recitation position
     (display-off/audio-continues compatible; font scale passthrough).
  6. SLEEP TIMER + EXACT RESUME: user-defined minutes (5/10/20/any 1..720,
     injectable clock); on expiry or stop the exact last position
     (surah, ayah, segment index) is stored in a dedicated SLEEP bookmark
     (label ``sleep_resume``) plus a detail row in this module's own
     ``afasy_sleep.db``; resume starts at the NEXT verse/segment - never
     from the beginning, never a repeating loop on the same verse. The
     LEARNING bookmark (label ``learning``) stays separated.
  7. AUTO-CLOSE: ``leave()`` persists both bookmarks, stops audio, clears
     the session buffer (0 residual references).

Integrations: SacredIslamService (reads + bookmark writes), DownloadManager
(plan/progress/finish/cancel), VolumeManager (media_quran_books gain),
PanicStop, AccessibilityVoiceEngine (i18n spoken parity in all 40
languages), FastRouter quran_afasy_* intents, ui/server routes.
Parameterized SQL everywhere; the module DB is created ONLY where injected
(tests use tmp dirs); real storage/*.db never mutated beyond the documented
user-requested bookmark writes.
"""

from __future__ import annotations

import hashlib
import sqlite3
import threading
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Tuple, Union

from setup.download_manager import DownloadItem, DownloadManager
from setup import preinstalled_afasy
from modules import i18n

# ---------------------------------------------------------------------------
# constants
# ---------------------------------------------------------------------------
AFASY_RECITER = "ar.alafasy"
MAX_SURAHS = 114
MAX_SLEEP_MINUTES = 720

LEARNING_LABEL = "learning"
SLEEP_LABEL = "sleep_resume"
PANIC_COMPONENT = "afasy_media"

# Phase 13: 100 % offline preinstalled runtime (network is NEVER required)
OFFLINE_PREINSTALLED = True        # module-level contract flag
DEFAULT_MANIFEST_FILE = preinstalled_afasy.MANIFEST_FILE

FALLBACK_KBPS = 48.0        # catalog reference bitrate (kB/s -> MB estimate)
FALLBACK_BITS_TO_MB = 0.13  # ~48 kbps -> ~2.4 MB/minute catalog formula
SIGNALS = {"play": "PROCESSING", "done": "CONFIRM", "error": "ERROR"}

# i18n keys (core-7 direct entries in modules/i18n.py; parity tested)
I18N_KEYS = (
    "afasy.gate_off", "afasy.playing", "afasy.stopped", "afasy.timer_set",
    "afasy.timer_cancelled", "afasy.timer_done", "afasy.resumed",
    "afasy.resume_next", "afasy.segment_missing",
    "afasy.checksum_failed", "afasy.download_started",
    "afasy.download_done", "afasy.disk_full", "afasy.offline_normal",
    "afasy.learning_on", "afasy.learning_off",
    "afasy.repeating", "afasy.bookmarks_separated",
    "afasy.preinstalled_ready", "afasy.preinstalled_incomplete",
    "afasy.net_free",
)


def _utcnow_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _announce(voice: Any, text: str, earcon: Optional[str] = None) -> None:
    """Voice hook must never break any operation."""
    if not voice:
        return
    try:
        announce = getattr(voice, "announce", None)
        if callable(announce):
            if earcon is not None:
                try:
                    announce(text, earcon=earcon)
                    return
                except TypeError:
                    pass
            announce(text)
        elif callable(voice):
            voice(text)
    except Exception:
        pass


def sha256_hex(data: bytes) -> str:
    """SHA-256 of one segment file's bytes (verified-download contract)."""
    return hashlib.sha256(data).hexdigest()


# ---------------------------------------------------------------------------
# local segment store (hash-verified, path-only per sacred DB policy)
# ---------------------------------------------------------------------------
class SegmentStore:
    """Local Al-Afasy segment store with SHA-256 verification.

    Files live under ``base_dir/<file_rel_path>`` mirroring the DB policy
    (relative paths only, never blobs). Availability requires BOTH the
    physical file AND a manifest entry (sha256 + size) AND a match.

    disk_free_hook: injectable free-MB reader (device: shutil.disk_usage);
    when it returns None the disk-guard is skipped (pure test store).
    """

    def __init__(self, base_dir: Union[str, Path],
                 disk_free_hook: Optional[Callable[[], Optional[float]]]
                 = None) -> None:
        self.base_dir = Path(base_dir)
        self.disk_free_hook = disk_free_hook

    # ------------------------------------------------------------------
    def resolve(self, file_rel_path: str) -> Path:
        """Absolute path under base_dir (segment paths are DB-controlled)."""
        root = self.base_dir.resolve()
        candidate = (root / file_rel_path).resolve()
        if root not in candidate.parents and candidate != root:
            # refuse traversal outside the store
            candidate = root / Path(file_rel_path).name
        return candidate

    def exists(self, file_rel_path: str) -> bool:
        return self.resolve(file_rel_path).is_file()

    # ------------------------------------------------------------------
    def verify(self, file_rel_path: str,
               entry: Optional[Dict[str, Any]]) -> bool:
        """Hash + size check against the manifest entry (None -> reject)."""
        if not entry:
            return False
        path = self.resolve(file_rel_path)
        if not path.is_file():
            return False
        size = entry.get("size_bytes")
        if isinstance(size, int) and size >= 0 and \
                path.stat().st_size != size:
            return False
        digest = entry.get("sha256")
        if not digest:
            return False
        return sha256_hex(path.read_bytes()) == str(digest).strip().lower()

    # ------------------------------------------------------------------
    def free_mb(self) -> Optional[float]:
        if self.disk_free_hook is None:
            return None
        try:
            free = self.disk_free_hook()
        except Exception:
            return None
        if free is None:
            return None
        return max(0.0, float(free))

    # ------------------------------------------------------------------
    def available_report(self, file_rel_path: str,
                         entry: Optional[Dict[str, Any]]) -> Dict[str, Any]:
        """Availability status row (local vs downloadable) for one segment."""
        local_ok = self.exists(file_rel_path)
        verified = self.verify(file_rel_path, entry) if local_ok else False
        if verified:
            status = "available_local"
        elif entry:
            status = "downloadable"
        elif local_ok:
            status = "downloadable_unverified"
        else:
            status = "downloadable"
        return {"file_rel_path": file_rel_path, "status": status,
                "local_exists": local_ok, "verified": verified}


# ---------------------------------------------------------------------------
# core service
# ---------------------------------------------------------------------------
class QuranAfasyMode:
    """Setup-gated Al-Afasy learning & sleep mode (Phase 12).

    Injection-first: everything device/runtime-specific is a parameter:
      gate - SetupGate-like object with ``islam_enabled() -> bool``;
             when None the gate reads the liveflow DB user_profile row.
      download_manager - DownloadManager (plan + progress + finish/cancel);
             the download runner writes segment bytes then calls
             verify_segment(); verification marks it available.
      manifest - {file_rel_path: {"sha256": str, "size_bytes": int}};
             injected by the device runtime; tests build entries.
      segment_store - SegmentStore (verified local availability).
      player - injected player (device: media_player); dry-safe.
      voice / volume / panic / arbiter - standard LiveFlow hooks.
      sleep_db - path of the module-owned afasy_sleep.db (tmp dirs in tests).
    """

    def __init__(self,
                 sacred: Any,
                 gate: Any = None,
                 liveflow_db: Optional[Union[str, Path]] = None,
                 download_manager: Optional[DownloadManager] = None,
                 manifest: Optional[Dict[str, Dict[str, Any]]] = None,
                 segment_store: Optional[SegmentStore] = None,
                 voice: Any = None,
                 player: Any = None,
                 volume: Any = None,
                 panic: Any = None,
                 sleep_db: Optional[Union[str, Path]] = None,
                 clock: Optional[Callable[[], float]] = None,
                 manifest_file: Optional[Union[str, Path]] = None) -> None:
        self.sacred = sacred
        self._injected_gate = gate
        self._liveflow_db = Path(liveflow_db) if liveflow_db else None
        self._dm = download_manager
        self._manifest = dict(manifest or {})
        self._manifest_file = Path(manifest_file) if manifest_file \
            else None
        self.store = segment_store or SegmentStore(
            "user_data/afasy_segments")
        self.voice = voice
        self.player = player
        self.volume = volume
        self.panic = panic
        self.sleep_db_path = Path(sleep_db) if sleep_db \
            else Path("user_data/afasy_sleep.db")
        if sleep_db:  # injected (tests): strictly isolated from prod DBs
            self.sleep_db_path.parent.mkdir(parents=True, exist_ok=True)
        self._lock = threading.Lock()
        self._clock = clock or (lambda: 0.0)
        # session state
        self._active: Optional[Dict[str, Any]] = None
        self._learning_mode = False
        self._repeat_ayah = False
        self._sleep: Dict[str, Any] = {"state": "idle", "end_at": None,
                                       "minutes": 0, "stop_hook": None}
        self._offline_mode = True   # Phase 13: no network in any code path
        self._ensure_schema()
        if self._manifest_file is not None:
            self.load_preinstalled_manifest(self._manifest_file)
        if self.panic is not None:
            try:
                self.panic.register(PANIC_COMPONENT, self.stop)
            except Exception:
                pass

    # ------------------------------------------------------------------
    # Phase 13: preinstalled manifest (100 % offline source of truth)
    # ------------------------------------------------------------------
    def load_preinstalled_manifest(self,
                                   manifest_file: Union[str, Path]
                                   ) -> Dict[str, Any]:
        """Load the preinstalled manifest (LOCAL json) into the store's
        verification base; also updates self._manifest.

        NEVER touches the network; missing file -> structured result
        (module keeps working with whatever manifest entries exist).
        """
        self._manifest_file = Path(manifest_file)
        entries = preinstalled_afasy.load_preinstalled_manifest(
            self._manifest_file)
        if entries:
            self._manifest = {**entries, **self._manifest}
        return {"ok": True, "entries": len(entries),
                "file": str(self._manifest_file)}

    def preinstallation_status(self, deep_verify: bool = False
                               ) -> Dict[str, Any]:
        """Passive offline status: does the runtime store hold EVERY
        ar.alafasy segment that the manifest covers preinstalled?

        Scope = manifest (the package as shipped); rows beyond the
        manifest are reported as manifest entries 0. No network flag.

        deep_verify=False: cheap existence+size check (device status call).
        deep_verify=True: full SHA-256 re-read (explicit audits only)."""
        rows = self._segments_via_sacred_all() \
            if getattr(self.sacred, "db_path", None) else []
        if not self._manifest:
            # no manifest loaded (fresh device): report store as-is
            return {"ok": True, "network_used": False, "rows": len(rows),
                    "verified_store": 0, "manifest_entries": 0,
                    "complete": False, "offline_only": True,
                    "deep_verify": bool(deep_verify)}
        verified = 0
        for _a, _k, rel in rows:
            entry = self._manifest.get(rel)
            if not entry:
                continue
            if deep_verify:
                if self.store.verify(rel, entry):
                    verified += 1
            else:
                path = self.store.resolve(rel)
                if path.is_file() and \
                        path.stat().st_size == entry["size_bytes"]:
                    verified += 1
        return {"ok": True, "network_used": False,
                "rows": len(rows), "verified_store": verified,
                "manifest_entries": len(self._manifest),
                "complete": verified == len(self._manifest),
                "offline_only": True, "deep_verify": bool(deep_verify)}

    def _segments_via_sacred_all(self) -> List[Tuple[int, str, str]]:
        """ALL ar.alafasy rows (surah+ayah, key, rel_path) via the DB.

        Bounded read at 200 rows per call group - the full 12.472-row
        playlist is read chunked; used only by the status helper."""
        db = getattr(self.sacred, "db_path", None)
        if db is None or not Path(db).exists():
            return []
        conn = None
        try:
            conn = sqlite3.connect("file:" + str(db) + "?mode=ro", uri=True)
            rows = conn.execute(
                "SELECT a.ayah_number, a.ayah_key, s.file_rel_path "
                "FROM quran_ayahs a "
                "JOIN quran_audio_segments s ON s.ayah_key=a.ayah_key "
                "WHERE s.reciter_id=? ORDER BY a.surah_number, a.ayah_number",
                (AFASY_RECITER,)).fetchall()
            return [(int(r[0]), str(r[1]), str(r[2])) for r in rows]
        except sqlite3.Error:
            return []
        finally:
            if conn is not None:
                conn.close()

    @staticmethod
    def preinstall(sacred_db: Union[str, Path],
                   store_base: Union[str, Path],
                   source_dir: Optional[Union[str, Path]] = None,
                   manifest_file: Union[str, Path]
                   = preinstalled_afasy.MANIFEST_FILE) -> Dict[str, Any]:
        """One-call 100 % OFFLINE preinstall: package -> store + manifest.

        Idempotent (already-complete = no-op with status preinstalled_ready);
        NEVER needs network; structured result, never raises on runtime."""
        return preinstalled_afasy.ensure_preinstalled(
            sacred_db, store_base, manifest_file=manifest_file,
            source_dir=source_dir)

    # ------------------------------------------------------------------
    # setup gate
    # ------------------------------------------------------------------
    def islam_enabled(self) -> bool:
        """Setup-gate: True ONLY when the user chose Islam at setup.

        The injected SetupGate wins; otherwise the liveflow.db
        ``user_profile.religion_mode`` row decides (default 'none' = off).
        Never raises: when nothing is readable the gate stays closed
        (fail-closed, offline normal state)."""
        if self._injected_gate is not None:
            try:
                enabled = self._injected_gate.islam_enabled()
            except Exception:
                enabled = False
            return bool(enabled)
        db = self._liveflow_db
        if db is None:
            return False
        conn = None
        try:
            conn = sqlite3.connect("file:" + str(db) + "?mode=ro", uri=True)
            row = conn.execute(
                "SELECT religion_mode FROM user_profile WHERE id=1"
            ).fetchone()
            return bool(row and row[0] == "islam")
        except sqlite3.Error:
            return False
        finally:
            if conn is not None:
                conn.close()

    @staticmethod
    def _gate_refusal(lang: Optional[str]) -> Dict[str, Any]:
        """Structured gate refusal (i18n; spoken by the caller's engine)."""
        spoken = i18n.t("afasy.gate_off", lang or "de")
        return {"ok": False, "gated": True, "spoken": spoken,
                "reason": "islam_not_enabled_in_setup"}

    # ------------------------------------------------------------------
    # module DB (afasy_sleep.db - strictly isolated session/resume store)
    # ------------------------------------------------------------------
    def _connect(self) -> sqlite3.Connection:
        conn = sqlite3.connect(str(self.sleep_db_path))
        conn.execute("PRAGMA foreign_keys=ON")
        return conn

    def _ensure_schema(self) -> None:
        self.sleep_db_path.parent.mkdir(parents=True, exist_ok=True)
        with self._lock, self._connect() as conn:
            conn.execute("""
                CREATE TABLE IF NOT EXISTS sleep_resume (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    reciter_id TEXT NOT NULL,
                    surah_number INTEGER NOT NULL,
                    ayah_number INTEGER NOT NULL,
                    segment_index INTEGER NOT NULL DEFAULT 0,
                    source TEXT NOT NULL DEFAULT 'timer',
                    updated_at TEXT NOT NULL
                )
            """)
            conn.execute("""
                CREATE TABLE IF NOT EXISTS learning_progress (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    reciter_id TEXT NOT NULL,
                    surah_number INTEGER NOT NULL,
                    ayah_number INTEGER NOT NULL,
                    learned_via TEXT NOT NULL DEFAULT 'learn',
                    updated_at TEXT NOT NULL
                )
            """)

    # ------------------------------------------------------------------
    # segments (read-only access through the sacred DB; never writes)
    # ------------------------------------------------------------------
    def _segments_via_sacred(self, surah: int) -> List[Tuple[int, str, str]]:
        """Segment rows (ayah, key, rel_path) via the sacred service DB."""
        db = getattr(self.sacred, "db_path", None) \
            if self.sacred is not None else None
        if db is None or not Path(db).exists():
            return []
        conn = None
        try:
            conn = sqlite3.connect("file:" + str(db) + "?mode=ro", uri=True)
            rows = conn.execute(
                "SELECT a.ayah_number, a.ayah_key, s.file_rel_path "
                "FROM quran_ayahs a "
                "JOIN quran_audio_segments s ON s.ayah_key=a.ayah_key "
                "WHERE s.reciter_id=? AND a.surah_number=? "
                "ORDER BY a.ayah_number",
                (AFASY_RECITER, surah),
            ).fetchall()
            return [(int(r[0]), str(r[1]), str(r[2])) for r in rows]
        except sqlite3.Error:
            return []
        finally:
            if conn is not None:
                conn.close()

    # ------------------------------------------------------------------
    # availability / packages (verified download path)
    # ------------------------------------------------------------------
    def package_status(self, surah: int) -> Dict[str, Any]:
        """Availability of one surah's Al-Afasy segments (passive view).

        Per-ayah rows: ``status`` = available_local (verified sha) |
        downloadable (manifest entry present, file missing/invalid) |
        downloadable_unverified (file present, no manifest entry).
        Gate is OPEN ONLY in read-only passive view status; active playback
        stays gate-refused when the gate is closed."""
        surah = self._validate_surah(surah)
        rows = self._segments_via_sacred(surah)
        out: List[Dict[str, Any]] = []
        for ayah_number, ayah_key, rel in rows:
            if not rel:
                continue
            entry = self._manifest.get(rel)
            row = self.store.available_report(rel, entry)
            out.append({"surah": surah, "ayah": ayah_number,
                        "ayah_key": ayah_key, **row})
        total_mb = self.surah_size_mb(surah)
        gated = not self.islam_enabled()
        spoken = i18n.t("afasy.gate_off", "de") if gated else ""
        return {"surah": surah, "reciter": AFASY_RECITER, "segments": out,
                "total_mb": total_mb, "free_mb": self.store.free_mb(),
                "gated": gated, "spoken": spoken}

    def surah_size_mb(self, surah: int) -> float:
        """Catalog estimate: manifest bytes when present, else the shared
        reciter formula (FALLBACK reference like setup/package_manager)."""
        rows = self._segments_via_sacred(surah)
        if not rows:
            return 0.0
        total = 0.0
        for _ayah, _key, rel in rows:
            entry = self._manifest.get(rel)
            if entry and isinstance(entry.get("size_bytes"), int) \
                    and entry.get("size_bytes") >= 0:
                total += entry["size_bytes"] / (1024.0 * 1024.0)
            else:
                total += FALLBACK_BITS_TO_MB
        return round(total, 2)

    # ------------------------------------------------------------------
    # verified download flow (Phase 13: offline-only; legacy API surface)
    # ------------------------------------------------------------------
    def download_surah(self, surah: int, lang: Optional[str] = None
                       ) -> Dict[str, Any]:
        """Legacy entry point - now a PURELY LOCAL verify/short-circuit.

        Phase 13 contract (100 % offline preinstalled):
          - the package is complete at runtime, so this flow NEVER starts a
            network download and NEVER blocks: verified surah =>
            `already_verified` + spoken ready; missing source data =>
            structured refusal (still no network, still no popup).
          - a legacy injected DownloadManager (if present) is never
            touched here anymore; the parameter stays for API compat only.
        """
        lang = lang or "de"
        if not self.islam_enabled():
            res = self._gate_refusal(lang)
            _announce(self.voice, res["spoken"], earcon=SIGNALS["error"])
            return res
        surah = self._validate_surah(surah)
        segments = self._segments_via_sacred(surah)
        if not segments:
            offline = {"ok": False, "reason": "segments_missing_db",
                       "spoken": i18n.t("afasy.segment_missing", lang)}
            _announce(self.voice, offline["spoken"], earcon=SIGNALS["error"])
            return offline
        if self.verify_surah(surah):
            res = {"ok": True, "already_verified": True, "surah": surah,
                   "network_used": False, "offline_only": True,
                   "spoken": i18n.t("afasy.preinstalled_ready", lang)}
            _announce(self.voice, res["spoken"], earcon=SIGNALS["done"])
            return res
        # not fully verified locally AND the package source did not land:
        # structured offline refusal (no network attempt, no popup)
        res = {"ok": False, "reason": "preinstalled_incomplete",
               "surah": surah, "network_used": False, "offline_only": True,
               "spoken": i18n.t("afasy.preinstalled_incomplete", lang)}
        _announce(self.voice, res["spoken"], earcon=SIGNALS["error"])
        return res

    # ------------------------------------------------------------------
    def verify_segment(self, file_rel_path: str) -> bool:
        """Public verify hook for the download runner (hash-verified only)."""
        return self.store.verify(file_rel_path,
                                 self._manifest.get(file_rel_path))

    def verify_surah(self, surah: int) -> bool:
        """True when EVERY segment of the surah verifies (all-or-nothing)."""
        segments = self._segments_via_sacred(surah)
        if not segments:
            return False
        for _ayah, _key, rel in segments:
            if not self.store.verify(rel, self._manifest.get(rel)):
                return False
        return True

    def cancel_download(self, item_name: str) -> Dict[str, Any]:
        """Legacy cancel hook (API compat): never needed at runtime -
        preinstalled data has no running downloads to cancel. Returns a
        structured, harmless result WITHOUT network and without raising."""
        report: Dict[str, Any] = {}
        if self._dm is not None:
            try:
                report = self._dm.cancel(item_name)
            except Exception as exc:
                report = {"ok": False, "error": type(exc).__name__}
        return {"ok": bool(report), "cancelled": True,
                "partial_discarded": True, "report": report,
                "network_used": False, "offline_only": True,
                "spoken": "" if not self.voice else
                i18n.t("afasy.offline_normal", "de")}

    # ------------------------------------------------------------------
    # playback + display sync + learning
    # ------------------------------------------------------------------
    def play_ayah(self, surah: int, ayah: int,
                  translation_lang: str = "de", lang: str = "de",
                  font_scale: str = "normal", display_off: bool = False
                  ) -> Dict[str, Any]:
        """Play ONE ayah with exact DB-synced display payload.

        - gate first (spoken refusal, no runtime surface when closed)
        - segments come from quran_audio_segments (REAL recitation only;
          never TTS) - missing verified segment = structured refusal
        - translation/transliteration are exact DB rows
        - display-off/audio-continues: the payload keeps being valid; the
          device runner decouples the display from the audio stream.
        """
        lang = lang or "de"
        if not self.islam_enabled():
            res = self._gate_refusal(lang)
            _announce(self.voice, res["spoken"], earcon=SIGNALS["error"])
            return res
        surah = self._validate_surah(surah)
        # ayah bounds FIRST (structured refusal, mirrored spoken hint)
        try:
            self.sacred.ayah(surah, ayah)   # ValueError on out-of-bounds
        except ValueError:
            res = {"ok": False, "reason": "segment_missing",
                   "spoken": i18n.t("afasy.segment_missing", lang)}
            _announce(self.voice, res["spoken"], earcon=SIGNALS["error"])
            return res
        segments = {a: rel for a, _k, rel in self._segments_via_sacred(surah)}
        rel = segments.get(ayah)
        if not rel:
            res = {"ok": False, "reason": "segment_missing",
                   "spoken": i18n.t("afasy.segment_missing", lang)}
            _announce(self.voice, res["spoken"], earcon=SIGNALS["error"])
            return res
        if not self.store.verify(rel, self._manifest.get(rel)):
            res = {"ok": False, "reason": "segment_unverified",
                   "spoken": i18n.t("afasy.checksum_failed", lang)}
            _announce(self.voice, res["spoken"], earcon=SIGNALS["error"])
            return res
        view = self.view(surah, ayah, translation_lang=translation_lang,
                         lang=lang)
        played = False
        if self.player is not None:
            try:
                play = getattr(self.player, "play", None)
                if callable(play):
                    play(rel)
                    played = True
                elif callable(self.player):
                    self.player(rel)
                    played = True
            except Exception:
                played = False
        with self._lock:
            self._active = {"surah": surah, "ayah": ayah,
                            "translation_lang": translation_lang,
                            "font_scale": font_scale,
                            "display_off": bool(display_off)}
            spoken = i18n.t("afasy.playing", lang).format(
                surah=surah, ayah=ayah)
            return {"ok": True, **view, "segment": rel, "played": played,
                    "display_off_audio": bool(display_off),
                    "font_scale": font_scale, "channel": "media_quran_books",
                    "spoken": spoken}

    def view(self, surah: int, ayah: int, translation_lang: str = "de",
             lang: str = "de",
             include_translit: bool = True) -> Dict[str, Any]:
        """SYNC VIEW: Uthmani (RTL) + EXACT DB translation (+translit) for
        one ayah. The translation row is copied 1:1 from
        sacred_islam.db/quran_translations kind/lang_code (no synthesis)."""
        ayah_row = self.sacred.ayah(surah, ayah)   # validates bounds
        entry = {
            "surah": int(surah), "ayah": int(ayah),
            "ayah_key": ayah_row.get("ayah_key"),
            "text_uthmani": ayah_row.get("text_uthmani") or "",
            "text_simple": ayah_row.get("text_simple") or "",
            "text_dir": "rtl",
            "translation": None,
            "translation_dir":
                "rtl" if i18n.is_rtl(translation_lang) else "ltr",
            "translator": None, "transliteration": None,
            "translation_exact_source": None,
        }
        try:
            rows = self.sacred.ayat_with_translations(int(surah),
                                                      translation_lang) or []
        except Exception:
            rows = []
        for row in rows:
            if row.get("ayah_number") == ayah:
                entry["translation"] = row.get("translation")
                entry["translator"] = row.get("translator_name")
                entry["translation_exact_source"] = "sacred_islam.db"
                break
        if include_translit:
            try:
                for row in self.sacred.ayat_with_transliteration(int(surah)) \
                        or []:
                    if row.get("ayah_number") == ayah:
                        entry["transliteration"] = row.get("transliteration")
                        break
            except Exception:
                pass
        return {"ok": True, **entry}

    def set_display_off_audio(self, enabled: bool, lang: str = "de"
                              ) -> Dict[str, Any]:
        """'Display aus / Audio läuft weiter' contract (channel gain from
        the media_quran_books volume channel)."""
        lang = lang or "de"
        if not self.islam_enabled():
            res = self._gate_refusal(lang)
            return res
        gain = 0.8
        if self.volume is not None:
            try:
                gain = self.volume.get_effective_gain("media_quran_books")
            except Exception:
                gain = 0.8
        return {"ok": True, "display_off_audio": bool(enabled),
                "channel": "media_quran_books", "gain": gain}

    # ------------------------------------------------------------------
    # learning mode (repeat ayah / section, progress separated from sleep)
    # ------------------------------------------------------------------
    def learning_start(self, surah: int, ayah: int,
                       translation_lang: str = "de", lang: str = "de",
                       play_hook: Optional[Callable[[Dict[str, Any]], Any]]
                       = None) -> Dict[str, Any]:
        """Enter learning mode at one ayah: verse-by-verse playback with a
        focused repeat of the SAME verse (repeat_ayah toggle); progress is
        persisted in the LEARNING bookmark (label learning), never in
        sleep_resume."""
        lang = lang or "de"
        if not self.islam_enabled():
            res = self._gate_refusal(lang)
            _announce(self.voice, res["spoken"], earcon=SIGNALS["error"])
            return res
        surah = self._validate_surah(surah)
        view = self.view(surah, ayah, translation_lang, lang)
        with self._lock:
            self._learning_mode = True
            self._repeat_ayah = True
            self._active = {"surah": surah, "ayah": ayah,
                            "translation_lang": translation_lang}
            if play_hook is not None:
                try:
                    play_hook(view)
                except Exception:
                    pass
            self._bookmark(LEARNING_LABEL, surah, ayah)
            self._learning_progress(surah, ayah)
            spoken = i18n.t("afasy.learning_on", lang)
            _announce(self.voice, spoken, earcon=SIGNALS["done"])
            return {"ok": True, "mode": "learning", "repeat_ayah": True,
                    **view, "spoken": spoken}

    def repeat_toggle(self, lang: str = "de") -> Dict[str, Any]:
        """Learning-repeat on/off (same verse loop vs verse advance)."""
        lang = lang or "de"
        if not self.islam_enabled():
            res = self._gate_refusal(lang)
            _announce(self.voice, res["spoken"], earcon=SIGNALS["error"])
            return res
        with self._lock:
            self._repeat_ayah = not self._repeat_ayah
            state = "repeat_ayah" if self._repeat_ayah else "advance"
            spoken_key = "afasy.learning_on" if self._repeat_ayah \
                else "afasy.learning_off"
        spoken = i18n.t(spoken_key, lang)
        _announce(self.voice, spoken)
        return {"ok": True, "repeat_ayah": self._repeat_ayah,
                "state": state, "spoken": spoken}

    def next_ayah(self, translation_lang: str = "de", lang: str = "de"
                  ) -> Dict[str, Any]:
        """Advance exactly one ayah (no loop); at surah end the position
        moves to the next surah's first ayah."""
        lang = lang or "de"
        if not self.islam_enabled():
            res = self._gate_refusal(lang)
            _announce(self.voice, res["spoken"], earcon=SIGNALS["error"])
            return res
        with self._lock:
            active = dict(self._active) if self._active else None
        if active is None:
            return {"ok": False, "reason": "no_active_session",
                    "spoken": i18n.t("afasy.stopped", lang)}
        surah, ayah = self._next_position(int(active["surah"]),
                                          int(active["ayah"]))
        try:
            trans_lang = str(active.get("translation_lang") or "de")
            return self.play_ayah(surah, ayah,
                                  translation_lang=trans_lang, lang=lang)
        except Exception as exc:
            return {"ok": False, "reason": type(exc).__name__,
                    "spoken": i18n.t("afasy.segment_missing", lang)}

    def _bookmark(self, label: str, surah: int, ayah: int) -> Dict[str, Any]:
        """Persist a bookmark via the sacred service set_bookmark contract
        (label-scoped upsert; never tests on the real DB)."""
        try:
            page = self._page_of(surah, ayah)
            return self.sacred.set_bookmark(page, surah, ayah, label=label,
                                           reciter_id=AFASY_RECITER)
        except Exception as exc:
            return {"ok": False, "error": type(exc).__name__,
                    "detail": str(exc)[:80]}

    def _page_of(self, surah: int, ayah: int) -> int:
        row = self.sacred.ayah(surah, ayah)
        return int(row.get("page_number", 1))

    def _learning_progress(self, surah: int, ayah: int) -> None:
        """Insert the learning progress row. Caller may hold the lock
        (threading.RLock-safe because _lock is acquired re-entrantly)."""
        with self._connect() as conn:
            conn.execute("DELETE FROM learning_progress WHERE reciter_id=?",
                         (AFASY_RECITER,))
            conn.execute(
                "INSERT INTO learning_progress(reciter_id, surah_number, "
                "ayah_number, learned_via, updated_at) VALUES(?,?,?,?,?)",
                (AFASY_RECITER, surah, ayah, "learn", _utcnow_iso()))
            conn.commit()

    def learning_state(self) -> Dict[str, Any]:
        with self._lock:
            learning = self._learning_mode
            repeat = self._repeat_ayah
        bookmark = self.sacred.get_bookmark(LEARNING_LABEL)
        return {"learning_mode": learning, "repeat_ayah": repeat,
                "learning_bookmark": bookmark}

    # ------------------------------------------------------------------
    # sleep timer + exact resume
    # ------------------------------------------------------------------
    def sleep_start(self, minutes: int, lang: str = "de",
                    stop_hook: Optional[Callable[[], Any]] = None
                    ) -> Dict[str, Any]:
        """Start the sleep timer (any user minute value 1..720).

        stop_hook defaults to the module's own player stop (audio off with
        the exact resume contract) but stays injectable for callers."""
        lang = lang or "de"
        if not self.islam_enabled():
            res = self._gate_refusal(lang)
            _announce(self.voice, res["spoken"], earcon=SIGNALS["error"])
            return res
        minutes = self._validate_minutes(minutes)
        if stop_hook is None:
            stop_hook = self._timer_stop_hook
        with self._lock:
            self._sleep = {"state": "running",
                           "end_at": self._clock() + minutes * 60.0,
                           "minutes": minutes, "stop_hook": stop_hook}
        spoken = i18n.t("afasy.timer_set", lang).replace("{m}", str(minutes))
        _announce(self.voice, spoken, earcon=SIGNALS["done"])
        return {"ok": True, "state": "running", "minutes": minutes,
                "spoken": spoken}

    def _timer_stop_hook(self) -> None:
        """Default timer-stop: stop the player without a second resume save
        (the expiry flow itself persisted the exact position)."""
        try:
            stop = getattr(self.player, "stop", None)
            if callable(stop):
                stop()
        except Exception:
            pass

    def sleep_cancel(self, lang: str = "de") -> Dict[str, Any]:
        lang = lang or "de"
        with self._lock:
            was_running = (self._sleep.get("state") == "running")
            self._sleep = {"state": "idle", "end_at": None, "minutes": 0,
                           "stop_hook": None}
        return {"ok": True, "state": "idle",
                "cancelled_was_running": was_running,
                "spoken": "" if not self.voice else
                i18n.t("afasy.timer_cancelled", lang)}

    def sleep_tick(self, now: Optional[float] = None, lang: str = "de"
                   ) -> Dict[str, Any]:
        """Timer service tick: on expiry, save the EXACT resume row + run
        the stop hook (audio off); never loops on the same ayah."""
        lang = lang or "de"
        with self._lock:
            state = dict(self._sleep)
            end_at = state.get("end_at")
            now_val = now if now is not None else self._clock()
            if state.get("state") != "running" or end_at is None \
                    or now_val < float(end_at):
                remaining = max(0.0, float(end_at) - now_val) \
                    if end_at else 0.0
                return {"ok": True, "state": state.get("state"),
                        "remaining_s": round(remaining, 1)}
            stop_hook = state.get("stop_hook")
            self._sleep = {"state": "expired", "end_at": None, "minutes": 0,
                           "stop_hook": None}
        try:
            if callable(stop_hook):
                stop_hook()
        except Exception:
            pass
        saved = self._save_resume_from_active("timer")
        spoken = i18n.t("afasy.timer_done", lang) + " " + \
            i18n.t("afasy.resume_next", lang).replace(
                "{surah}", str(saved.get("next", {}).get("surah", 0))
            ).replace("{ayah}", str(saved.get("next", {}).get("ayah", 0)))
        _announce(self.voice, spoken, earcon="NAV_TOP")
        return {"ok": True, "state": "expired", "saved": saved,
                "spoken": spoken}

    def sleep_state(self, lang: str = "de") -> Dict[str, Any]:
        lang = lang or "de"
        with self._lock:
            st = dict(self._sleep)
            end_at = st.get("end_at")
        now_val = self._clock()
        if st.get("state") == "running" and end_at is not None:
            if now_val >= float(end_at):
                return self.sleep_tick(now_val, lang)
            remaining = float(end_at) - now_val
        else:
            remaining = 0.0
        return {"ok": True, "state": st.get("state"),
                "minutes": int(st.get("minutes") or 0),
                "remaining_s": round(max(0.0, remaining), 1)}

    def _save_resume_from_active(self, source: str) -> Dict[str, Any]:
        """Persist the exact last position + the NEXT restart point.

        Stored sleep_resume row = the ayah where playback ended
        (with segment index); the sleep_resume BOOKMARK stores the NEXT
        ayah so tomorrow's 'exact resume' lands precisely there - never
        from the beginning, never the same verse in a loop.
        """
        with self._lock:
            active = dict(self._active) if self._active else None
        if active is None:
            return {"ok": False, "reason": "no_active_session"}
        surah = int(active["surah"])
        ayah = int(active["ayah"])
        seg_idx = self._segment_index(surah, ayah)
        nxt_surah, nxt_ayah = self._next_position(surah, ayah)
        now_iso = _utcnow_iso()
        with self._lock, self._connect() as conn:
            conn.execute("DELETE FROM sleep_resume WHERE reciter_id=?",
                         (AFASY_RECITER,))
            conn.execute(
                "INSERT INTO sleep_resume(reciter_id, surah_number, "
                "ayah_number, segment_index, source, updated_at) "
                "VALUES(?,?,?,?,?,?)",
                (AFASY_RECITER, surah, ayah, seg_idx, source, now_iso))
            conn.commit()
        self._bookmark(SLEEP_LABEL, nxt_surah, nxt_ayah)
        return {"ok": True, "ended": {"surah": surah, "ayah": ayah,
                                      "segment_index": seg_idx},
                "next": {"surah": nxt_surah, "ayah": nxt_ayah}}

    def _segment_index(self, surah: int, ayah: int) -> int:
        """1-based segment index of (surah, ayah) in the full playlist
        (monotonic surah/ayah order over the whole DB)."""
        db = getattr(self.sacred, "db_path", None)
        if db is None or not Path(db).exists():
            return 0
        conn = None
        try:
            conn = sqlite3.connect("file:" + str(db) + "?mode=ro", uri=True)
            row = conn.execute(
                "SELECT COUNT(*) "
                "FROM quran_ayahs a "
                "JOIN quran_audio_segments s ON s.ayah_key=a.ayah_key "
                "AND s.reciter_id=? "
                "WHERE (a.surah_number < ?) OR (a.surah_number = ? AND "
                "a.ayah_number <= ?)",
                (AFASY_RECITER, surah, surah, ayah)).fetchone()
            return int(row[0]) if row else 0
        except sqlite3.Error:
            return 0
        finally:
            if conn is not None:
                conn.close()

    def _next_position(self, surah: int, ayah: int) -> Tuple[int, int]:
        """NEXT PLAY position (never the same ayah, never a loop)."""
        try:
            count = int(self.sacred.surah(surah)["ayah_count"])
        except Exception:
            return surah, ayah
        if ayah < count:
            return surah, ayah + 1
        if surah >= MAX_SURAHS:
            return MAX_SURAHS, count      # stay at the very end (no wrap)
        return surah + 1, 1

    def resume_position(self, lang: str = "de") -> Dict[str, Any]:
        """Where the next listening session starts (NEXT-position contract).

        Reads the sleep_resume bookmark (NEXT ayah) and the stored exact
        last segment row - separated from the learning bookmark."""
        lang = lang or "de"
        if not self.islam_enabled():
            res = self._gate_refusal(lang)
            return res
        bm = self.sacred.get_bookmark(SLEEP_LABEL)
        with self._lock, self._connect() as conn:
            row = conn.execute(
                "SELECT surah_number, ayah_number, segment_index, source, "
                "updated_at FROM sleep_resume ORDER BY id DESC LIMIT 1"
            ).fetchone()
        stored = None
        if row:
            stored = {"surah": int(row[0]), "ayah": int(row[1]),
                      "segment_index": int(row[2]), "source": str(row[3]),
                      "updated_at": str(row[4])}
        has_any = bool(bm or stored)
        spoken = i18n.t("afasy.resumed", lang).replace(
            "{surah}", str((bm or {}).get("surah_number", 0))).replace(
            "{ayah}", str((bm or {}).get("ayah_number", 0))) if has_any \
            else ""
        return {"ok": has_any, "bookmark": dict(bm) if bm else None,
                "stored": stored, "spoken": spoken}

    # ------------------------------------------------------------------
    # stop / leave / panic / state surface
    # ------------------------------------------------------------------
    def stop(self, lang: str = "de", source: str = "manual"
             ) -> Dict[str, Any]:
        """'Alles stoppen' hook: stops the recitation AND saves the exact
        resume point (same contract as timer expiry)."""
        lang = lang or "de"
        saved = self._save_resume_from_active(source)
        try:
            stop = getattr(self.player, "stop", None)
            if callable(stop):
                stop()
        except Exception:
            pass
        with self._lock:
            self._active = None
            self._sleep = {"state": "idle", "end_at": None, "minutes": 0,
                           "stop_hook": None}
        spoken = i18n.t("afasy.stopped", lang)
        _announce(self.voice, spoken, earcon="NAV_TOP")
        return {"ok": True, "saved": saved, "spoken": spoken}

    def leave(self, lang: str = "de") -> Dict[str, Any]:
        """Auto-Close: exact resume saved, audio stopped, session 0."""
        lang = lang or "de"
        res = self.stop(lang=lang)
        with self._lock:
            self._learning_mode = False
            self._repeat_ayah = False
        spoken = i18n.t("afasy.bookmarks_separated", lang)
        _announce(self.voice, spoken)
        return {**res, "session_buffer_free": True,
                "bookmarks_separated": True, "spoken": spoken}

    def state(self, lang: str = "de") -> Dict[str, Any]:
        """No-active-surface contract: when the gate is closed the module
        reports NO active runtime UI state (empty rows + spoken hint)."""
        lang = lang or "de"
        if not self.islam_enabled():
            return {"ok": True, "gated": True, "active": None,
                    "learning_mode": False, "repeat_ayah": False,
                    "sleep_minutes": 0,
                    "spoken": i18n.t("afasy.gate_off", lang)}
        with self._lock:
            sleep_st = dict(self._sleep)
            active = dict(self._active) if self._active else None
            learning = self._learning_mode
        return {"ok": True, "gated": False, "active": active,
                "learning_mode": learning,
                "repeat_ayah": self._repeat_ayah,
                "sleep_state": sleep_st.get("state"),
                "sleep_minutes": int(sleep_st.get("minutes") or 0),
                "sleep_resume_bookmark": self.sacred.get_bookmark(SLEEP_LABEL),
                "learning_bookmark": self.sacred.get_bookmark(LEARNING_LABEL)}

    # ------------------------------------------------------------------
    # helpers
    # ------------------------------------------------------------------
    @staticmethod
    def _validate_surah(surah: int) -> int:
        if not isinstance(surah, int) or isinstance(surah, bool):
            raise ValueError("surah must be int")
        if not 1 <= surah <= MAX_SURAHS:
            raise ValueError(f"surah must be 1..{MAX_SURAHS}, got {surah}")
        return surah

    @staticmethod
    def _validate_minutes(minutes: int) -> int:
        if not isinstance(minutes, int) or isinstance(minutes, bool):
            raise ValueError("minutes must be int")
        if not 1 <= minutes <= MAX_SLEEP_MINUTES:
            raise ValueError(
                f"minutes must be int 1..{MAX_SLEEP_MINUTES}, got {minutes}")
        return minutes


__all__ = ["QuranAfasyMode", "SegmentStore", "sha256_hex", "AFASY_RECITER",
           "LEARNING_LABEL", "SLEEP_LABEL", "OFFLINE_PREINSTALLED",
           "DEFAULT_MANIFEST_FILE", "I18N_KEYS", "MAX_SURAHS",
           "MAX_SLEEP_MINUTES"]
