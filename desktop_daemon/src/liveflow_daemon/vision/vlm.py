"""VLM fallback for Lane B - a disabled-by-default stub (decision D5).

Fouaad's D5: no vision-language model runs before the EliteBook
benchmark produced real numbers. This module therefore ships the
adapter SHAPE (so Lane B's pipeline has its final structure) with an
implementation that is honestly unavailable: `describe` is never
called by Lane B while `available()` is False, and the status/notes
say "vlm_disabled" instead of inventing a description.

When a later phase wires a real local VLM (llama.cpp class, plan
SS6.2), it must keep the hard timeout: VLM_TIMEOUT_S is the ceiling
after which Lane B answers honestly instead of hanging.
"""

from __future__ import annotations

from .frames import Frame

#: Hard ceiling for any future VLM call (plan SS6.2: 20 s, then an
#: honest "could not be analysed" answer).
VLM_TIMEOUT_S = 20.0


class DisabledVlm:
    engine_name = "none"

    def available(self) -> bool:
        return False

    @property
    def unavailable_reason(self) -> str | None:
        return (
            "VLM is disabled by default (decision D5: no VLM before "
            "the EliteBook benchmark); Lane B answers with OCR only"
        )

    def describe(self, frame: Frame, question: str | None) -> str:
        raise RuntimeError(f"VLM unavailable: {self.unavailable_reason}")


def create_vlm() -> DisabledVlm:
    """Phase 2 always returns the disabled stub (D5)."""
    return DisabledVlm()
