from liveflow.wake_word import WakeGate, normalize, wake_matches


def test_normalize_umlauts():
    assert normalize("Übängß") == "ubangs"


def test_normalize_collapses_whitespace():
    assert normalize("  hey   liveflow ") == "hey liveflow"


def test_wake_exact():
    assert wake_matches("hey liveflow", "hey liveflow")


def test_wake_variants():
    assert wake_matches("he live flow", "hey liveflow")
    assert wake_matches("Hey, Live-Flow!", "hey liveflow")
    assert wake_matches("HEY LIVEFLOW", "hey liveflow")


def test_wake_negative():
    assert not wake_matches("wie wird das wetter in berlin", "hey liveflow")
    assert not wake_matches("", "hey liveflow")
    assert not wake_matches("hallo welt", "hey liveflow", 0.9)


def test_gate_opens_on_wake(monkeypatch):
    # pin time.monotonic used by WakeGate
    t = {"now": 0.0}
    monkeypatch.setattr("liveflow.wake_word.time.monotonic", lambda: t["now"])
    gate = WakeGate("hey liveflow", 0.62, 10)
    assert not gate.check("wetter in berlin")
    assert gate.check("hey liveflow")
    # gate stays open for the window
    t["now"] = 5.0
    assert gate.check("wie wird das wetter in berlin")
    # window expired
    t["now"] = 100.0
    assert not gate.check("wie wird das wetter in berlin")


def test_gate_close(monkeypatch):
    t = {"now": 0.0}
    monkeypatch.setattr("liveflow.wake_word.time.monotonic", lambda: t["now"])
    gate = WakeGate("hey liveflow", 0.62, 10)
    assert gate.check("hey liveflow")
    gate.close()
    assert not gate.is_open


def test_gate_invalid_window():
    import pytest
    with pytest.raises(ValueError):
        WakeGate(window_s=0)
