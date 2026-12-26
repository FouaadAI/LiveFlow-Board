from liveflow.intents import (EchoIntent, FallbackIntent, Intent,
                              IntentRegistry, IntentResult)


class Always(Intent):
    name = "always"

    def matches(self, text):
        return True

    def handle(self, text):
        return IntentResult(text="always")


def test_priority_order():
    reg = IntentRegistry()
    reg.register(Always(), priority=1)
    reg.register(EchoIntent(), priority=10)
    # echo has higher priority: matched first when matches
    r = reg.dispatch("hallo?")
    assert r.text and "Ich habe verstanden" in r.text


def test_first_match_wins():
    class High(Intent):
        name = "high"
        def matches(self, t): return "x" in t
        def handle(self, t): return IntentResult(text="high")
    class Low(Intent):
        name = "low"
        def matches(self, t): return "x" in t
        def handle(self, t): return IntentResult(text="low")
    reg = IntentRegistry()
    reg.register(Low(), priority=9)
    reg.register(High(), priority=10)
    assert reg.dispatch("xxx").text == "high"


def test_fallback_fires():
    reg = IntentRegistry(fallback=FallbackIntent())
    r = reg.dispatch("nix passendes")
    assert "Noch nicht angebunden" in (r.text or "")


def test_empty_returns_none_text():
    reg = IntentRegistry()
    assert reg.dispatch("").text is None
    assert reg.dispatch("   ").text is None


def test_register_multiple():
    reg = IntentRegistry()
    reg.register(Always(), priority=1)
    assert len(reg.intents) == 1
