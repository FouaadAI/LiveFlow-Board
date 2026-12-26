"""Mic capture / playback via ALSA (aplay) on the Pi, sounddevice on dev machines."""
from __future__ import annotations

import logging
import queue
import shutil
import subprocess
from types import TracebackType
from typing import Callable

log = logging.getLogger("liveflow.audio")


def aplay_available() -> bool:
    return shutil.which("aplay") is not None


def arecord_available() -> bool:
    return shutil.which("arecord") is not None


def list_capture_devices() -> list[str]:
    """arecord -l output lines, e.g. 'card 1: Codec [USB Audio CODEC]'."""
    if not arecord_available():
        return []
    try:
        proc = subprocess.run(["arecord", "-l"], capture_output=True, text=True, check=False)
    except OSError as exc:
        log.error("arecord -l fehlgeschlagen: %s", exc)
        return []
    return [line.strip() for line in (proc.stdout or "").splitlines() if line.strip()]


class AlsaMicWorker:
    """Continuously capture 16 kHz mono S16_LE frames with arecord, push into a queue.

    Runs `arecord` as subprocess (reliable on the Pi); callback receives int16
    frames of frame_samples length. Works without numpy.
    """

    def __init__(
        self,
        sample_rate: int,
        frame_samples: int,
        device: str | None = None,
        on_frame: Callable[[bytes], None] | None = None,
    ):
        if sample_rate <= 0:
            raise ValueError("sample_rate must be positive")
        self.sample_rate = sample_rate
        self.frame_bytes = frame_samples * 2      # S16_LE mono
        self.device = device or "default"
        self.on_frame = on_frame or (lambda data: None)
        self.proc: subprocess.Popen | None = None
        self.enabled = False

    def start(self) -> bool:
        cmd = ["arecord", "-q", "-D", self.device, "-f", "S16_LE", "-r",
               str(self.sample_rate), "-c", "1", "-t", "raw"]
        try:
            self.proc = subprocess.Popen(
                cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL
            )
        except OSError as exc:
            log.error("Mikrofon (arecord) konnte nicht gestartet werden: %s", exc)
            return False
        self.enabled = True
        return True

    def read_frames(self) -> int:
        """Blocking: read available frames and push to callback. Call in a loop."""
        if self.proc is None or self.proc.stdout is None:
            return 0
        count = 0
        while True:
            data = self.proc.stdout.read(self.frame_bytes)
            if not data:
                break
            self.on_frame(data)
            count += 1
        return count

    def stop(self) -> None:
        self.enabled = False
        if self.proc is not None:
            try:
                self.proc.terminate()
                self.proc.wait(timeout=3)
            except Exception:
                try:
                    self.proc.kill()
                except Exception:
                    pass
            self.proc = None
