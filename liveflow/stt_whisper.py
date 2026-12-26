"""Speech-to-text via whisper.cpp subprocess (file mode)."""
from __future__ import annotations

import logging
import subprocess
import tempfile
import wave
from pathlib import Path

import numpy as np

from .config import Settings, expand_path

log = logging.getLogger("liveflow.stt")


class UtteranceWavWriter:
    """Write int16 samples to a 16-bit mono WAV file."""

    def __init__(self, sample_rate: int):
        self.sample_rate = sample_rate

    def write(self, samples: np.ndarray) -> Path:
        fd, path = tempfile.mkstemp(prefix="liveflow_", suffix=".wav")
        with wave.open(path, "wb") as wf:
            wf.setnchannels(1)
            wf.setsampwidth(2)
            wf.setframerate(self.sample_rate)
            wf.writeframes(np.asarray(samples, dtype=np.int16).tobytes())
        return Path(path)


class WhisperCli:
    """Thin wrapper around the whisper.cpp CLI binary in file mode."""

    def __init__(self, settings: Settings, timeout: float | None = None):
        self.bin = settings.whisper_bin
        self.model = expand_path(settings.whisper_model)
        self.language = settings.whisper_lang
        self.threads = settings.whisper_threads
        self.timeout = timeout if timeout is not None else settings.stt_timeout_s

    def available(self) -> bool:
        ok_bin = Path(self.bin).exists() or _on_path(self.bin)
        ok_model = self.model.exists()
        if not ok_bin:
            log.error("Whisper-Binear nicht gefunden: %s (whisper.cpp bauen/installieren)", self.bin)
        if not ok_model:
            log.error("Whisper-Modell nicht gefunden: %s (ggml-base.bin herunterladen)", self.model)
        return ok_bin and ok_model

    def build_args(self, wav_path: Path) -> list[str]:
        base = [self.bin, "-m", str(self.model), "-f", str(wav_path),
                "-l", self.language, "-t", str(self.threads), "-nt", "--no-prints"]
        return base

    def transcribe(self, wav_path: Path) -> str | None:
        """Return transcript text or None on error/timeout. Caller must validate path exists."""
        if not wav_path.exists():
            log.error("WAV-Datei fehlt: %s", wav_path)
            return None
        try:
            proc = subprocess.run(
                self.build_args(wav_path),
                capture_output=True,
                text=True,
                timeout=self.timeout,
                check=False,
            )
        except subprocess.TimeoutExpired:
            log.warning("Whisper timeout nach %.0fs", self.timeout)
            return None
        except OSError as exc:
            log.error("Whisper konnte nicht gestartet werden: %s", exc)
            return None
        if proc.returncode != 0:
            log.warning("Whisper returncode %s: %s", proc.returncode, (proc.stderr or "")[:200])
            return None
        text = (proc.stdout or "").strip()
        return text or None


def _on_path(binary: str) -> bool:
    from shutil import which
    return which(binary) is not None
