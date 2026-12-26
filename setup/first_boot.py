"""LiveFlow OS - setup/first_boot.py

Echtes "Frisch-gekauft"-Erlebnis: First-Boot state machine over the LIVE
liveflow.db schema (system_meta.first_boot_completed = '0' | '1').

Steps (liveflow_os_reference.md §A First-Boot-Wizard, blind-first aware):
  1. welcome+language     - greeting loop (AccessibilityVoiceEngine), the
                            40 language_packs languages incl. de/en/ar,
                            RTL flip via modules.i18n.is_rtl
  2. theme+font           - light/dark/auto/high_contrast + normal/large/xl
  3. blind_mode           - optional zero-sight (voice wizard parity)
  4. profile+religion     - display_name, primary_lang, user timezone;
                            religion gate: none|islam|christian|judaism
                            (islam unlocks Mushaf + Al-Afasy offline pkg)
  5. emergency            - offline EmergencyCard fields + voice goal
                            (EmergencyGoalStore propose->confirm)
  6. network              - WLAN offline-setup honesty: offline is normal
  7. finish               - writes user_profile + system_meta
                            first_boot_completed='1' (parameterized SQL)
                            and returns the normal home state.

The wizard backend never mutates the storage/ originals: all functions
operate on the open sqlite3 connection the caller owns (device runtime
or isolated first-boot runtime copy).
"""

from __future__ import annotations

import sqlite3
import threading
from datetime import datetime, timezone
from typing import Any, Callable, Dict, List, Optional

from modules import i18n

STEP_ORDER = ("language", "theme", "blind_mode", "profile", "religion",
              "emergency", "network", "finish")

THEME_MODES = ("light", "dark", "auto", "high_contrast")
FONT_SCALES = ("normal", "large", "xl")
RELIGION_MODES = ("none", "islam", "christian", "judaism")
UNIT_SYSTEMS = ("metric", "imperial")
TIME_FORMATS = ("24h", "12h")

GREETING_I18N = {
    "de": "Willkommen bei LiveFlow. Waehlen Sie Ihre Sprache.",
    "en": "Welcome to LiveFlow. Choose your language.",
    "ar": "مرحبًا بك في LiveFlow. اختر لغتك.",
}


def _utcnow_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _get_meta(conn: sqlite3.Connection, key: str) -> Optional[str]:
    row = conn.execute(
        "SELECT value FROM system_meta WHERE key=?", (key,)).fetchone()
    return row[0] if row else None


def is_first_boot(conn: sqlite3.Connection) -> bool:
    """True exactly when the fresh-device flag is '0' (fail-closed:
    missing row/table also reads as first boot). Read-only."""
    try:
        flag = _get_meta(conn, "first_boot_completed")
    except sqlite3.Error:
        return True
    # fresh device: flag '0' or absent
    return flag != "1"


def lang_is_rtl(lang: str) -> bool:
    return i18n.is_rtl(lang)


class FirstBootWizard:
    """Stateful wizard over one sqlite3 connection (the live schema).

    Voice hook (AccessibilityVoiceEngine or test fake) is optional; every
    state transition returns a spoken line for the caption/deaf layer and
    the blind-first wizard parity.
    """

    def __init__(self, conn: sqlite3.Connection,
                 voice: Any = None,
                 goal_store: Any = None) -> None:
        self.conn = conn
        self.voice = voice
        self.goal_store = goal_store
        self._lock = threading.Lock()
        self._step = "language"
        self._data: Dict[str, Any] = {}

    # ------------------------------------------------------------------
    def _say(self, text: str, earcon: Optional[str] = None) -> None:
        if self.voice is None:
            return
        try:
            if earcon:
                self.voice.announce(text, earcon=earcon)
            else:
                self.voice.announce(text)
        except Exception:  # noqa: BLE001 - wizard voice never blocks
            pass

    @property
    def step(self) -> str:
        return self._step

    def state(self, lang: Optional[str] = None) -> Dict[str, Any]:
        """UI payload for the current wizard step (pure read)."""
        lang = lang or self._data.get("lang") or "de"
        base = {"ok": True, "step": self._step, "steps": STEP_ORDER,
                "first_boot": True, "dir": "rtl" if lang_is_rtl(lang)
                else "ltr", "lang": lang, "collected": dict(self._data)}
        if self._step == "language":
            base["languages"] = list(i18n.LANG_40)
            base["greeting"] = GREETING_I18N.get(lang,
                                                 GREETING_I18N["en"])
            base["title"] = i18n.t("setup.title", lang)
            base["prompt"] = i18n.t("setup.choose_lang", lang)
        elif self._step == "theme":
            base["themes"] = list(THEME_MODES)
            base["font_scales"] = list(FONT_SCALES)
            base["title"] = i18n.t("setup.title", lang)
            base["prompt"] = i18n.t("setup.choose_theme", lang)
        elif self._step == "blind_mode":
            base["title"] = i18n.t("setup.title", lang)
            base["prompt"] = i18n.t("setup.blind_question", lang)
        elif self._step == "profile":
            base["units"] = list(UNIT_SYSTEMS)
            base["time_formats"] = list(TIME_FORMATS)
            base["title"] = i18n.t("setup.title", lang)
            base["prompt"] = i18n.t("setup.profile_prompt", lang)
        elif self._step == "religion":
            base["religion_modes"] = list(RELIGION_MODES)
            base["title"] = i18n.t("setup.title", lang)
            base["prompt"] = i18n.t("setup.religion_prompt", lang)
        elif self._step == "emergency":
            base["title"] = i18n.t("travel.emergency", lang)
            base["prompt"] = i18n.t("setup.emergency_prompt", lang)
            if self.goal_store is not None:
                base["goal"] = self.goal_store.get()
        elif self._step == "network":
            base["title"] = i18n.t("setup.title", lang)
            base["prompt"] = i18n.t("setup.network_prompt", lang)
            base["offline_note"] = i18n.t("offline.normal_hint", lang)
        elif self._step == "finish":
            base["title"] = i18n.t("setup.title", lang)
            base["prompt"] = i18n.t("setup.finish_prompt", lang)
        return base

    # ------------------------------------------------------------------
    # step handlers
    # ------------------------------------------------------------------
    def choose_language(self, lang: str, secondary: Optional[str] = None
                        ) -> Dict[str, Any]:
        lang = (lang or "en").strip().lower()
        if lang not in i18n.LANG_40:
            raise ValueError(f"language must be one of {i18n.LANG_40}")
        if secondary is not None:
            secondary = secondary.strip().lower()
            if secondary and secondary not in i18n.LANG_40:
                raise ValueError(f"secondary must be one of {i18n.LANG_40}")
        with self._lock:
            self._data["lang"] = lang
            self._data["secondary_lang"] = secondary
            self._data["dir_rtl"] = lang_is_rtl(lang)
            self._step_next("language")
        self._say(i18n.t("setup.choose_theme", lang), "NAV_TOP")
        return {"ok": True, "chosen": lang, "secondary": secondary,
                "dir": "rtl" if lang_is_rtl(lang) else "ltr"}

    def choose_theme(self, theme: str, font_scale: str = "normal"
                     ) -> Dict[str, Any]:
        if theme not in THEME_MODES:
            raise ValueError(f"theme must be one of {THEME_MODES}")
        if font_scale not in FONT_SCALES:
            raise ValueError(f"font_scale must be one of {FONT_SCALES}")
        with self._lock:
            self._data["theme"] = theme
            self._data["font_scale"] = font_scale
            self._step_next("theme")
        return {"ok": True, "theme": theme, "font_scale": font_scale}

    def choose_blind_mode(self, enabled: bool) -> Dict[str, Any]:
        enabled = bool(enabled)
        with self._lock:
            self._data["blind_mode"] = enabled
            self._step_next("blind_mode")
        if enabled and self.voice is not None:
            eng = self.voice
            setter = getattr(eng, "enable_blind_mode", None)
            if callable(setter):
                setter()
        return {"ok": True, "blind_mode": enabled}

    def set_profile(self, display_name: Optional[str] = None,
                    timezone_name: str = "UTC",
                    unit_system: str = "metric",
                    time_format: str = "24h") -> Dict[str, Any]:
        if unit_system not in UNIT_SYSTEMS:
            raise ValueError(f"unit_system must be one of {UNIT_SYSTEMS}")
        if time_format not in TIME_FORMATS:
            raise ValueError(f"time_format must be one of {TIME_FORMATS}")
        if display_name is not None and (not isinstance(display_name, str)
                                         or len(display_name) > 60):
            raise ValueError("display_name must be a short string")
        with self._lock:
            self._data["display_name"] = (display_name or "").strip() \
                or None
            self._data["timezone"] = (timezone_name or "UTC").strip()[:40]
            self._data["unit_system"] = unit_system
            self._data["time_format"] = time_format
            self._step_next("profile")
        return {"ok": True}

    def choose_religion(self, mode: str) -> Dict[str, Any]:
        if mode not in RELIGION_MODES:
            raise ValueError(f"religion mode must be one of "
                             f"{RELIGION_MODES}")
        with self._lock:
            self._data["religion_mode"] = mode
            self._step_next("religion")
        return {"ok": True, "religion_mode": mode}

    def set_emergency(self, blood_group: Optional[str] = None,
                      allergies: Optional[List[str]] = None,
                      contacts: Optional[List[Dict[str, str]]] = None,
                      emergency_card: Any = None) -> Dict[str, Any]:
        """Persist the offline emergency card fields (card injected: the
        real EmergencyCard on its OWN emergency.db in the runtime)."""
        card = emergency_card or _DuckCard()
        if blood_group is not None and (not isinstance(blood_group, str)
                                        or len(blood_group) > 8):
            raise ValueError("blood_group must be a short string")
        if allergies is not None and not isinstance(allergies, list):
            raise ValueError("allergies must be a list")
        if contacts is not None and not isinstance(contacts, list):
            raise ValueError("contacts must be a list")
        res = card.set(blood_group=blood_group, allergies=allergies,
                       contacts=contacts)
        with self._lock:
            self._data["emergency_card"] = {"set": bool(res.get("ok"))}
            self._step_next("emergency")
        return {"ok": True, "card": res}

    def set_emergency_goal_voice(self, kind: str, label: str,
                                 detail: str = "") -> Dict[str, Any]:
        """Voice emergency target through the REAL EmergencyGoalStore
        (propose -> confirm on the runtime emergency.db copy)."""
        if self.goal_store is None:
            raise LookupError("no goal store wired")
        if kind not in ("contact", "care_center", "custom"):
            raise ValueError("kind must be contact|care_center|custom")
        self.goal_store.propose(kind, label, detail)
        res = self.goal_store.confirm(kind, label, detail)
        with self._lock:
            self._data["emergency_goal"] = res
        return res

    def network(self, wlan_connected: bool = False) -> Dict[str, Any]:
        """Honest network step: offline-first, the wizard never requires
        internet (100 % offline contract, afasy preinstalled etc.)."""
        with self._lock:
            self._data["wlan"] = bool(wlan_connected)
            self._step_next("network")
        return {"ok": True, "wlan": bool(wlan_connected),
                "offline_continue": True}

    # ------------------------------------------------------------------
    def finish(self) -> Dict[str, Any]:
        """Write user_profile + system_meta (parameterized SQL only).

        The real DB the kiosk reads afterwards; religion_mode=islam arms
        the afasy setup gate on the SAME copy the gate proxy reads."""
        with self._lock:
            d = dict(self._data)
            lang = d.get("lang") or "en"
            now = _utcnow_iso()
            # user_profile (id=1 must exist per tools/init_liveflow_db.py)
            self.conn.execute(
                "UPDATE user_profile SET display_name=?, primary_lang=?, "
                "secondary_lang=?, timezone=?, unit_system=?, time_format=?, "
                "religion_mode=?, updated_at=? WHERE id=1",
                (d.get("display_name"), lang, d.get("secondary_lang"),
                 d.get("timezone") or "UTC", d.get("unit_system") or "metric",
                 d.get("time_format") or "24h",
                 d.get("religion_mode") or "none", now))
            self.conn.execute(
                "UPDATE system_meta SET value='1', updated_at=? WHERE "
                "key='first_boot_completed'", (now,))
            if d.get("theme"):
                # theme lives in the kiosk runtime; persisted via marker row
                self.conn.execute(
                    "INSERT INTO system_meta(key, value, updated_at) "
                    "VALUES('theme_mode', ?, ?) "
                    "ON CONFLICT(key) DO UPDATE SET value=excluded.value, "
                    "updated_at=excluded.updated_at",
                    (str(d.get("theme")), now))
                self.conn.execute(
                    "INSERT INTO system_meta(key, value, updated_at) "
                    "VALUES('font_scale', ?, ?) "
                    "ON CONFLICT(key) DO UPDATE SET value=excluded.value, "
                    "updated_at=excluded.updated_at",
                    (str(d.get("font_scale") or "normal"), now))
            self.conn.commit()
            self._step = "done"
        spoken = i18n.t("setup.finish_done", lang)
        self._say(spoken, "CONFIRM")
        return {"ok": True, "first_boot_completed": True,
                "profile": {"lang": lang,
                            "religion_mode": d.get("religion_mode")},
                "theme": d.get("theme"), "font_scale": d.get("font_scale"),
                "spoken": spoken}

    # ------------------------------------------------------------------
    def _step_next(self, completed: str) -> None:
        try:
            i = STEP_ORDER.index(completed)
        except ValueError:
            return
        self._step = STEP_ORDER[min(i + 1, len(STEP_ORDER) - 1)]


class _DuckCard:
    """Fallback no-db card duck (keeps the wizard testable standalone)."""

    def set(self, **kw: Any) -> Dict[str, Any]:
        return {"ok": True, "duck": True}


__all__ = ["FirstBootWizard", "is_first_boot", "STEP_ORDER", "THEME_MODES",
           "FONT_SCALES", "RELIGION_MODES", "GREETING_I18N", "lang_is_rtl"]
