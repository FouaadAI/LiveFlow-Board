"""LiveFlow OS - audio/soft_limiter.py

Pure-Python DSP soft limiter (Phase 2b, item 3).

Protects the 2x 1 W / 8 Ohm speakers from clipping/overshoot:
  - recursive gain envelope follower with independent attack and release
    coefficients (smoothing in the gain domain, NOT sample clipping)
  - hard ceiling: no output sample may exceed +/-0.95
  - anti-pop fade-in over the first 4410 samples (100 ms @ 44.1 kHz)

DSP background: a limiter smooths the *gain* over neighbouring samples.
A static gain would clip the loudest peaks; a naive attack/release on the
sample stream distorts. Instead the gain envelope follows the signal
envelope recursively:
  g = (1-attack)*g_prev + attack * desired_gain
where attack < release so gain dips fast on peaks (attack) and recovers
slowly afterwards (release). The desired gain is simply ceiling / |peak|,
clamped to [0, 1]; the envelope is then applied to the sample.
"""

from __future__ import annotations
from typing import Iterable, List

CEILING = 0.95

# Envelope coefficients (per-sample). attack reacts quickly to peaks,
# release lets gain recover slowly to avoid pumping.
ATTACK = 0.12
RELEASE = 0.02

# Anti-pop: gain ramps 0 -> target over the first samples (100 ms @ 44.1 kHz)
FADE_IN_SAMPLES = 4410


class SoftLimiter:
    """Streaming limiter: feed samples, get limited samples back.

    State (envelope, fade position) persists across process() calls, so the
    limiter can be used on chunks (e.g. 20 ms frames) without discontinuities.
    """

    def __init__(self,
                 ceiling: float = CEILING,
                 attack: float = ATTACK,
                 release: float = RELEASE,
                 fade_in_samples: int = FADE_IN_SAMPLES) -> None:
        if not 0.0 < ceiling <= 1.0:
            raise ValueError(f"ceiling must be in (0, 1], got {ceiling}")
        if not 0.0 < attack <= 1.0 or not 0.0 < release <= 1.0:
            raise ValueError("attack/release must be in (0, 1]")
        self.ceiling = float(ceiling)
        self.attack = float(attack)
        self.release = float(release)
        self.fade_in_samples = max(0, int(fade_in_samples))
        self._envelope = 1.0      # current smoothed gain, 1.0 = pass-through
        self._processed = 0       # absolute sample counter for the fade-in
        self._fade_done = self.fade_in_samples == 0

    def reset(self) -> None:
        self._envelope = 1.0
        self._processed = 0
        self._fade_done = self.fade_in_samples == 0

    def process(self, samples: Iterable[float]) -> List[float]:
        """Limit one chunk of float samples (-1.0 .. 1.0). Returns a new list."""
        out: List[float] = []
        env = self._envelope
        ceiling = self.ceiling
        attack = self.attack
        release = self.release
        for sample in samples:
            x = float(sample)
            if x != x:  # reject NaN explicitly (DSP safety)
                x = 0.0
            # clamp insane inputs so the limiter stays stable
            if x > 1.0:
                x = 1.0
            elif x < -1.0:
                x = -1.0

            # 1) static desired gain for this sample: ceiling / |x| (ALWAYS), so even
            #    samples slightly under the ceiling stay strictly under it after env decay
            abs_x = abs(x)
            desired = min(1.0, ceiling / abs_x) if abs_x > 1e-9 else 1.0

            # 2) recursive smooth: attack on the way down (fast dip), release on the way up
            if desired < env:
                env = (1.0 - attack) * env + attack * desired
            else:
                env = (1.0 - release) * env + release * desired

            # 2b) hard per-sample guard: the smoothed envelope alone cannot guarantee
            #     the ceiling on the very first samples (env starts at 1.0). Clamp the
            #     applied gain so |out| <= ceiling ALWAYS, while the envelope keeps
            #     decays smooth for the following samples (no pumping).
            guard = ceiling / abs_x if abs_x > ceiling else 1.0
            applied = min(env, guard)

            # 3) anti-pop fade-in: scale output toward the envelope target
            #    over the first fade_in_samples samples (linear ramp), then
            #    normal limiting resumes; envelope itself stays undistorted
            fade_scale = 1.0
            if not self._fade_done:
                fade_scale = min(1.0, self._processed / self.fade_in_samples)
                if self._processed + 1 >= self.fade_in_samples:
                    self._fade_done = True
            self._processed += 1

            out.append(x * applied * fade_scale)
        self._envelope = env
        return out

    __call__ = process

    def current_gain(self) -> float:
        """Current smoothed gain envelope value (diagnostics)."""
        return self._envelope

    def hard_ceiling_check(self, samples: Iterable[float]) -> bool:
        """True if every |sample| <= ceiling. Used by tests / QA."""
        return all(abs(s) <= self.ceiling + 1e-9 for s in samples)
