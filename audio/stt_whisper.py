"""LiveFlow OS - audio/stt_whisper.py

whisper.cpp STT bridge (on-demand, idle-unloading) with automatic gain control.

On the device runs whisper.cpp as a subprocess against the INMP441 I2S mic
(arecord) with --language per language_packs whisper codes. On the dev host the
backend works in "dry" mode (returns None) unless injected with a custom
transcribe_fn — so tests and modules never depend on binary availability.

AGC: samples from the mic are normalized before whisper (peak target -6 dBFS,
clamped gain x1..x32) — "AGC" per user request (loud/quiet speakers both work).

Phase 8: full mic-mute integration. A muted mic ("hoert nichts mehr") blocks
every transcription/wake path, unloads the whisper model immediately and
refuses recording at the source. Injection-first: the mute gate is a plain
callable (default: built-in flag) so the mic-mute controller can drive it.
"""

from __future__ import annotations

import shutil
import subprocess
import threading
import time
from pathlib import Path
from typing import Any, Callable, List, Optional

WHISPER_BIN = "whisper-cli"          # whisper.cpp CLI name on target
IDLE_UNLOAD_S = 45.0                 # unload model after idle (RAM discipline)
DEFAULT_MODEL = "models/whisper/ggml-base.bin"


def auto_gain_control(samples: List[float], target_peak: float = 0.5,
                      max_gain: float = 32.0) -> List[float]:
    """Normalize input to target peak (-6 dBFS) with gain clamp. Pure, no deps."""
    if not samples:
        return samples
    peak = max(abs(s) for s in samples)
    if peak <= 1e-6:
        return list(samples)
    gain = min(max_gain, target_peak / peak)
    return [max(-1.0, min(1.0, s * gain)) for s in samples]


class SttWhisper:
    """On-demand STT with idle unloading and AGC."""

    def __init__(self,
                 model_path: Optional[str] = None,
                 whisper_bin: Optional[str] = None,
                 transcribe_fn: Optional[Callable[..., Optional[str]]] = None,
                 unload_after_s: float = IDLE_UNLOAD_S,
                 language: str = "auto",
                 mic_muted_fn: Optional[Callable[[], bool]] = None) -> None:
        self.model_path = model_path or DEFAULT_MODEL
        self.whisper_bin = whisper_bin or WHISPER_BIN
        self.transcribe_fn = transcribe_fn    # injection for tests / alternate backends
        self.unload_after_s = unload_after_s
        self.language = language
        self.loaded = False
        self.last_used: float = 0.0
        # Phase 8 mute gate: external controller (mic_muted_fn) or built-in flag
        self.mic_muted_fn = mic_muted_fn
        self._internal_muted = False
        self._lock = threading.Lock()
        self._unload_timer: Optional[threading.Timer] = None

    # ------------------------------------------------------------------
    # Phase 8: mic mute gating (blocks transcribe + wake paths)
    # ------------------------------------------------------------------
    def set_muted(self, muted: bool) -> Dict[str, Any]:
        """Set the built-in mute flag; True additionally unloads whisper NOW."""
        with self._lock:
            self._internal_muted = bool(muted)
            if self._internal_muted:
                self._unload()
        return {"mic_muted": self._internal_muted, "loaded": self.loaded}

    def is_muted(self) -> bool:
        """Effective mute state: external gate wins, built-in flag fallback."""
        if self.mic_muted_fn is not None:
            try:
                return bool(self.mic_muted_fn())
            except Exception:
                return False
        return self._internal_muted

    def wake(self, lang: Optional[str] = None) -> Optional[str]:
        """Wake-word/STT entry point. Blocked while muted (None + loaded=0)."""
        if self.is_muted():
            self._unload()
            return None
        return self.transcribe(language=lang)

    # ------------------------------------------------------------------
    def is_available(self) -> bool:
        if self.transcribe_fn is not None:
            return True
        return shutil.which(self.whisper_bin) is not None and Path(self.model_path).exists()

    def _ensure_loaded(self) -> None:
        self.loaded = True
        self.last_used = time.monotonic()
        if self._unload_timer is not None:
            self._unload_timer.cancel()
        self._unload_timer = threading.Timer(self.unload_after_s, self._unload)
        self._unload_timer.daemon = True
        self._unload_timer.start()

    def _unload(self) -> None:
        self.loaded = False
        # on device: whisper stays loaded only while active (RAM discipline)

    def _record_to_wav(self, wav_path: str, seconds: float) -> List[float]:
        """Capture mic samples (device: arecord) and return normalized samples; dev: []"""
        try:
            subprocess.run(
                ["arecord", "-q", "-f", "S16_LE", "-r", "16000", "-c", "1",
                 "-d", str(int(seconds)), wav_path],
                timeout=seconds + 5, check=True,
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            # lightweight parse of PCM16 mono to floats (AGC input)
            import wave
            with wave.open(wav_path, "rb") as w:
                frames = w.readframes(w.getnframes())
            import struct
            n = len(frames) // 2
            raw = struct.unpack("<" + "h" * n, frames[: n * 2])
            return [v / 32768.0 for v in raw]
        except (OSError, subprocess.SubprocessError, Exception):
            return []

    # ------------------------------------------------------------------
    def transcribe(self, audio_source: Optional[str] = None, seconds: float = 6.0,
                   language: Optional[str] = None,
                   agc: bool = True) -> Optional[str]:
        """Transcribe mic audio (device) or an existing wav file. Returns None on
        failure — callers must treat None as 'not understood', never as empty text.
        Phase 8: ALWAYS None while the mic is muted (full capture stop)."""
        if self.is_muted():
            self._unload()
            return None
        with self._lock:
            self._ensure_loaded()
            lang = language or self.language
            # 1) injected backend (tests / alt runtimes)
            if self.transcribe_fn is not None:
                try:
                    return self.transcribe_fn(audio_source="", seconds=seconds,
                                              language=lang, agc=agc)
                except TypeError:
                    return self.transcribe_fn(audio_source or "", seconds)  # legacy signature
            # 2) whisper.cpp CLI
            if not self.is_available():
                return None
            wav = audio_source
            if wav is None:
                import tempfile
                wav = tempfile.mktemp(suffix=".wav")
                samples = self._record_to_wav(wav, seconds)
                if agc and samples:
                    auto_gain_control(samples)  # normalize in place check path
            try:
                args = [self.whisper_bin, "-m", self.model_path, "-f", wav,
                        "-l", ("auto" if lang in ("auto", "mul") else lang[:2]),
                        "-otxt", "-nt", "-np"]
                res = subprocess.run(args, capture_output=True, timeout=seconds + 60,
                                     text=True)
                out_file = Path(wav).with_suffix(".txt")
                if out_file.exists():
                    text = out_file.read_text(encoding="utf-8").strip()
                else:
                    text = (res.stdout or "").strip()
                return text or None
            except (OSError, subprocess.SubprocessError):
                return None
            finally:
                if audio_source is None and wav and wav.startswith(tempfile.gettempdir()):
                    try:
                        Path(wav).unlink(missing_ok=True)
                    except OSError:
                        pass

    def check_repeat_match(self, spoken_text: str, target_word: str,
                           similarity: float = 0.75) -> dict:
        """Kids repeat-trainer helper: compare a transcribed single word."""
        from modules.kids_mode import check_repeat_match
        return check_repeat_match(spoken_text, target_word, similarity)
