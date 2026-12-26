"""Intent dispatch seam for Phase 3 (OpenRouter) and Phase 4 (weather/news).

Voice core never changes when new features are added; implement `Intent`
and register it with an `IntentRegistry`.
"""
from __future__ import annotations

import abc
import re
from dataclasses import dataclass


@dataclass
class IntentResult:
    text: str | None  # None = don't speak (silent ack)


class Intent(abc.ABC):
    name: str = "intent"

    @abc.abstractmethod
    def matches(self, text: str) -> bool: ...

    @abc.abstractmethod
    def handle(self, text: str) -> IntentResult: ...


class FallbackIntent(Intent):
    name = "fallback"

    def matches(self, text: str) -> bool:
        return True

    def handle(self, text: str) -> IntentResult:
        return IntentResult(text=f"Noch nicht angebunden. Du hast gesagt: {text}")


class EchoIntent(Intent):
    """Phase 2 demo intent, enabled only when LIVEFLOW_INTENTS contains 'echo'."""
    name = "echo"

    GREETING = re.compile(r"\b(hallo|hi|hey|guten (morgen|tag|abend))\b", re.I)

    def matches(self, text: str) -> bool:
        return bool(self.GREETING.search(text)) or "?" in text

    def handle(self, text: str) -> IntentResult:
        return IntentResult(text=f"Ich habe verstanden: {text}")


class IntentRegistry:
    """Ordered (by priority, higher first) intent registry with fallback."""

    def __init__(self, fallback: Intent | None = None):
        self._intents: list[tuple[int, Intent]] = []
        self._fallback = fallback or FallbackIntent()

    def register(self, intent: Intent, priority: int = 0) -> None:
        self._intents.append((priority, intent))
        self._intents.sort(key=lambda x: -x[0])

    @property
    def intents(self) -> list[Intent]:
        return [i for _, i in self._intents]

    def dispatch(self, text: str) -> IntentResult:
        """First match wins; unmatched text falls back."""
        text = (text or "").strip()
        if not text:
            return IntentResult(text=None)
        for _, intent in self._intents:
            if intent.matches(text):
                return intent.handle(text)
        return self._fallback.handle(text)


def default_registry(include_echo: bool = False) -> IntentRegistry:
    reg = IntentRegistry()
    if include_echo:
        reg.register(EchoIntent(), priority=0)
    return reg
