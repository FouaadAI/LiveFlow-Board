"""LiveFlow OS - audio/tts_piper.py

Piper TTS bridge: speaks text in any installed language_packs voice.

Device pipeline: text -> piper binary (ONNX voice model) -> wav -> ALSA/mpv.
Dev-host/testing: dry backend (inject speak_fn) — never blocks on binaries.
Volume goes through VolumeManager channel 'system_tts' + SoftLimiter protection.
"""

from __future__ import annotations

import shutil
import subprocess
import tempfile
from pathlib import Path
from typing import Any, Callable, Dict, Optional

PIPER_BIN = "piper"
PIPER_VOICES_DIR = "models/piper"


class TtsPiper:
    def __init__(self,
                 voice_id: str = "de_DE-thorsten-medium",
                 piper_bin: Optional[str] = None,
                 speak_fn: Optional[Callable[..., Any]] = None,
                 volume_provider: Optional[Any] = None,
                 limiter: Optional[Any] = None) -> None:
        self.voice_id = voice_id
        self.piper_bin = piper_bin or (shutil.which(PIPER_BIN) or PIPER_BIN)
        self.speak_fn = speak_fn             # injection: (text, lang_code) -> None
        self.volume_provider = volume_provider
        self.limiter = limiter               # audio/soft_limiter.SoftLimiter
        self.rate: float = 1.0
        self.current_lang: str = "de"

    # ------------------------------------------------------------------
    def model_path(self, voice_id: Optional[str] = None) -> Path:
        return Path(PIPER_VOICES_DIR) / f"{voice_id or self.voice_id}.onnx"

    def is_available(self) -> bool:
        if self.speak_fn is not None:
            return True
        return (Path(self.piper_bin).exists() or shutil.which(PIPER_BIN) is not None) \
            and self.model_path().exists()

    def _gain(self) -> float:
        if self.volume_provider is not None:
            try:
                return self.volume_provider.get_effective_gain("system_tts")
            except Exception:
                pass
        return 0.95

    # ------------------------------------------------------------------
    def speak(self, text: str, lang_code: Optional[str] = None,
              voice_id: Optional[str] = None) -> bool:
        """Speak text. Returns True when a backend actually processed it."""
        if not text or not text.strip():
            return False
        lang = lang_code or self.current_lang
        if self.speak_fn is not None:
            try:
                self.speak_fn(text, lang_code=lang, voice_id=voice_id or self.voice_id,
                              rate=self.rate, gain=self._gain())
                return True
            except TypeError:
                self.speak_fn(text)
                return True
            except Exception:
                return False
        if not self.is_available():
            return False
        try:
            wav = tempfile.mktemp(suffix=".wav")
            subprocess.run([str(self.piper_bin),
                            "--model", str(self.model_path(voice_id)),
                            "--length_scale", str(1.0 / max(0.5, min(2.0, self.rate))),
                            "--output_file", wav],
                           input=text, text=True, timeout=120, check=False,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            if not Path(wav).exists():
                return False
            player = resolve_player()
            if player is not None:
                player(wav, self._gain())
            return True
        except (OSError, subprocess.SubprocessError):
            return False
        finally:
            try:
                Path(wav).unlink(missing_ok=True)
            except (OSError, NameError):
                pass

    def set_voice(self, voice_id: str, lang_code: Optional[str] = None) -> None:
        self.voice_id = voice_id
        if lang_code:
            self.current_lang = lang_code


def resolve_player() -> Optional[Callable[..., Any]]:
    """Best-effort player resolution: mpv > aplay; returns wav_file->None callable."""
    if shutil.which("mpv"):
        def player(path: str, gain: float = 0.95) -> None:
            vol = int(max(0, min(100, gain * 100)))
            subprocess.run(["mpv", "--no-video", "--ao=alsa", f"--volume={vol}",
                            path], timeout=300, check=False,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return player
    if shutil.which("aplay"):
        def player(path: str, gain: float = 1.0) -> None:  # aplay has no gain: limiter path
            subprocess.run(["aplay", "-q", path], timeout=300, check=False,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return player
    return None
