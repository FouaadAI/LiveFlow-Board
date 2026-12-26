

# ===========================================================================
# Phase 14: Bewegung 50+ & gelenkschonende Low-Impact-Routinen
# (sanfte Mobilisation · gelenkschonende Kräftigung · Gleichgewicht ·
#  Dehnung · Sitz-/Stand-Varianten · Pausen- & Tempo-Schritte)
# Sachliche, schonende Führung: KEINE medizinischen Heilversprechen;
# jeder Routineabschnitt zeigt Tempo/Pause und den Hinweis auf eigenes
# Tempo + ärztliche Abklärung bei Beschwerden (konstant, i18n-driven).
# ===========================================================================
from __future__ import annotations

from typing import Any, Dict, List

from modules.health_coach import (HealthCoachService, RoutineSession,
                                  _utcnow_iso, _announce)

SENIOR50_ROUTINES: Dict[str, Dict[str, Any]] = {
    "mobilisation_50": {
        "category": "senior50_mobilisation",
        "title_de": "Sanfte Mobilisation 50+",
        "minutes": 8,
        "steps": [
            {"text_de": "Aufrecht sitzen oder stehen, Schultern heben und "
                        "langsam senken (eigenes Tempo)", "timer_sec": 60,
             "pose": "start", "variant": "chair", "breath": "inhale"},
            {"text_de": "Kopfdrehen: langsam rechts, Mitte, links - "
                        "NICHT in Schmerz", "timer_sec": 60,
             "pose": "move", "variant": "chair", "breath": "exhale"},
            {"text_de": "Schulterkreisen rückwärts, kleine Kreise",
             "timer_sec": 60, "pose": "move", "variant": "chair",
             "breath": "neutral"},
            {"text_de": "Handgelenke und Finger kreisen/öffnen/schließen",
             "timer_sec": 45, "pose": "move", "variant": "chair",
             "breath": "neutral"},
            {"text_de": "Pause: aufrecht sitzen, Wasser trinken",
             "timer_sec": 45, "pose": "hold", "variant": "chair",
             "breath": "neutral"},
            {"text_de": "Kniescheiben mobilisieren im Sitz, beidseitig",
             "timer_sec": 60, "pose": "move", "variant": "chair",
             "breath": "exhale"},
            {"text_de": "Knöchelkreisen im Stand oder Sitz, je Seite",
             "timer_sec": 60, "pose": "move", "variant": "stand",
             "breath": "neutral"},
            {"text_de": "Abschluss: tief ein- und langsam ausatmen",
             "timer_sec": 60, "pose": "hold", "variant": "chair",
             "breath": "exhale"},
        ],
    },
    "low_impact_strength_50": {
        "category": "senior50_strength",
        "title_de": "Gelenkschonende Kräftigung 50+",
        "minutes": 10,
        "steps": [
            {"text_de": "Vorbereitung: aufgerichtet, Bauch leicht "
                        "angespannt", "timer_sec": 45, "pose": "start",
             "variant": "stand", "breath": "inhale"},
            {"text_de": "Sit-to-Stand: Stuhl nutzen, langsam 4 Count "
                        "runter (Stuhlvariante)", "timer_sec": 75,
             "pose": "move", "variant": "chair", "breath": "exhale"},
            {"text_de": "Wand-Knee-Beuge: kleine Beuge, Knie in "
                        "Zehrichtung (soft, max. schmerzfrei)", "timer_sec": 75,
             "pose": "move", "variant": "stand", "breath": "exhale"},
            {"text_de": "Pause: stehen, Gewicht auf beide Füße",
             "timer_sec": 45, "pose": "hold", "variant": "stand",
             "breath": "neutral"},
            {"text_de": "Arme heben ohne Gewicht bis Schulterhöhe, "
                        "langsam ab", "timer_sec": 75, "pose": "move",
             "variant": "stand", "breath": "exhale"},
            {"text_de": "Wadenheben am Stuhl, beide/je Seite (Stuhl "
                        "als Schutz)", "timer_sec": 75, "pose": "move",
             "variant": "stand", "breath": "exhale"},
            {"text_de": "Pause: Schulterrollen rückwärts",
             "timer_sec": 45, "pose": "hold", "variant": "stand",
             "breath": "neutral"},
            {"text_de": "Beinschwung rückwärts klein, Wand als Stütze",
             "timer_sec": 75, "pose": "move", "variant": "stand",
             "breath": "exhale"},
            {"text_de": "Abschluss-Dehnung: Oberschenkel leicht, "
                        "kein Ziehen", "timer_sec": 60, "pose": "hold",
             "variant": "stretch", "breath": "exhale"},
        ],
    },
    "balance_50": {
        "category": "senior50_balance",
        "title_de": "Gleichgewicht 50+ (mit Stütze)",
        "minutes": 6,
        "steps": [
            {"text_de": "Vorbereitung: Stuhl/Türrahmen als Stütze "
                        "innerhalb Reichweite", "timer_sec": 45,
             "pose": "start", "variant": "stand", "breath": "neutral"},
            {"text_de": "Standwaage leicht: ein Fuß leicht anheben, "
                        "Stütze nutzen", "timer_sec": 60, "pose": "hold",
             "variant": "balance", "breath": "exhale"},
            {"text_de": "Seite wechseln, weiterhin mit Stütze möglich",
             "timer_sec": 60, "pose": "hold", "variant": "balance",
             "breath": "exhale"},
            {"text_de": "Fuß-Geschlossen-Stand kurz (Stütze bereit)",
             "timer_sec": 45, "pose": "hold", "variant": "stand",
             "breath": "neutral"},
            {"text_de": "Pause: setzen, bewusst atmen", "timer_sec": 45,
             "pose": "hold", "variant": "chair", "breath": "inhale"},
            {"text_de": "Ferse-Zehe-Gang seitlich (Stütze nutzen)",
             "timer_sec": 75, "pose": "move", "variant": "stand",
             "breath": "neutral"},
            {"text_de": "Abschluss: 3 tiefe Atemzüge", "timer_sec": 45,
             "pose": "hold", "variant": "chair", "breath": "exhale"},
        ],
    },
    "stretch_50": {
        "category": "senior50_stretch",
        "title_de": "Sanfte Dehnung 50+",
        "minutes": 7,
        "steps": [
            {"text_de": "Warm-up: Schulterkreisen + Armkreisen klein",
             "timer_sec": 60, "pose": "start", "variant": "stand",
             "breath": "neutral"},
            {"text_de": "Nacken-Seitdehnung leicht, je Seite (nicht "
                        "in Schmerz)", "timer_sec": 60, "pose": "hold",
             "variant": "chair", "breath": "exhale"},
            {"text_de": "Brustdehnung im Türrahmen, sanft (max. "
                        "angenehm)", "timer_sec": 60, "pose": "hold",
             "variant": "stand", "breath": "exhale"},
            {"text_de": "Pause: Wasser trinken, aufrecht", "timer_sec": 45,
             "pose": "hold", "variant": "chair", "breath": "neutral"},
            {"text_de": "Oberschenkel-Dehnung mit Stuhl-Stütze, "
                        "beide Seiten", "timer_sec": 90, "pose": "hold",
             "variant": "stand", "breath": "exhale"},
            {"text_de": "Waden-Dehnung an der Wand, beide Seiten",
             "timer_sec": 75, "pose": "hold", "variant": "stand",
             "breath": "exhale"},
            {"text_de": "Abschluss: Rücken sanft runden/richten", "timer_sec": 60,
             "pose": "move", "variant": "chair", "breath": "exhale"},
        ],
    },
}

SENIOR50_SAFETY_NOTE_DE = ("Schonendes Tempo, eigene Grenzen respektieren — "
                           "bei Schmerzen oder Beschwerden abbrechen und "
                           "ärztlich abklären. Kein Heilversprechen: "
                           "Allgemeine Fitness-Führung, keine Therapie.")


class HealthCoachSeniorMixin:
    """Phase 14 low-impact 50+ routines with generated SVG step visuals +
    spoken guidance; structured, joint-safe, pause/tempo steps; NO medical
    claims (safety note carried on every surface)."""

    # ------------------------------------------------------------------
    def senior50_routines(self) -> List[Dict[str, Any]]:
        """Structured view of the 50+ routines (+ SVG preview per step)."""
        from ui import svg_visuals
        from modules import i18n
        out = []
        for slug, defn in SENIOR50_ROUTINES.items():
            steps = []
            for i, s in enumerate(defn["steps"], start=1):
                frame = svg_visuals.exercise_frame(
                    s["text_de"][:48], pose=s["pose"], variant=s["variant"],
                    breath=s["breath"], joint_safe=True, text_dir="ltr")
                pict = svg_visuals.pictogram(
                    "breath" if s["breath"] in ("inhale", "exhale")
                    else "chair" if s["variant"] == "chair"
                    else "stand")
                steps.append({
                    "step": i, "text": s["text_de"],
                    "timer_sec": s["timer_sec"],
                    "pose": s["pose"], "variant": s["variant"],
                    "breath": s["breath"],
                    "svg": frame["svg"], "pictogram_svg": pict["svg"],
                })
            out.append({
                "slug": slug,
                "title": defn["title_de"],
                "category": defn["category"],
                "duration_sec": defn["minutes"] * 60,
                "steps": steps,
                "step_count": len(steps),
                "safety_note": SENIOR50_SAFETY_NOTE_DE,
                "spoken_summary": (
                    f"Routine 50+ bereit: {defn['title_de']}, "
                    f"{len(steps)} Schritte, {defn['minutes']} Minuten. "
                    + SENIOR50_SAFETY_NOTE_DE)
            })
        return out

    # ------------------------------------------------------------------
    def start_senior50_routine(self, slug: str) -> Dict[str, Any]:
        """Open a 50+ routine session (SVG step flows + guidance contract
        identical to the Phase-3 session shape; in-memory only)."""
        from modules import i18n
        routines = {r["slug"]: r for r in self.senior50_routines()}
        if slug not in routines:
            raise ValueError("unknown senior50 routine slug '" + slug + "'")
        view = routines[slug]
        session = RoutineSession(routine_id=90_000 +
                                 int(list(SENIOR50_ROUTINES).index(slug)) + 1,
                                 slug=slug, steps=view["steps"],
                                 started_at=_utcnow_iso())
        self._sessions[session.routine_id] = session
        summary = view["spoken_summary"]
        _announce(self.voice, summary)
        return {"ok": True, "routine_id": session.routine_id, "slug": slug,
                "title": view["title"], "category": view["category"],
                "duration_sec": view["duration_sec"],
                "steps": view["steps"], "total_steps": view["step_count"],
                "safety_note": view["safety_note"],
                "session": session,
                "spoken_summary": summary}

    # ------------------------------------------------------------------
    def senior50_safety_note(self, lang: str = "de") -> Dict[str, Any]:
        """Constant safety/no-medical-claims note (i18n resolved)."""
        from modules import i18n
        spoken = i18n.t("health.senior50.safety_note", lang)
        if spoken == "health.senior50.safety_note":
            spoken = SENIOR50_SAFETY_NOTE_DE      # offline fallback
        return {"note": spoken, "medical_claims": False,
                "spoken_summary": spoken}


# attach the 50+ surface to the published class (mirrors Phase-14 recipes)
for _name, _method in vars(HealthCoachSeniorMixin).items():
    if not _name.startswith("__") and callable(_method):
        setattr(HealthCoachService, _name, _method)
