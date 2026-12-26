"""LiveFlow OS - core/context_guard.py

Hard token-budget guard & JSON checkpoint system (Phase 2).

Guarantees (per liveflow_os_reference.md §4 and masterprompt §2):
  - input to any LLM turn is capped at MAX_INPUT_TOKENS (1600) hard limit
  - after every 4 interaction steps or when the conversation exceeds
    CHECKPOINT_TRIGGER_TOKENS (1100), the state is condensed into a compact
    JSON checkpoint persisted to liveflow.db (session_checkpoints table);
    raw older dialogue is discarded.
  - multi-step tasks run as atomic micro-steps; each step gets a fresh,
    minimal context window built from: active_goal + last checkpoint +
    current micro-step.

The guard never calls an LLM. Estimation uses a fast chars/4 heuristic
(multilingual-safe) with an optional exact tokenizer hook.
"""

from __future__ import annotations

import json
import sqlite3
import secrets
import time
import unicodedata
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional

DEFAULT_MAX_INPUT_TOKENS = 1600
DEFAULT_CHECKPOINT_TRIGGER_TOKENS = 1100
DEFAULT_CHECKPOINT_EVERY_STEPS = 4


def _utcnow() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def estimate_tokens(text: str, chars_per_token: float = 4.0) -> int:
    """Fast multilingual-safe estimate. Arabic/CJK inflate: weight them heavier."""
    if not text:
        return 0
    heavy = sum(1 for ch in text if unicodedata.category(ch).startswith(("Lo", "So")))
    light = len(text) - heavy
    return int(light / chars_per_token + heavy / 2.0)


@dataclass
class GuardStep:
    role: str            # "user" | "assistant" | "tool"
    text: str
    tokens: int

    def as_dict(self) -> Dict[str, Any]:
        return {"role": self.role, "text": self.text, "tokens": self.tokens}


@dataclass
class SessionState:
    active_goal: str
    completed_steps: List[str] = field(default_factory=list)
    pending_action: Optional[str] = None
    ui_state: Dict[str, Any] = field(default_factory=dict)
    steps: List[GuardStep] = field(default_factory=list)
    token_budget_used: int = 0


class ContextGuard:
    def __init__(self,
                 liveflow_db_path: Path,
                 max_input_tokens: int = DEFAULT_MAX_INPUT_TOKENS,
                 checkpoint_trigger_tokens: int = DEFAULT_CHECKPOINT_TRIGGER_TOKENS,
                 checkpoint_every_steps: int = DEFAULT_CHECKPOINT_EVERY_STEPS) -> None:
        self.db_path = Path(liveflow_db_path)
        self.max_input_tokens = max_input_tokens
        self.checkpoint_trigger_tokens = checkpoint_trigger_tokens
        self.checkpoint_every_steps = max(1, checkpoint_every_steps)
        self.state: Optional[SessionState] = None
        self.session_id: Optional[str] = None
        self._steps_since_checkpoint = 0

    # ------------------------------------------------------------------
    # session lifecycle
    # ------------------------------------------------------------------
    def begin_session(self, active_goal: str, session_id: Optional[str] = None,
                      ui_state: Optional[Dict[str, Any]] = None) -> str:
        self.state = SessionState(active_goal=active_goal,
                                  ui_state=ui_state or {})
        self.session_id = session_id or f"sess-{secrets.token_hex(6)}"
        self._steps_since_checkpoint = 0
        return self.session_id

    # ------------------------------------------------------------------
    # step handling
    # ------------------------------------------------------------------
    def push(self, role: str, text: str) -> Dict[str, Any]:
        """Register a turn/tool result. Returns a directive:
        {'ok': True, 'checkpoint': bool, 'total_tokens': int, 'over_budget': bool}."""
        if self.state is None:
            raise RuntimeError("session not started: call begin_session() first")
        tokens = estimate_tokens(text)
        self.state.steps.append(GuardStep(role=role, text=text, tokens=tokens))
        self.state.token_budget_used += tokens
        trigger = False
        completed = len(self.state.completed_steps)
        # trigger on step-count (checked at complete_step) OR token budget overrun
        if (self._steps_since_checkpoint > self.checkpoint_every_steps
                or self.state.token_budget_used >= self.checkpoint_trigger_tokens
                or tokens >= self.checkpoint_trigger_tokens // 2):
            self._steps_since_checkpoint = 0
            self.create_checkpoint(pending_action=None)
            trigger = True
        self._steps_since_checkpoint += 1
        over = self.state.token_budget_used > self.max_input_tokens
        return {"ok": True, "checkpoint": trigger,
                "total_tokens": self.state.token_budget_used, "over_budget": over}

    def complete_step(self, description: str, next_pending: Optional[str] = None) -> None:
        if self.state is None:
            raise RuntimeError("session not started")
        self.state.completed_steps.append(description)
        self.state.pending_action = next_pending
        # checkpoint semantics: condense after every N *completed* interaction steps
        completed = len(self.state.completed_steps)
        if (completed > 0 and completed % self.checkpoint_every_steps == 0):
            self._steps_since_checkpoint = 0
            self.create_checkpoint(pending_action=None)
            self._last_checkpoint = True
        else:
            self._last_checkpoint = False

    def build_llm_context(self, micro_step_prompt: str) -> str:
        """Compose a minimal LLM input: goal + latest checkpoint + the micro-step.
        Hard-trims to max_input_tokens."""
        if self.state is None:
            raise RuntimeError("session not started")
        parts = [f"GOAL: {self.state.active_goal}"]
        if self.state.completed_steps:
            parts.append("DONE: " + " | ".join(self.state.completed_steps[-4:]))
        if self.state.pending_action:
            parts.append(f"NEXT: {self.state.pending_action}")
        parts.append(f"STEP: {micro_step_prompt}")
        ctx = "\n".join(parts)
        while estimate_tokens(ctx) > self.max_input_tokens and len(parts) > 2:
            # drop oldest DONE entries first, then trim STEP tail
            if len(parts) > 3:
                parts.pop(2)
            else:
                parts[-1] = parts[-1][: int(len(parts[-1]) * 0.8)]
            ctx = "\n".join(parts)
        return ctx

    # ------------------------------------------------------------------
    # checkpoint persistence (liveflow.db -> session_checkpoints)
    # ------------------------------------------------------------------
    def create_checkpoint(self, pending_action: Optional[str] = None) -> Dict[str, Any]:
        if self.state is None:
            raise RuntimeError("session not started")
        self.state.pending_action = pending_action if pending_action is not None else self.state.pending_action
        checkpoint = {
            "active_goal": self.state.active_goal,
            "completed_steps": self.state.completed_steps,
            "pending_action": self.state.pending_action,
            "ui_state": self.state.ui_state,
        }
        checkpoint_id = f"cp-{int(time.time()*1000):x}-{secrets.token_hex(3)}"
        completed_json = json.dumps(checkpoint["completed_steps"], ensure_ascii=False)
        ui_json = json.dumps(checkpoint["ui_state"], ensure_ascii=False)
        conn = sqlite3.connect(str(self.db_path))
        try:
            conn.execute(
                "INSERT INTO session_checkpoints(checkpoint_id, session_id, step_index, active_goal, "
                "completed_steps_json, pending_action, ui_state_json, token_budget_used, created_at) "
                "VALUES(?,?,?,?,?,?,?,?,?)",
                (checkpoint_id, self.session_id, len(self.state.completed_steps),
                 checkpoint["active_goal"], completed_json, checkpoint["pending_action"],
                 ui_json, self.state.token_budget_used, _utcnow()))
            conn.commit()
        finally:
            conn.close()
        # condense: drop raw steps older than the recent window (context slimming)
        if len(self.state.steps) > 2:
            self.state.steps = self.state.steps[-2:]
        return {"checkpoint_id": checkpoint_id,
                "completed": len(self.state.completed_steps),
                "tokens": self.state.token_budget_used}

    def load_checkpoint(self, checkpoint_id: str) -> Optional[Dict[str, Any]]:
        conn = sqlite3.connect(str(self.db_path))
        try:
            row = conn.execute(
                "SELECT active_goal, completed_steps_json, pending_action, ui_state_json, "
                "token_budget_used FROM session_checkpoints WHERE checkpoint_id=?",
                (checkpoint_id,)).fetchone()
        finally:
            conn.close()
        if not row:
            return None
        return {"active_goal": row[0],
                "completed_steps": json.loads(row[1]),
                "pending_action": row[2],
                "ui_state": json.loads(row[3]),
                "token_budget_used": row[4]}
