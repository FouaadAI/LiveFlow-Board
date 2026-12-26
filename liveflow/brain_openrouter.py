"""Phase 3 seam: OpenRouter GLM 5.3 Flash chat brain. Cloud optional."""
from __future__ import annotations

import logging
import os
from dataclasses import dataclass
from typing import Any

from .intents import Intent, IntentResult

log = logging.getLogger("liveflow.brain")

OPENROUTER_URL = "https://openrouter.ai/api/v1/chat/completions"
DEFAULT_MODEL = "z-ai/glm-5.3-flash:free"
DEFAULT_TIMEOUT = 30.0

ENV_KEY = "LIVEFLOW_OPENROUTER_API_KEY"


@dataclass
class BrainConfig:
    model: str = DEFAULT_MODEL
    timeout: float = DEFAULT_TIMEOUT
    system_prompt: str = (
        "Du bist LiveFlow, ein hilfsbereiter, sprachgesteuerter Assistent auf einem "
        "Smart-Display im Wohnzimmer. Antworte kurz, klar und gesprochen-tauglich "
        "(max. 3 Sätze), auf Deutsch, ohne Markdown-Formatierung."
    )
    temperature: float = 0.7
    max_tokens: int = 300


class OpenRouterBrain(Intent):
    """Answers spoken questions through OpenRouter (GLM 5.3 Flash)."""

    name = "brain"

    def __init__(self, config: BrainConfig | None = None, api_key: str | None = None):
        self.config = config or BrainConfig()
        # Environment variable only — never hardcoded (security instructions).
        self._api_key = api_key if api_key is not None else os.environ.get(ENV_KEY, "")
        self._history: list[dict[str, str]] = []

    @property
    def available(self) -> bool:
        return bool(self._api_key)

    def matches(self, text: str) -> bool:
        # Fallback brain: catch everything not handled by more specific intents.
        return bool((text or "").strip())

    def handle(self, text: str) -> IntentResult:
        if not self.available:
            return IntentResult(text=None)
        try:
            answer = self.chat(text)
        except Exception as exc:
            log.warning("OpenRouter-Fehler: %s", exc)
            return IntentResult(text="Entschuldigung, ich komme gerade nicht ins Netz.")
        if not answer:
            return IntentResult(text="Da habe ich leider keine Antwort gefunden.")
        return IntentResult(text=answer)

    def chat(self, user_text: str) -> str:
        """One-round chat call; keeps a short rolling history."""
        import json
        import urllib.request

        url = OPENROUTER_URL
        headers = {
            "Authorization": f"Bearer {self._api_key}",
            "Content-Type": "application/json",
            "HTTP-Referer": "https://liveflow.local",
            "X-Title": "LiveFlow Board",
        }
        self._history.append({"role": "user", "content": user_text})
        if len(self._history) > 8:
            self._history = self._history[-8:]
        messages = [{"role": "system", "content": self.config.system_prompt}] + self._history
        payload = {
            "model": self.config.model,
            "messages": messages,
            "temperature": self.config.temperature,
            "max_tokens": self.config.max_tokens,
        }
        req = urllib.request.Request(
            url, data=json.dumps(payload).encode("utf-8"), headers=headers, method="POST"
        )
        with urllib.request.urlopen(req, timeout=self.config.timeout) as resp:
            body: dict[str, Any] = json.loads(resp.read().decode("utf-8"))
        try:
            content = body["choices"][0]["message"]["content"]
        except (KeyError, IndexError, TypeError) as exc:
            raise RuntimeError(f"Unerwartetes API-Antwortformat: {body}") from exc
        self._history.append({"role": "assistant", "content": str(content)})
        return str(content).strip()
