"""Main orchestrator: capture thread -> VAD -> whisper -> wake gate -> intents -> TTS.

No barge-in in Phase 2: VAD is paused while the answer is spoken.
"""
from __future__ import annotations

import difflib
import logging
import queue
import threading
import time

import numpy as np

from .config import Settings
from .intents import IntentRegistry, default_registry
from .stt_whisper import WhisperCli, UtteranceWavWriter
from .tts_piper import PiperCli
from .vad import VoiceActivityDetector
from .wake_word import ButtonListener, WakeGate

log = logging.getLogger("liveflow.core")


class LiveFlowApp:
    """Wire mic, VAD, STT, wake gate, intents and TTS together.

    Testable without hardware: `run_once(frames)` steps the pipeline logic.
    """

    def __init__(
        self,
        settings: Settings,
        vad: VoiceActivityDetector,
        wake: WakeGate,
        stt: WhisperCli,
        tts: PiperCli,
        registry: IntentRegistry | None = None,
        button: ButtonListener | None = None,
        wav_writer: UtteranceWavWriter | None = None,
    ):
        self.settings = settings
        self.vad = vad
        self.wake = wake
        self.stt = stt
        self.tts = tts
        self.registry = registry or default_registry()
        self.button = button
        self.wav_writer = wav_writer or UtteranceWavWriter(settings.sample_rate)
        self._frame_queue: queue.Queue[bytes] = queue.Queue(maxsize=256)
        self._running = threading.Event()
        self._worker: threading.Thread | None = None
        self._speaking = threading.Event()
        self.stats = {"utterances": 0, "dispatched": 0, "transcripts": 0, "errors": 0}

    # ---------------- worker pipeline (hardware path) ----------------

    def start(self) -> None:
        self._running.set()
        self._worker = threading.Thread(target=self._worker_loop, name="liveflow-worker", daemon=True)
        self._worker.start()
        log.info("LiveFlow-Pipeline gestartet (Modus=%s)", self.settings.wake_mode)

    def stop(self) -> None:
        self._running.clear()
        if self._worker is not None:
            self._worker.join(timeout=3)
            self._worker = None
        log.info("LiveFlow-Pipeline gestoppt")

    def submit_frame(self, payload: bytes) -> None:
        """Raw int16 PCM bytes from the mic (arecord output)."""
        try:
            self._frame_queue.put_nowait(payload)
        except queue.Full:
            log.debug("Frame queue full, dropping frame")

    def _worker_loop(self) -> None:
        self._worker = threading.current_thread()
        while self._running.is_set():
            try:
                payload = self._frame_queue.get(timeout=0.5)
            except queue.Empty:
                continue
            try:
                self.process_frame(payload)
            except Exception:
                self.stats["errors"] += 1
                log.exception("Fehler in Pipeline")

    # ---------------- pure pipeline logic (testable) ----------------

    def process_frame(self, payload: bytes) -> None:
        if self._speaking.is_set() or self.vad_push_paused():
            return
        samples = np.frombuffer(payload, dtype=np.int16)
        if samples.size == 0:
            return
        utterance = self.vad.push(samples)
        if utterance is None:
            return
        if not utterance.has_minimum_length:
            log.debug("Äußerung zu kurz (%.2fs), verworfen", utterance.duration_s)
            return
        self.run_utterance(utterance.samples, utterance.sample_rate)

    def vad_push_paused(self) -> bool:
        return self._speaking.is_set()

    def run_utterance(self, samples: np.ndarray, sample_rate: int) -> None:
        """VAD produced an utterance: STT -> wake gate -> dispatch -> TTS."""
        self.stats["utterances"] += 1
        wav_path = self.wav_writer.write(samples)
        try:
            text = self.stt.transcribe(wav_path)
        finally:
            wav_path.unlink(missing_ok=True)
        self.stats["transcripts"] += 1
        if not text:
            log.info("Leeres Transkript ignoriert")
            return
        log.info("Transkript: %r", text)
        if self.settings.wake_mode == "always":
            if not self.wake.is_open:
                if not self.wake.check(text):
                    log.debug("Kein Wake-Wort – ignoriere %r", text)
                    return
                # gate just opened: strip the phrase and dispatch remainder if any
                remainder = self._strip_wake_phrase(text)
                if not remainder:
                    log.debug("Nur Wake-Wort gehört – warte auf Frage")
                    return
                text = remainder
            # gate already open: dispatch without needing phrase
        else:
            if self.button is None or not self.button.pressed:
                log.debug("Kein Tastendruck – ignoriere %r", text)
                return
        self.stats["dispatched"] += 1
        self.dispatch(text)

    def _strip_wake_phrase(self, text: str) -> str:
        """Remove leading wake-phrase variant from transcript; empty when nothing left."""
        from .wake_word import normalize
        norm = normalize(text)
        target = normalize(self.settings.wake_phrase)
        ratio = difflib.SequenceMatcher(None, norm, target).ratio()
        if ratio >= self.settings.wake_fuzzy and len(norm.split()) <= len(target.split()) + 1:
            # likely just the wake phrase (or phrase + one stray word)
            remainder = norm.replace(target, "").strip()
            return remainder
        return text

    def dispatch(self, text: str) -> str | None:
        """Phase 3/4 seam: run intents, speak the answer. Returns spoken text."""
        result = self.registry.dispatch(text)
        answer = result.text if result is not None else None
        if answer:
            self._speaking.set()
            try:
                self.tts.speak(answer)
            finally:
                self._speaking.clear()
            if self.vad is not None:
                self.vad.reset()
        return answer

    def run_once(self, frames: list[bytes]) -> None:
        """Test-mode: process a batch of frames (no worker thread)."""
        for f in frames:
            self.process_frame(f)
