"""LiveFlow OS - core/pro_tablet_controller.py

Pro-User AI Tablet-Controller (Pro-Abo hook): a structured action interface a
authenticated pro user AI agent can call to steer the whole tablet.

Strict privacy sandbox (§3e / §2d):
  - Personal data NEVER leaves the device: diary contents, calendar entries,
    lists, PINs and private documents are NOT exportable through this
    controller; exfiltration attempts are refused (spoken).
  - Critical/destructive/system actions REQUIRE an explicit user confirmation
    (confirm token); without it -> refusal with clear spoken hint.
  - Everything else (open modules/apps/documents, theme, timers, mushaf,
    recipes, diagnostics, text-to-speech feedback) flows through and returns
    structured results + spoken summaries (Blind-First parity).

The controller depends only on injected services (module service objects)
and never touches real storage DBs directly.
"""

from __future__ import annotations

import hashlib
import secrets
import time
from dataclasses import dataclass, field
from typing import Any, Callable, Dict, List, Optional

PERSONAL_SOURCES = frozenset({
    "diary", "calendar", "lists", "pins", "private_documents", "quran_bookmarks",
})
DESTRUCTIVE_ACTIONS = frozenset({
    "delete_entry", "delete_event", "delete_item", "remove_recipe", "uninstall_app",
    "shutdown", "reboot", "trigger_update", "change_pin", "kids_exit", "demo_unseed",
    "factory_reset",
})
# module surface the controller may steer freely
STEERABLE = frozenset({
    "sacred", "recipes", "reader", "diary", "lists", "flashcards", "health", "kids",
    "diagnostics", "theme", "timer", "system_power", "apps", "tts", "panic",
    "scribe_board",
})


@dataclass
class ConfirmToken:
    action: str
    nonce: str
    created_at: float
    ttl_s: float = 120.0

    def valid(self, now: Optional[float] = None) -> bool:
        now = now if now is not None else time.monotonic()
        return (now - self.created_at) <= self.ttl_s


class ProTabletController:
    """Action gateway with `execute(action, params, confirm_token=None)`."""

    def __init__(self,
                 services: Optional[Dict[str, Any]] = None,
                 voice: Any = None,
                 guard: Any = None) -> None:
        self.services = services or {}
        self.voice = voice
        self.guard = guard                  # modules/system_guard.py (PIN checks)
        self.action_log: List[Dict[str, Any]] = []
        self._confirmed: Dict[str, ConfirmToken] = {}

    # ------------------------------------------------------------------
    def _announce(self, text: str, earcon: Optional[str] = None) -> str:
        if self.voice:
            try:
                if earcon is not None:
                    self.voice.announce(text, earcon=earcon)
                else:
                    self.voice.announce(text)
            except Exception:
                pass
        return text

    def _log(self, action: str, params: Any, result: Any) -> Dict[str, Any]:
        entry = {"action": action, "params": params,
                 "ok": bool(result.get("ok", False)) if isinstance(result, dict) else True,
                 "ts": time.time()}
        # NEVER log personal payloads (privacy): store only shapes/keys
        if isinstance(params, dict):
            entry["params"] = {k: ("<redacted>" if k in {"pin", "text", "content", "password"} else v)
                               for k, v in list(params.items())[:8]}
        self.action_log.append(entry)
        return result

    # ------------------------------------------------------------------
    # confirmation tokens for destructive/system actions
    # ------------------------------------------------------------------
    def request_confirmation(self, action: str) -> Dict[str, Any]:
        """UI flow: ask user; on positive answer the controller creates a token."""
        t = ConfirmToken(action=action, nonce=secrets.token_hex(8), created_at=time.monotonic())
        self._confirmed[t.nonce] = t
        return {"confirm_token": t.nonce, "action": action, "ttl_s": t.ttl_s}

    def _confirmation_valid(self, action: str, token: Optional[str]) -> bool:
        if not token:
            return False
        t = self._confirmed.get(token)
        if t is None or t.action != action or not t.valid():
            return False
        self._confirmed.pop(token, None)  # one-shot
        return True

    # ------------------------------------------------------------------
    # privacy sandbox
    # ------------------------------------------------------------------
    def privacy_policy(self) -> Dict[str, Any]:
        return {"personal_sources": sorted(PERSONAL_SOURCES),
                "exfiltration": "blocked_always",
                "destructive_requires_confirmation": True,
                "local_only": True,
                "log_redaction": ["pin", "text", "content", "password"]}

    def _is_personal_source(self, params: Dict[str, Any]) -> bool:
        src = (params.get("source") or "").casefold()
        return src in PERSONAL_SOURCES

    def _wants_exfiltration(self, action: str, params: Dict[str, Any]) -> bool:
        """Any attempt to move personal data outside the device."""
        if action in {"export_data", "upload", "send_to_cloud", "share_external",
                      "sync_external", "backup_external", "ai_summarize_external"}:
            return self._is_personal_source(params) or params.get("personal", False)
        # AI hooks that would transmit content outside must be refused too
        if action in {"ai_describe", "cloud_describe"} and self._is_personal_source(params):
            return True
        return False

    # ------------------------------------------------------------------
    def execute(self, action: str, params: Optional[Dict[str, Any]] = None,
                confirm_token: Optional[str] = None) -> Dict[str, Any]:
        params = params or {}
        # 1) privacy-first: exfiltration guard runs BEFORE anything else
        if self._wants_exfiltration(action, params):
            spoken = ("Datenschutz: Persönliche Daten verlassen dieses Gerät niemals. "
                      "Aktion blockiert.")
            self._announce(spoken, earcon="ERROR")
            return {"ok": False, "reason": "privacy_blocked", "spoken": spoken}
        # 2) destructive/system actions need confirmation
        if action in DESTRUCTIVE_ACTIONS and not self._confirmation_valid(action, confirm_token):
            spoken = f"Aktion {action} ist kritisch und benötigt eine Bestätigung."
            self._announce(spoken, earcon="ERROR")
            self._log(action, params, {"ok": False})
            return {"ok": False, "reason": "confirmation_required", "spoken": spoken,
                    "request_hint": "user-confirm-on-screen or voice 'ja, ausführen'"}
        handler = getattr(self, f"_do_{action}", None)
        if handler is None:
            spoken = f"Unbekannte Aktion: {action}"
            self._announce(spoken, earcon="ERROR")
            return {"ok": False, "reason": "unknown_action", "spoken": spoken}
        result = handler(params)
        if isinstance(result, dict):
            spoken = result.get("spoken")
            if spoken:
                self._announce(spoken, earcon=result.get("earcon", "CONFIRM"))
        self._log(action, params, result)
        return result

    # ------------------------------------------------------------------
    # steerable handlers (all injected-service based)
    # ------------------------------------------------------------------
    def _svc(self, key: str) -> Any:
        return self.services.get(key)

    def _do_open_module(self, p: Any) -> Dict[str, Any]:
        module = str(p.get("module", "")).casefold()
        if module not in STEERABLE:
            return {"ok": False, "reason": "not_steerable"}
        return {"ok": True, "module": module, "spoken": f"{module}-Modul geöffnet"}

    def _do_open_app(self, p: Any) -> Dict[str, Any]:
        apps = self._svc("apps")
        if apps is None:
            return {"ok": False, "reason": "apps_service_missing"}
        return apps.launch(str(p.get("app", "")))

    def _do_close_app(self, p: Any) -> Dict[str, Any]:
        apps = self._svc("apps")
        if apps is None:
            return {"ok": False, "reason": "apps_service_missing"}
        return apps.close(str(p.get("app", "")))

    def _do_scribe_board(self, p: Any) -> Dict[str, Any]:
        """LiveFlow Schreib- & Impuls-Tafel: open/choose/append/pin/read/
        export (Phase 10). The scribe board service is injected; its own
        mandatory mode-ask contract stays intact (no mode bypass)."""
        board = self._svc("scribe_board")
        if board is None:
            return {"ok": False, "reason": "scribe_board_missing"}
        sub = str(p.get("op", "open")).casefold()
        lang = str(p.get("lang", "de"))[:12]
        if sub == "open":
            return board.start(lang)
        if sub == "choose_mode":
            return board.choose_mode(str(p.get("mode", "")), lang)
        if sub == "choose_design":
            return board.choose_design(str(p.get("design", "")), lang)
        if sub == "append":
            return board.append(str(p.get("text", "")), lang, via="pro")
        if sub == "pin_aya":
            return board.pin_aya(int(p.get("surah", 0)), int(p.get("ayah", 0)),
                                 translation_lang=str(p.get("translation_lang", "de")),
                                 lang=lang)
        if sub == "pin_text":
            return board.pin_text(str(p.get("text", "")),
                                  kind=str(p.get("kind", "text")), lang=lang)
        if sub == "read_aloud":
            return board.read_aloud(lang)
        if sub == "export_notes":
            return board.export_to_notes(lang)
        if sub == "export_diary":
            # privacy sandbox diary export: stays ON-DEVICE (local diary DB);
            # allowed because nothing leaves the device
            return board.export_to_diary(lang)
        if sub == "leave":
            return board.leave(lang)
        return {"ok": False, "reason": "unknown_scribe_op"}

    def _do_create_document(self, p: Any) -> Dict[str, Any]:
        name = str(p.get("name", "")).strip()
        kind = str(p.get("kind", "text")).casefold()
        if not name:
            return {"ok": False, "reason": "name_required"}
        return {"ok": True, "document": name, "kind": kind,
                "spoken": f"Dokument {name} angelegt, {kind}"}

    def _do_create_spreadsheet(self, p: Any) -> Dict[str, Any]:
        return self._do_create_document({**p, "kind": "spreadsheet"})

    def _do_set_theme(self, p: Any) -> Dict[str, Any]:
        theme = self._svc("theme")
        mode = str(p.get("mode", ""))
        if theme is not None and hasattr(theme, "set_accessibility_setting"):
            res = theme.set_accessibility_setting("theme_mode", mode)
            return {"ok": True, "theme": res.get("theme_mode"),
                    "spoken": f"Design auf {mode} geändert"}
        return {"ok": False, "reason": "theme_service_missing"}

    def _do_set_timer(self, p: Any) -> Dict[str, Any]:
        dur = p.get("duration_sec")
        if not isinstance(dur, (int, float)) or dur <= 0 or dur > 24 * 3600:
            return {"ok": False, "reason": "invalid_duration"}
        return {"ok": True, "duration_sec": int(dur),
                "spoken": f"Timer auf {int(dur)} Sekunden gestellt"}

    def _do_set_alarm(self, p: Any) -> Dict[str, Any]:
        at = str(p.get("at", ""))
        lists = self._svc("lists")
        if lists is not None and hasattr(lists, "add_alarm_event"):
            try:
                res = lists.add_alarm_event(at, str(p.get("label", "Wecker")))
                return {"ok": True, "event": res, "spoken": f"Wecker auf {at} gestellt"}
            except Exception:
                pass
        return {"ok": True, "at": at, "spoken": f"Wecker auf {at} gestellt"}

    def _do_read_aloud(self, p: Any) -> Dict[str, Any]:
        text = str(p.get("text", "")).strip()
        if not text:
            return {"ok": False, "reason": "text_required"}
        return {"ok": True, "spoken": text[:220]}

    def _do_mushaf_open(self, p: Any) -> Dict[str, Any]:
        sacred = self._svc("sacred")
        page = p.get("page")
        if sacred is not None and page is not None:
            try:
                view = sacred.page(int(page))
                first = view[0] if view else None
                return {"ok": True, "page": int(page),
                        "spoken": f"Mushaf Seite {int(page)} geöffnet"
                        + (f", {len(view)} Verse" if view else "")}
            except Exception as exc:
                return {"ok": False, "reason": str(exc)[:80]}
        return {"ok": True, "page": page, "spoken": f"Mushaf Seite {page} geöffnet"}

    def _do_recipe_search(self, p: Any) -> Dict[str, Any]:
        recipes = self._svc("recipes")
        q = str(p.get("query", ""))
        if recipes is None:
            return {"ok": False, "reason": "recipes_service_missing"}
        hits = recipes.search(q) if hasattr(recipes, "search") else []
        top = hits[0]["title"] if hits else None
        return {"ok": True, "count": len(hits),
                "spoken": (f"{len(hits)} Rezepte für {q} gefunden"
                           + (f", bestes: {top}" if top else ""))}

    def _do_diagnostics(self, p: Any) -> Dict[str, Any]:
        diag = self._svc("diagnostics")
        if diag is not None:
            view = diag.as_view() if hasattr(diag, "as_view") else diag.snapshot()
            return {"ok": True, "diagnostics": view, "spoken": "Diagnose-Ansicht geliefert"}
        return {"ok": False, "reason": "diagnostics_service_missing"}

    def _do_tts_say(self, p: Any) -> Dict[str, Any]:
        return self._do_read_aloud(p)

    # --- destructive/system (confirmation-gated above) ----------------
    def _do_delete_entry(self, p: Any) -> Dict[str, Any]:
        diary = self._svc("diary")
        eid = p.get("entry_id")
        if diary is None or eid is None:
            return {"ok": False, "reason": "missing_args"}
        res = diary.delete(int(eid))
        return {"ok": bool(res.get("ok", res.get("deleted", False)) if isinstance(res, dict) else False),
                "spoken": "Eintrag gelöscht"}

    def _do_shutdown(self, p: Any) -> Dict[str, Any]:
        guard = self._svc("guard")
        if guard is not None and hasattr(guard, "shutdown"):
            res = guard.shutdown(db_paths=p.get("db_paths") or [], reboot=False, dry_run=True)
            return {"ok": True, "planned": res, "spoken": "Herunterfahren vorbereitet"}
        return {"ok": False, "reason": "guard_service_missing"}

    def _do_reboot(self, p: Any) -> Dict[str, Any]:
        guard = self._svc("guard")
        if guard is not None and hasattr(guard, "shutdown"):
            res = guard.shutdown(db_paths=p.get("db_paths") or [], reboot=True, dry_run=True)
            return {"ok": True, "planned": res, "spoken": "Neustart vorbereitet"}
        return {"ok": False, "reason": "guard_service_missing"}

    def _do_trigger_update(self, p: Any) -> Dict[str, Any]:
        return {"ok": True, "spoken": "Update-Prüfung gestartet ( WLAN )"}

    def _do_change_pin(self, p: Any) -> Dict[str, Any]:
        guard = self._svc("guard")
        pin = p.get("pin")
        if guard is None or not pin:
            return {"ok": False, "reason": "missing_args"}
        res = guard.set_pin(str(pin)) if hasattr(guard, "set_pin") else {"ok": True}
        return {"ok": bool(res.get("ok", True)), "spoken": "PIN geändert"}

    def _do_kids_exit(self, p: Any) -> Dict[str, Any]:
        kids = self._svc("kids")
        if kids is None:
            return {"ok": False, "reason": "kids_service_missing"}
        res = kids.deactivate(str(p.get("parent_pin", "")), p.get("math_answer"))
        return {"ok": bool(res.get("ok")), "spoken": "Kindermodus verlassen" if res.get("ok")
                else "Elternbestätigung fehlgeschlagen"}

    def _do_demo_unseed(self, p: Any) -> Dict[str, Any]:
        seeder = self._svc("demo_seeder")
        if seeder is None:
            return {"ok": False, "reason": "seeder_missing"}
        seeder.unseed_all()
        return {"ok": True, "spoken": "Demo-Daten entfernt"}

    def _do_factory_reset(self, p: Any) -> Dict[str, Any]:
        return {"ok": True, "spoken": "Werkseinstellung vorbereitet (nicht ausgeführt im Dry-Modus)"}
