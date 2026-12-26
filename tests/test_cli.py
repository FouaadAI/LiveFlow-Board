"""CLI / doctor / parser tests. Hardware-touching branches mocked."""
import argparse
import builtins
from unittest.mock import patch

import pytest

from liveflow import cli
from liveflow.config import ConfigError


def test_parser_accepts_commands():
    p = cli.build_parser()
    args = p.parse_args(["doctor"])
    assert args.command == "doctor"
    args = p.parse_args(["-v", "say", "Hallo"])
    assert args.command == "say" and args.text == "Hallo" and args.verbose
    args = p.parse_args(["transcribe", "x.wav"])
    assert args.wav == "x.wav"
    args = p.parse_args(["chat", "Frage?"])
    assert args.prompt == "Frage?"


def test_parser_requires_command():
    with pytest.raises(SystemExit):
        cli.build_parser().parse_args([])


def test_main_config_error_returns_2(monkeypatch):
    monkeypatch.setattr(cli, "load_settings", lambda *a, **kw: (_ for _ in ()).throw(ConfigError("falsch")))
    assert cli.main(["doctor"]) == 2


def test_doctor_counts_failed(monkeypatch, capsys):
    class FakeStt:
        def available(self):
            return False

    class FakeTts:
        def available(self):
            return True

    class FakeBrain:
        available = False
    monkeypatch.setattr("liveflow.audio_io.arecord_available", lambda: True)
    monkeypatch.setattr("liveflow.audio_io.aplay_available", lambda: True)
    monkeypatch.setattr("liveflow.cli.WhisperCli", lambda s: FakeStt())
    monkeypatch.setattr("liveflow.cli.PiperCli", lambda s: FakeTts())
    monkeypatch.setattr("liveflow.cli.OpenRouterBrain", lambda: FakeBrain())
    rc = cli.cmd_doctor(argparse.Namespace())
    out = capsys.readouterr().out
    assert rc == 1
    assert "[--]" in out and "[OK]" in out


def test_transcribe_prints(monkeypatch, capsys):
    class FakeStt:
        def transcribe(self, path):
            return "hallo"
    monkeypatch.setattr("liveflow.stt_whisper.WhisperCli", lambda s: FakeStt())
    rc = cli.cmd_transcribe(argparse.Namespace(wav="x.wav"))
    assert capsys.readouterr().out.strip() == "hallo"
    assert rc == 0


def test_say_returns_0(monkeypatch):
    class FakeTts:
        def speak(self, text):
            return True
    monkeypatch.setattr("liveflow.tts_piper.PiperCli", lambda s: FakeTts())
    assert cli.cmd_say(argparse.Namespace(text="HI")) == 0


def test_say_returns_1(monkeypatch):
    class FakeTts:
        def speak(self, text):
            return False
    monkeypatch.setattr("liveflow.tts_piper.PiperCli", lambda s: FakeTts())
    assert cli.cmd_say(argparse.Namespace(text="HI")) == 1


def test_chat_without_key(monkeypatch, capsys):
    monkeypatch.delenv("LIVEFLOW_OPENROUTER_API_KEY", raising=False)
    rc = cli.cmd_chat(argparse.Namespace(prompt="hi"))
    assert rc == 1


def test_chat_prints_answer(monkeypatch, capsys):
    monkeypatch.setenv("LIVEFLOW_OPENROUTER_API_KEY", "sk-test")
    class FakeBrain:
        available = True
        def chat(self, p):
            return "Antwort"
    monkeypatch.setattr("liveflow.brain_openrouter.OpenRouterBrain", lambda cfg: FakeBrain())
    rc = cli.cmd_chat(argparse.Namespace(prompt="hi"))
    assert capsys.readouterr().out.strip() == "Antwort"
    assert rc == 0
