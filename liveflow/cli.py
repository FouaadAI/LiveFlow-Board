"""Command-line interface: run | transcribe | say | devices | doctor | chat."""
from __future__ import annotations

import argparse
import logging
import os
import sys

from .audio_io import arecord_available
from .brain_openrouter import BrainConfig, OpenRouterBrain
from .config import ConfigError, load_settings
from .stt_whisper import WhisperCli
from .tts_piper import PiperCli

log = logging.getLogger("liveflow.cli")


def cmd_run(args: argparse.Namespace) -> int:
    """Main pipeline loop. Requires mic + speaker + binaries on the target machine."""
    from .audio_io import AlsaMicWorker, aplay_available, arecord_available
    from .config import Settings
    from .intents import default_registry
    from .orchestrator import LiveFlowApp
    from .stt_whisper import WhisperCli
    from .tts_piper import PiperCli
    from .vad import VoiceActivityDetector
    from .wake_word import WakeGate

    settings: Settings = load_settings()
    mic_ok = arecord_available()
    spk_ok = aplay_available()
    if not mic_ok or not spk_ok:
        log.error(
            "aplay/arecord nicht verfügbar (Mikrofon=%s, Lautsprecher=%s) "
            "– installiere alsa-utils oder setze LIVEFLOW_WAKE_MODE",
            mic_ok, spk_ok,
        )
        return 2

    vad = VoiceActivityDetector(
        sample_rate=settings.sample_rate,
        frame_ms=settings.frame_ms,
        threshold=settings.vad_threshold,
        ring_ms=settings.vad_ring_ms,
        max_utt_s=settings.vad_max_utt_s,
    )
    wake = WakeGate(settings.wake_phrase, settings.wake_fuzzy, settings.wake_window_s)
    app = LiveFlowApp(
        settings,
        vad=vad,
        wake=wake,
        stt=WhisperCli(settings),
        tts=PiperCli(settings),
        registry=default_registry(),
    )
    mic = AlsaMicWorker(settings.sample_rate, vad.frame_samples, device=mic_device(settings))
    mic.on_frame = app.submit_frame
    if not mic.start():
        return 3
    app.start()
    try:
        while True:
            mic.read_frames()
    except KeyboardInterrupt:
        pass
    finally:
        mic.stop()
        app.stop()
    return 0


def mic_device(settings) -> str | None:
    d = settings.speaker_device
    return d or None


def cmd_transcribe(args: argparse.Namespace) -> int:
    from pathlib import Path
    from .stt_whisper import WhisperCli

    settings = load_settings()
    stt = WhisperCli(settings)
    text = stt.transcribe(Path(args.wav))
    if text is None:
        log.error("Transkription fehlgeschlagen (Binär/Modell prüfen: %s)", stt.bin)
        return 1
    print(text)
    return 0


def cmd_say(args: argparse.Namespace) -> int:
    from .tts_piper import PiperCli

    settings = load_settings()
    tts = PiperCli(settings)
    ok = tts.speak(args.text)
    return 0 if ok else 1


def cmd_devices(_args: argparse.Namespace) -> int:
    from .audio_io import list_capture_devices
    import shutil

    print("arecord:", "ok" if shutil.which("arecord") else "FEHLT")
    for line in list_capture_devices():
        print(" ", line)
    print("aplay:", "ok" if shutil.which("aplay") else "FEHLT")
    return 0


def cmd_doctor(_args: argparse.Namespace) -> int:
    """Check binaries, models, voices and audio; print German fix hints."""
    from .audio_io import aplay_available

    settings = load_settings()
    stt = WhisperCli(settings)
    tts = PiperCli(settings)
    brain = OpenRouterBrain()
    checks = [
        ("arecord (Mikrofon-Capture)", arecord_available()),
        ("aplay (Wiedergabe)", aplay_available()),
        ("whisper.cpp Binär", stt.available()),
        ("piper + Stimme", tts.available()),
        ("OpenRouter API-Key vorhanden", brain.available),
    ]
    failed = 0
    for label, ok in checks:
        mark = "[OK]" if ok else "[--]"
        print(f"{mark} {label}")
        if not ok:
            failed += 1
    print(f"\n{len(checks) - failed}/{len(checks)} Checks bestanden.")
    return 0 if failed == 0 else 1


def cmd_chat(args: argparse.Namespace) -> int:
    """Quick OpenRouter test: send one prompt and print the answer."""
    from .brain_openrouter import BrainConfig, OpenRouterBrain

    cfg = BrainConfig(system_prompt="Antworte kurz auf Deutsch.")
    brain = OpenRouterBrain(cfg)
    if not brain.available:
        print(f"Fehler: {brain.__class__.__name__} benötigt ENV {brain.__module__.upper()}_API_KEY nicht gesetzt")
        return 1
    try:
        print(brain.chat(args.prompt))
    except Exception as exc:
        print(f"Fehler: {exc}")
        return 1
    return 0


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(prog="liveflow", description="LiveFlow Board Sprach-Pipeline")
    p.add_argument("-v", "--verbose", action="store_true")
    sub = p.add_subparsers(dest="command", required=True)

    sub.add_parser("run", help="Hauptschleife (Mikrofon -> Whisper -> Piper)")
    p_tr = sub.add_parser("transcribe", help="WAV-Datei transkribieren")
    p_tr.add_argument("wav")
    p_say = sub.add_parser("say", help="Text sprechen (Piper)")
    p_say.add_argument("text")
    sub.add_parser("devices", help="Audio-Geräte listen")
    sub.add_parser("doctor", help="System prüfen")
    p_chat = sub.add_parser("chat", help="Ein Prompt an OpenRouter senden")
    p_chat.add_argument("prompt")
    return p


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    logging.basicConfig(
        level=logging.DEBUG if args.verbose else logging.INFO,
        format="%(asctime)s %(name)s %(levelname)s %(message)s",
    )
    handlers = {
        "run": cmd_run,
        "transcribe": cmd_transcribe,
        "say": cmd_say,
        "devices": cmd_devices,
        "doctor": cmd_doctor,
        "chat": cmd_chat,
    }
    try:
        return handlers[args.command](args)
    except ConfigError as exc:
        log.error("Konfigurationsfehler: %s", exc)
        return 2
    except KeyboardInterrupt:
        return 0
