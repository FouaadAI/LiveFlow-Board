from liveflow.config import Settings
from liveflow.tts_piper import PiperCli


def test_sanitize_strips_and_caps():
    s = Settings(piper_voice="x.onnx", tts_max_chars=20)
    tts = PiperCli(s)
    assert tts.sanitize("hallo\nwelt \t test") == "hallo welt test"
    out = tts.sanitize("a" * 100)
    assert len(out) <= 20


def test_sanitize_empty():
    s = Settings()
    tts = PiperCli(s)
    assert tts.sanitize("") is None
    assert tts.sanitize("   \n ") is None


def test_build_args():
    s = Settings(piper_voice="v.onnx", piper_out_rate=22050)
    tts = PiperCli(s)
    args = tts.build_args()
    assert args == ["piper", "--model", "v.onnx", "--output_raw"]


def test_speak_pipes_to_aplay(monkeypatch):
    s = Settings(piper_voice="v.onnx")
    tts = PiperCli(s)

    captured = {}

    class FakeStdin:
        def write(self, data):
            captured["payload"] = data

        def close(self):
            captured["closed"] = True

    class FakePopen:
        def __init__(self, cmd, **kwargs):
            captured.setdefault("cmds", []).append(cmd)
            self.pid = 1
            self.returncode = 0
            self.stdin = FakeStdin() if cmd[0] == "piper" else None
            self.stdout = None
            self.stderr = None

        def wait(self, timeout=None):
            return 0

    monkeypatch.setattr("liveflow.tts_piper.subprocess.Popen", FakePopen)
    assert tts.speak("Guten Tag") is True
    assert len(captured["cmds"]) == 2
    assert captured["cmds"][0][0] == "piper"
    assert captured["cmds"][1][0] == "aplay"
    assert captured["payload"] == b"Guten Tag"


def test_speak_missing_bin(monkeypatch):
    s = Settings(piper_voice="v.onnx")
    tts = PiperCli(s)

    def raise_oserror(cmd, **kw):
        raise OSError("no piper")
    monkeypatch.setattr("liveflow.tts_piper.subprocess.Popen", raise_oserror)
    assert tts.speak("Hallo") is False
