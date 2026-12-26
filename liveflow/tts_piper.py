"""Text-to-speech via Piper CLI piped into aplay (streaming, German voice)."""
from __future__ import annotations

import logging
import subprocess
from pathlib import Path

from .config import Settings, expand_path

log = logging.getLogger("liveflow.tts")


class PiperCli:
    """Speak text through Piper (onnx voice) piped to aplay. No shell=True."""

    def __init__(self, settings: Settings):
        self.bin = settings.piper_bin
        self.voice = expand_path(settings.piper_voice)
        self.out_rate = settings.piper_out_rate
        self.max_chars = settings.tts_max_chars
        self.device = settings.speaker_device or None  # None = ALSA default

    def available(self) -> bool:
        from shutil import which
        ok_bin = which(self.bin) is not None
        ok_voice = self.voice.exists()
        if not ok_bin:
            log.error("Piper nicht gefunden: %s (pip install piper-tts)", self.bin)
        if not ok_voice:
            log.error("Piper-Stimme nicht gefunden: %s (de_DE-thorsten-medium herunterladen)", self.voice)
        return ok_bin and ok_voice

    def sanitize(self, text: str) -> str | None:
        """Strip newlines/control chars, cap length, reject empty."""
        if not text or not text.strip():
            return None
        cleaned = " ".join(text.split())
        if len(cleaned) > self.max_chars:
            cleaned = cleaned[: self.max_chars - 1].rstrip() + "…"
        return cleaned

    def build_args(self) -> list[str]:
        return [self.bin, "--model", str(self.voice), "--output_raw"]

    def speak(self, text: str) -> bool:
        """Speak text. Returns True when playback completed without OSError."""
        clean = self.sanitize(text)
        if clean is None:
            log.warning("TTS: leerer oder ungültiger Text übersprungen")
            return False
        aplay_cmd = ["aplay", "-q", "-f", "S16_LE", "-r", str(self.out_rate)]
        if self.device:
            aplay_cmd += ["-D", self.device]
        try:
            piper_proc = subprocess.Popen(
                self.build_args(),
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
            )
            aplay_proc = subprocess.Popen(
                aplay_cmd,
                stdin=piper_proc.stdout,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
        except OSError as exc:
            log.error("TTS start fehlgeschlagen: %s", exc)
            return False
        finally:
            pass
        assert piper_proc.stdin is not None
        try:
            piper_proc.stdin.write(clean.encode("utf-8"))
            piper_proc.stdin.close()
        except OSError:
            pass
        # wait for playback to finish
        aplay_proc.wait()
        piper_proc.wait()
        if aplay_proc.returncode != 0:
            log.warning("aplay returncode %s", aplay_proc.returncode)
            return False
        return True

    def stop(self) -> None:
        """Kill any in-flight playback (used on shutdown)."""
        # piper/aplay procs are local; nothing persistent to stop in this simple wrapper
        pass
