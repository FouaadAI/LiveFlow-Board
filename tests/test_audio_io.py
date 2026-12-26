"""Tests for ALSA audio_io (no hardware; subprocess/arecord mocked)."""
import subprocess

import pytest

from liveflow.audio_io import AlsaMicWorker, aplay_available, arecord_available, list_capture_devices


class FakeStdout:
    """Simulates binary reader with multiple chunks then EOF."""

    def __init__(self, chunks):
        self._chunks = list(chunks)

    def read(self, size):
        if not self._chunks:
            return b""
        data = self._chunks.pop(0)
        return data


class FakeProc:
    def __init__(self, chunks):
        self.stdout = FakeStdout(chunks)
        self.returncode = 0

    def terminate(self):
        pass

    def wait(self, timeout=None):
        return 0

    def kill(self):
        pass


def test_arecord_aplay_availability(monkeypatch):
    monkeypatch.setattr("liveflow.audio_io.shutil.which", lambda name: "x" if name in ("aplay", "arecord") else None)
    assert aplay_available() and arecord_available()


def test_arecord_missing(monkeypatch):
    monkeypatch.setattr("liveflow.audio_io.shutil.which", lambda name: None)
    assert not arecord_available()


def test_list_devices(monkeypatch):
    def fake_run(cmd, **kw):
        p = subprocess.CompletedProcess(cmd, 0, stdout="card 1: Device [USB Audio], device 0: USB Audio", stderr="")
        return p
    monkeypatch.setattr("liveflow.audio_io.arecord_available", lambda: True)
    monkeypatch.setattr("liveflow.audio_io.subprocess.run", fake_run)
    devs = list_capture_devices()
    assert len(devs) == 1 and "card 1" in devs[0]


def test_list_devices_no_arecord(monkeypatch):
    monkeypatch.setattr("liveflow.audio_io.arecord_available", lambda: False)
    assert list_capture_devices() == []


def test_worker_start_failure(monkeypatch):
    def raise_os(cmd, **kw):
        raise OSError("no arecord")
    monkeypatch.setattr("liveflow.audio_io.subprocess.Popen", raise_os)
    w = AlsaMicWorker(16000, 480, device="default")
    assert w.start() is False
    w.stop()


def test_worker_read_frames(monkeypatch):
    chunk = b"\x01\x02" * 480
    monkeypatch.setattr("liveflow.audio_io.subprocess.Popen", lambda cmd, **kw: FakeProc([chunk, b"", chunk + b""]))
    w = AlsaMicWorker(16000, 480)
    assert w.start() is True
    got = []
    w.on_frame = got.append
    n = w.read_frames()
    assert n == 1 and got == [chunk]
    w.stop()
    assert w.enabled is False


def test_worker_invalid_rate():
    with pytest.raises(ValueError):
        AlsaMicWorker(0, 480)
