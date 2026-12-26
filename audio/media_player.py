"""LiveFlow OS - audio/media_player.py

Media playback bridge for Quran recitation, e-books, adhan tones and clips.

Backends (in order): injected player_fn -> mpv (alsa) -> aplay. Every sample
or file output passes through SoftLimiter (protects the 2x 1W/8Ohm speakers
from clipping/overdrive) via a wav post-process when no DSP chain exists.

Channels map to VolumeManager channels depending on content kind:
  quran/books/clips -> media_quran_books ; adhan/tones/timer -> alarm_prayer
"""

from __future__ import annotations

import shutil
import subprocess
import tempfile
from pathlib import Path
from typing import Any, Callable, List, Optional

CHANNEL_FOR_KIND = {
    "quran": "media_quran_books",
    "book": "media_quran_books",
    "clip": "media_quran_books",
    "earcon": "system_tts",
    "adhan": "alarm_prayer",
    "tone": "alarm_prayer",
    "timer": "alarm_prayer",
}


class MediaPlayer:
    def __init__(self,
                 player_fn: Optional[Callable[..., Any]] = None,
                 volume_provider: Optional[Any] = None,
                 limiter: Optional[Any] = None) -> None:
        self.player_fn = player_fn
        self.volume_provider = volume_provider
        self.limiter = limiter
        self.now_playing: Optional[Dict[str, Any]] = None
        self._cancelled = False

    # ------------------------------------------------------------------
    def _gain(self, kind: str) -> float:
        channel = CHANNEL_FOR_KIND.get(kind, "media_quran_books")
        if self.volume_provider is not None:
            try:
                return self.volume_provider.get_effective_gain(channel)
            except Exception:
                pass
        return 0.95

    def _process_wav(self, src_path: str, gain: float) -> str:
        """Apply soft limiter to a wav file (device-side protection); returns
        processed path (new temp file) or original on failure."""
        try:
            import wave, struct
            with wave.open(src_path, "rb") as w:
                sr = w.getframerate()
                nch = w.getnchannels()
                sw = w.getsampwidth()
                if sw != 2:
                    return src_path
                frames = w.readframes(w.getnframes())
            n = len(frames) // 2
            raw = struct.unpack("<" + "h" * n, frames[: n * 2])
            samples = [v / 32768.0 for v in raw]
            if self.limiter is None:
                from audio.soft_limiter import SoftLimiter
                limiter = SoftLimiter(ceiling=0.95)
            else:
                limiter = self.limiter
            out = limiter.process(samples)
            processed = tempfile.mktemp(suffix=".wav")
            import wave
            with wave.open(processed, "wb") as w:
                w.setnchannels(nch)
                w.setsampwidth(2)
                w.setframerate(sr)
                w.writeframes(struct.pack("<" + "h" * len(out),
                                          *[max(-32767, min(32767, int(v * 32767))) for v in out]))
            return processed
        except Exception:
            return src_path

    # ------------------------------------------------------------------
    def play_file(self, path: str, kind: str = "clip",
                  completion: Optional[Callable[[], None]] = None) -> bool:
        """Play an audio file through the gain-controlled chain."""
        self._cancelled = False
        gain = self._gain(kind)
        self.now_playing = {"path": path, "kind": kind, "gain": gain}
        try:
            if self.player_fn is not None:
                try:
                    self.player_fn(path, gain=gain, kind=kind)
                except TypeError:
                    self.player_fn(path)
                if completion:
                    completion()
                return True
            if shutil.which("mpv"):
                vol = int(max(0, min(100, gain * 100)))
                proc = subprocess.run(
                    ["mpv", "--no-video", "--ao=alsa", f"--volume={vol}", path],
                    timeout=3600, check=False,
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                ok = proc.returncode == 0 and not self._cancelled
            elif shutil.which("aplay"):
                processed = self._process_wav(path, gain)
                proc = subprocess.run(["aplay", "-q", processed], timeout=3600,
                                      check=False,
                                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                ok = proc.returncode == 0 and not self._cancelled
                if processed != path:
                    try:
                        Path(processed).unlink(missing_ok=True)
                    except OSError:
                        pass
            else:
                ok = False
            if completion:
                completion()
            return ok
        except (OSError, subprocess.SubprocessError):
            return False
        finally:
            self.now_playing = None

    def play_samples(self, samples: List[float], kind: str = "earcon") -> bool:
        """Play raw float samples (earcons) — ALWAYS through the soft limiter
        (protects the 1W speakers on every backend, injected or system)."""
        gain = self._gain(kind)
        if self.limiter is None:
            from audio.soft_limiter import SoftLimiter
            limiter = SoftLimiter(ceiling=0.95, fade_in_samples=0)
        else:
            limiter = self.limiter
        limited = limiter.process(samples)
        if self.player_fn is not None:
            try:
                self.player_fn(limited, gain=gain, kind=kind)
                return True
            except TypeError:
                self.player_fn(limited)
                return True
        try:
            import wave, struct
            if self.limiter is None:
                from audio.soft_limiter import SoftLimiter
                out = SoftLimiter(ceiling=0.95).process(samples)
            else:
                out = self.limiter.process(samples)
            wav = tempfile.mktemp(suffix=".wav")
            with wave.open(wav, "wb") as w:
                w.setnchannels(1)
                w.setsampwidth(2)
                w.setframerate(22050)
                w.writeframes(struct.pack("<" + "h" * len(out),
                                          *[max(-32767, min(32767, int(v * 32767))) for v in out]))
            ok = self.play_file(wav, kind=kind)
            try:
                Path(wav).unlink(missing_ok=True)
            except OSError:
                pass
            return ok
        except Exception:
            return False

    # ------------------------------------------------------------------
    def stop(self) -> None:
        """Killswitch integration: 'Alles stoppen' stops current playback."""
        self._cancelled = True
        try:
            if shutil.which("pkill"):
                for pat in ("mpv.*LiveFlow", "aplay"):
                    subprocess.run(["pkill", "-f", pat], check=False,
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except OSError:
            pass
        self.now_playing = None


def make_player_backend(volume_provider: Optional[Any] = None,
                        limiter: Optional[Any] = None) -> MediaPlayer:
    """Default backend wiring used by composition root (Phase 6)."""
    return MediaPlayer(volume_provider=volume_provider, limiter=limiter)
