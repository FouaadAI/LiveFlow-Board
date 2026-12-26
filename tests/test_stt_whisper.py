from pathlib import Path

from liveflow.config import Settings
from liveflow.stt_whisper import WhisperCli


class _Proc:
    def __init__(self, returncode=0, stdout="", stderr=""):
        self.returncode = returncode
        self.stdout = stdout
        self.stderr = stderr


def test_build_args(tmp_path):
    s = Settings(whisper_bin="/tmp/whisper-cli", whisper_model=str(tmp_path / "m.bin"),
                 whisper_lang="de", whisper_threads=4)
    stt = WhisperCli(s)
    wav = tmp_path / "x.wav"
    wav.write_bytes(b"RIFF")
    args = stt.build_args(wav)
    assert args[:6] == ["/tmp/whisper-cli", "-m", str(tmp_path / "m.bin"), "-f", str(wav), "-l"]
    assert args[6] == "de"
    assert "-nt" in args and "--no-prints" in args


def test_transcribe_success(monkeypatch, tmp_path):
    s = Settings(whisper_bin="/tmp/whisper-cli", whisper_model=tmp_path / "m.bin")
    stt = WhisperCli(s)
    wav = tmp_path / "x.wav"
    wav.write_bytes(b"RIFF")
    monkeypatch.setattr("liveflow.stt_whisper.subprocess.run", lambda *a, **kw: _Proc(0, " hallo welt "))
    assert stt.transcribe(wav) == "hallo welt"


def test_transcribe_empty_returns_none(monkeypatch, tmp_path):
    s = Settings(whisper_bin="/tmp/whisper-cli", whisper_model=tmp_path / "m.bin")
    stt = WhisperCli(s)
    wav = tmp_path / "x.wav"
    wav.write_bytes(b"RIFF")
    monkeypatch.setattr("liveflow.stt_whisper.subprocess.run", lambda *a, **kw: _Proc(0, "  "))
    assert stt.transcribe(wav) is None


def test_transcribe_rc_nonzero(monkeypatch, tmp_path):
    s = Settings(whisper_bin="/tmp/whisper-cli", whisper_model=tmp_path / "m.bin")
    stt = WhisperCli(s)
    wav = tmp_path / "x.wav"
    wav.write_bytes(b"RIFF")
    monkeypatch.setattr("liveflow.stt_whisper.subprocess.run", lambda *a, **kw: _Proc(1, "", "boom"))
    assert stt.transcribe(wav) is None


def test_transcribe_timeout(monkeypatch, tmp_path):
    import subprocess
    s = Settings(whisper_bin="/tmp/whisper-cli", whisper_model=tmp_path / "m.bin")
    stt = WhisperCli(s)
    wav = tmp_path / "x.wav"
    wav.write_bytes(b"RIFF")

    def raise_timeout(*a, **kw):
        raise subprocess.TimeoutExpired(cmd="x", timeout=15)
    monkeypatch.setattr("liveflow.stt_whisper.subprocess.run", raise_timeout)
    assert stt.transcribe(wav) is None


def test_transcribe_missing_file(tmp_path):
    s = Settings(whisper_bin="/tmp/w", whisper_model=tmp_path / "m.bin")
    stt = WhisperCli(s)
    assert stt.transcribe(tmp_path / "missing.wav") is None
