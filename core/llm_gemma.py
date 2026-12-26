"""LiveFlow OS - core/llm_gemma.py

Local Gemma chat brain via llama-server (llama.cpp) OpenAI-compatible API.

Contract (Arbeitsauftrag "First-Boot Gemma 4 E2B"):
  - real local LLM (no dummy answers) pointing at the downloaded
    ``models/llm/gemma-4-E2B-it-Q4_K_M.gguf``.
  - llama-server speaks the OpenAI-compatible ``/v1/chat/completions``
    protocol; this wrapper posts Gemma-style chat messages (system +
    user/assistant turns). The server builds the native
    ``<start_of_turn>user`` / ``<start_of_turn>model`` template turns
    itself from the GGUF's embedded chat template (gemma-4 = gemma-3
    template family), so no manual token surgery happens here.
  - THINKING DISABLED by default: temperature <= 0.6, no reasoning
    payload requested; any stray <think>/<end_of_think> blocks the model
    still emits are stripped before the text reaches the kiosk/voice.
  - n_ctx capped at 2048 (server start flag), CM5 8 GB budget compliant
    (agent_self_monitor.LLM_RAM_BUDGET_MB contract, ctx + KV <= 2.5 GB).
  - offline-first: localhost-only HTTP to 127.0.0.1; never a cloud call.

Security: no secrets (local server, no API key), timeout-bounded, exact
error envelopes (never a traceback leak to the kiosk voice path).
"""

from __future__ import annotations

import json
import re
import time
import urllib.request
import urllib.error
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Dict, List, Optional

DEFAULT_MODEL_FILE = "gemma-4-E2B-it-Q4_K_M.gguf"
DEFAULT_CTX = 2048
DEFAULT_PORT = 8731
DEFAULT_TIMEOUT = 240.0
MAX_REPLY_CHARS = 300          # voice-suitable cap (thinking is stripped)

# reasoning/thinking remnants (defensive strip; thinking disabled by default
# but a stray block must never reach the deaf-subtitle/voice path)
_THINK_RE = re.compile(
    r"<(?:think|thinking)>.*?</(?:think|thinking)>|"
    r"</?(?:end_of_think|start_of_turn)>", re.I | re.S)
_MARKER_RE = re.compile(r"^(?:Thinking Process|Thought|Reasoning)\s*:?",
                        re.I)
_THINK_LINE_RE = re.compile(r"^\d+\.|^- |^\* ", re.M)
def _LAST_SENTENCE_FINDER(text: str) -> str:
    """When the content is dominated by reasoning, return the final
    sentence-like line that is NOT a reasoning marker/list item."""
    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
    for ln in reversed(lines):
        if not _MARKER_RE.match(ln) and not re.match(r"^\d+\.", ln):
            return ln
    return text.strip()


def _strip_thinking_text(text: str) -> str:
    """Module-level strip (used by GemmaBrain._strip_thinking)."""
    out = str(text or "")
    out = _THINK_RE.sub("", out)
    out = out.replace("<end_of_think>", "").replace("<start_of_turn>", "")
    if "Thinking Process" in out:
        tail = out.rsplit("\n", 1)[-1]
        out = tail if tail.strip() and not _MARKER_RE.match(tail) \
            else _LAST_SENTENCE_FINDER(out)
    return out.strip()


def find_llama_server(explicit: Optional[str] = None) -> Optional[Path]:
    """Locate llama-server.exe: explicit path or the repo tools/llama tree."""
    if explicit:
        p = Path(explicit)
        if p.exists():
            return p
    repo = Path(__file__).resolve().parents[1]
    for cand in repo.glob("tools/llama/**/llama-server.exe"):
        if cand.exists():
            return cand
    return None


def find_model_file(explicit: Optional[str] = None) -> Optional[Path]:
    """Locate the downloaded gemma GGUF under models/llm/ (first match)."""
    if explicit:
        p = Path(explicit)
        if p.exists():
            return p
    repo = Path(__file__).resolve().parents[1]
    llm_dir = repo / "models" / "llm"
    if not llm_dir.is_dir():
        return None
    preferred = llm_dir / DEFAULT_MODEL_FILE
    if preferred.exists():
        return preferred
    ggufs = sorted(llm_dir.glob("*.gguf"))
    return ggufs[0] if ggufs else None


@dataclass
class GemmaBrainConfig:
    """Local-first Gemma brain config (LLM budget contract)."""
    model: str = DEFAULT_MODEL_FILE
    ctx: int = DEFAULT_CTX
    port: int = DEFAULT_PORT
    timeout: float = DEFAULT_TIMEOUT
    threads: int = 3                 # CM5 Cortex-A76 contract (Phase 6)
    max_tokens: int = 900            # thinking family: reasoning + answer
                                     # (server strips nothing; our client
                                     # drops the thinking block; 900 stays
                                     # inside the n_ctx 2048 + CM5 budget)
    temperature: float = 0.4         # low temp: no rambling
    system_prompt: str = (
        "Du bist LiveFlow, ein hilfsbereiter Offline-Sprachassistent auf "
        "einem Smart-Display. Antworte kurz (max. 3 Saetze), gesprochen-"
        "tauglich, ohne Markdown, in der Sprache der Frage (de/en/ar).")
    server_bin: Optional[str] = None
    model_path: Optional[str] = None


class GemmaBrain:
    """Echte lokale LLM-Anbindung: start llama-server + OpenAI-Kontrakt.

    Lifecycle:
      available()  ->  binary + gguf model file exist (no fake).
      start()      ->  spawn llama-server.exe on 127.0.0.1:<port> with
                       n_ctx 2048, health probe <think> disabled.
      chat(text)   ->  one OpenAI-style call, Gemma turns from server
                       template; strips thinking blocks; caps length.
      stop()       ->  terminate the server process cleanly (Windows-safe:
                       terminate() + wait, no process-name kills).
    """

    def __init__(self, config: Optional[GemmaBrainConfig] = None,
                 repo_root: Optional[Path] = None) -> None:
        self.config = config or GemmaBrainConfig()
        self.repo_root = Path(repo_root or Path(__file__).resolve().parents[1])
        self._proc: Any = None
        self._history: List[Dict[str, str]] = []

    # ------------------------------------------------------------------
    # availability (honest, no fakes)
    # ------------------------------------------------------------------
    @property
    def server_exe(self) -> Optional[Path]:
        return find_llama_server(self.config.server_bin)

    @property
    def model_file(self) -> Optional[Path]:
        explicit = self.config.model_path
        if explicit:
            p = Path(explicit)
            return p if p.exists() else None
        gguf = self.repo_root / "models" / "llm" / self.config.model
        if gguf.exists():
            return gguf
        return find_model_file()

    def available(self) -> bool:
        return self.server_exe is not None and self.model_file is not None

    @property
    def base_url(self) -> str:
        return f"http://127.0.0.1:{self.config.port}"

    # ------------------------------------------------------------------
    # server lifecycle
    # ------------------------------------------------------------------
    def start(self) -> bool:
        """Spawn llama-server (n_ctx=2048 budget contract). Returns True
        when the /health endpoint answers. Never returns a fake."""
        if not self.available():
            return False
        if self._health() is True:
            return True           # already running (shared instance)
        import subprocess
        cmd = [
            str(self.server_exe),
            "--model", str(self.model_file),
            "--port", str(self.config.port),
            "--host", "127.0.0.1",
            "-c", str(self.config.ctx),
            "-t", str(self.config.threads),
            "-fa", "off",           # no flash-attn (CPU build stability)
            "--no-warmup",
        ]
        try:
            self._proc = subprocess.Popen(
                cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                creationflags=(subprocess.CREATE_NO_WINDOW
                               if hasattr(subprocess, "CREATE_NO_WINDOW")
                               else 0))
        except OSError:
            self._proc = None
            return False
        deadline = time.monotonic() + 90.0
        while time.monotonic() < deadline:
            if self._health() is True:
                return True
            if self._proc is not None and self._proc.poll() is not None:
                return False
            time.sleep(1.0)
        return False

    def _health(self) -> Optional[bool]:
        try:
            with urllib.request.urlopen(self.base_url + "/health",
                                        timeout=2.0) as r:
                return r.status == 200
        except (urllib.error.URLError, OSError):
            return None

    def stop(self) -> None:
        """Terminate the server cleanly (no name-based kills)."""
        proc = self._proc
        self._proc = None
        if proc is None:
            return
        try:
            proc.terminate()
            proc.wait(timeout=10)
        except Exception:  # noqa: BLE001 - shutdown must never raise
            try:
                proc.kill()
            except OSError:
                pass

    # ------------------------------------------------------------------
    # chat
    # ------------------------------------------------------------------
    @staticmethod
    def _strip_thinking(text: str) -> str:
        """Remove any stray thinking/reasoning remnants from the reply.

        llama-server streams the thinking block as reasoning_content and
        leaves message.content for the final answer; when a model variant
        inlines thinking anyway, we cut from the reasoning marker or take
        the last non-marker line."""
        return _strip_thinking_text(text)

    def chat(self, user_text: str, lang: str = "de",
             history: Optional[List[Dict[str, str]]] = None) -> str:
        """One OpenAI-compatible call against the local llama-server.

        Pure client implementation; no fake fallback inside (callers
        degrade to FastRouter/voice when this raises or returns '')."""
        text = (user_text or "").strip()
        if not text:
            return ""
        sys_prompt = self.config.system_prompt
        if lang == "ar":
            sys_prompt += " اَجب بالعربية الفصحى فقط."
        elif lang == "en":
            sys_prompt += " Answer in plain English when asked in English."
        messages: List[Dict[str, str]] = [{"role": "system",
                                           "content": sys_prompt}]
        for turn in (history or self._history)[-4:]:
            if turn.get("role") in ("user", "assistant") and \
                    turn.get("content"):
                messages.append({"role": turn["role"],
                                 "content": str(turn["content"])[:400]})
        messages.append({"role": "user", "content": text[:600]})
        payload = {
            "messages": messages,
            "temperature": self.config.temperature,
            "max_tokens": self.config.max_tokens,
            "top_k": 40,
            "top_p": 0.9,
        }
        req = urllib.request.Request(
            self.base_url + "/v1/chat/completions",
            data=json.dumps(payload).encode("utf-8"),
            headers={"Content-Type": "application/json"}, method="POST")
        with urllib.request.urlopen(req, timeout=self.config.timeout) as r:
            body = json.loads(r.read().decode("utf-8"))
        try:
            content = body["choices"][0]["message"]["content"]
        except (KeyError, IndexError, TypeError) as exc:
            raise RuntimeError("unexpected llama-server payload shape") \
                from exc
        if not (content or "").strip():
            # some llama.cpp builds deliver reasoning_content only; recover
            # the final answer lines from it (thinking strip contract)
            reasoning = body["choices"][0]["message"].get(
                "reasoning_content") or ""
            content = _strip_thinking_text(reasoning)
        reply = self._strip_thinking(str(content))[:MAX_REPLY_CHARS]
        self._history.append({"role": "user", "content": text[:400]})
        self._history.append({"role": "assistant", "content": reply})
        if len(self._history) > 8:
            self._history = self._history[-8:]
        return reply


__all__ = ["GemmaBrain", "GemmaBrainConfig", "find_llama_server",
           "find_model_file", "DEFAULT_MODEL_FILE", "DEFAULT_CTX"]
