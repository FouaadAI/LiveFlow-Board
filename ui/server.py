"""LiveFlow OS - ui/server.py

Offline web-kiosk UI server (Phase 4) over stdlib http.server only.

One process serves:
  - the single generated HTML kiosk shell (no external assets) on non-/api
    paths, including the /mushaf reader page (RTL + parchment/night colors),
    the touch-explorer accessibility contract (data-announce/data-action) and
    the permanent bottom bar (Zurueck / Alles stoppen / display-off toggle).
  - a JSON API over the service objects injected via ``services``. Every
    route degrades gracefully when a service is absent (HTTP 503 JSON
    error) - the kiosk never crashes a core screen.

Security contract (.github/instructions/security.instructions.md):
  - binds to 127.0.0.1 only; port injectable (default 8080)
  - every API input is validated (types, ranges, whitelists) before use
  - JSON bodies size-capped (MAX_BODY_BYTES) and parsed defensively;
    malformed JSON -> HTTP 400, never a traceback
  - no eval/exec, no string-built SQL; route dispatch uses fixed keys
  - HTML is generated from trusted literals plus html.escape()d dynamic
    values (XSS prevention)

The route table is testable without sockets: LiveFlowUI.route() returns
(status, body, content_type) tuples; start()/stop() wrap the
ThreadingHTTPServer for the device runtime.
"""

from __future__ import annotations

import html as _html
import json
import sqlite3
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Callable, Dict, Optional, Tuple, Union

import ui.theme as theme_mod
from modules import i18n as _i18n_mod

# -----------------------------------------------------------------------
# constants
# -----------------------------------------------------------------------
DEFAULT_HOST = "127.0.0.1"          # kiosk: loopback only, never exposed
DEFAULT_PORT = 8080
MAX_BODY_BYTES = 64 * 1024          # JSON body cap (security requirement)

SPEECH_BADGE_STATES = ("listening", "processing", "speaking", "cancelled", "idle")
SPEECH_BADGE_LABELS = {"listening": "LISTENING", "processing": "PROCESSING",
                       "speaking": "SPEAKING", "cancelled": "CANCELLED",
                       "idle": "IDLE"}

RTL_LANGS = ("ar", "he", "fa", "ur")
THEME_MODES = ("auto", "light", "dark", "high_contrast")
LIST_TYPES = ("shopping", "todo", "note")
MUSHAF_PAYLOAD_CAP = 40             # max ayat serialized for one page view

# Phase 8 contexts + module keys (keyboard dispatcher parity)
PHASE8_CONTEXTS = ("reader", "mushaf", "kids_canvas", "recipes", "diary",
                   "notes_calc", "lists_calendar", "flashcards", "health_coach",
                   "travel_emergency", "pro_controller", "home")
PHASE8_MODULE_KEYS = {"1": "mushaf", "2": "recipes", "3": "reader",
                      "4": "diary", "5": "lists_calendar", "6": "flashcards",
                      "7": "health_coach", "8": "kids_canvas",
                      "9": "documents"}
PHASE8_POWER_EVENTS = ("short", "double", "long")


def _err(message: str, **extra: Any) -> Dict[str, Any]:
    """Uniform JSON error envelope (no stack traces leaked to the client)."""
    return {"error": True, "message": str(message)[:200], **extra}


# -----------------------------------------------------------------------
# LiveFlowUI
# -----------------------------------------------------------------------
class LiveFlowUI:
    """Offline kiosk UI: single stdlib HTTP server + pure route dispatch.

    services: dict with optional entries (all degrade gracefully):
      'sacred'        SacredIslamService        (modules/sacred_islam)
      'recipes'       RecipesEngine             (modules/recipes_engine)
      'reader'        ReaderService             (modules/reader)
      'diary'         DiaryService              (modules/diary)
      'lists'         ListsCalendarService      (modules/lists_calendar)
      'flashcards'    FlashcardsService         (modules/flashcards)
      'health'        HealthCoachService        (modules/health_coach)
      'kids'          KidsMode                  (modules/kids_mode)
      'voice'         AccessibilityVoiceEngine  (audio/accessibility_voice)
      'guard'         SystemGuard               (modules/system_guard)
      'diagnostics'   DiagnosticsSnapshot       (modules/diagnostics)
      'theme'         runtime theme persistence hook (current_mode())
      'offline'       OfflineState              (core/offline_state)
      'power'         PowerManager              (core/power_manager)
      'speech_status' SpeechStatusMachine       (audio/speech_status)
      'panic'         PanicStop                 (modules/panic_stop)
      'seed'          DemoSeeder                (modules/demo_seed)
    """

    def __init__(self, services: Optional[Dict[str, Any]] = None,
                 port: int = DEFAULT_PORT, host: str = DEFAULT_HOST) -> None:
        if not isinstance(port, int) or isinstance(port, bool) \
                or not 1 <= port <= 65535:
            raise ValueError(f"port must be int 1..65535, got {port}")
        self.services: Dict[str, Any] = dict(services or {})
        self.host = host
        self.port = port
        self._theme_lock = threading.Lock()
        self._theme_mode: Optional[str] = None     # None -> follow 'auto'
        self._font_scale: str = "normal"
        self._server: Optional[ThreadingHTTPServer] = None
        self._server_thread: Optional[threading.Thread] = None

    # ------------------------------------------------------------------
    # server lifecycle (real sockets; only used on the device runtime)
    # ------------------------------------------------------------------
    def start(self) -> ThreadingHTTPServer:
        """Bind ThreadingHTTPServer (loopback only) and serve in a daemon
        thread; returns the running server for tests/diagnostics."""
        if self._server is not None:
            raise RuntimeError("server already started")
        try:
            self._server = ThreadingHTTPServer((self.host, self.port),
                                               _make_handler(self))
        except OSError:
            self._server = None
            raise
        self._server_thread = threading.Thread(
            target=self._server.serve_forever, name="liveflow-ui-kiosk",
            daemon=True)
        self._server_thread.start()
        return self._server

    def stop(self) -> None:
        """Shutdown the HTTP server and join its serve thread."""
        if self._server is None:
            return
        try:
            self._server.shutdown()
            self._server.server_close()
        finally:
            if self._server_thread is not None:
                self._server_thread.join(timeout=5)
            self._server = None
            self._server_thread = None

    # ------------------------------------------------------------------
    # theme state (in-memory persistence + optional runtime hook)
    # ------------------------------------------------------------------
    def current_theme_mode(self) -> str:
        """Currently set theme mode; falls back to 'auto' never set."""
        with self._theme_lock:
            mode = self._theme_mode
        if mode:
            return mode
        svc = self.services.get("theme")
        if svc is not None:
            hook = getattr(svc, "current_mode", None)
            if callable(hook):
                try:
                    mode = str(hook()).strip().lower()
                except Exception:
                    mode = None
                if mode in THEME_MODES:
                    return mode
        return "auto"

    def theme_state(self) -> Dict[str, Any]:
        with self._theme_lock:
            font_scale = self._font_scale
        return {"mode": self.current_theme_mode(), "font_scale": font_scale}

    def set_theme(self, mode: str, font_scale: Optional[str] = None) -> Dict[str, Any]:
        """Persist the theme mode (in-memory; announces via voice hook)."""
        resolved = theme_mod.resolve_theme(mode)  # validates incl. high_contrast
        with self._theme_lock:
            self._theme_mode = resolved
            if font_scale is not None:
                font_scale = str(font_scale).strip().lower()
                if font_scale not in theme_mod.FONT_SCALE_BASE_PX:
                    raise ValueError(f"font_scale must be one of "
                                     f"{sorted(theme_mod.FONT_SCALE_BASE_PX)}")
                self._font_scale = font_scale
        _announce(self.services.get("voice"), f"Designmodus {resolved}")
        return {"ok": True, "mode": resolved, "font_scale": self._font_scale}

    # ------------------------------------------------------------------
    # speech badge helpers (used by routes and the shell renderer)
    # ------------------------------------------------------------------
    @staticmethod
    def speech_badge_from_state(state: Optional[str]) -> Dict[str, str]:
        normalized = (state or "idle").strip().lower()
        if normalized not in SPEECH_BADGE_STATES:
            normalized = "idle"
        return {"state": normalized, "label": SPEECH_BADGE_LABELS[normalized]}

    def current_speech_state(self) -> Optional[str]:
        ss = self.services.get("speech_status")
        if ss is None:
            return None
        raw = getattr(ss, "state", None)
        if callable(raw):
            try:
                raw = raw()
            except Exception:
                raw = None
        if raw is None and isinstance(ss, dict):
            raw = ss.get("state")
        if raw is None:
            return None
        return str(raw).strip().lower()

    # =================================================================
    # route dispatch (no sockets: tests call route()/handle() directly)
    # =================================================================
    def route(self, path: str, method: str = "GET",
              body: Optional[Union[str, bytes]] = None) -> Tuple[int, Any, str]:
        """Pure dispatch entry: returns (status, body, content_type)."""
        if not isinstance(path, str) or not path.strip():
            return 400, _err("path must be a non-empty string"), "application/json"
        method = (method or "GET").upper()
        path = path.strip()
        if not path.startswith("/"):
            path = "/" + path
        route_path, _, query = path.partition("?")

        if route_path.startswith("/api") or route_path == "/api":
            params: Dict[str, str] = {}
            body_dict: Dict[str, Any] = {}
            try:
                params = _parse_query(query)
                if method == "POST":
                    if body not in (None, ""):
                        if isinstance(body, bytes):
                            if len(body) > MAX_BODY_BYTES:
                                return 413, _err("payload too large (max 64 KB)"), \
                                    "application/json"
                            body = body.decode("utf-8", "strict")
                        elif isinstance(body, str):
                            if len(body) > MAX_BODY_BYTES:
                                return 413, _err("payload too large (max 64 KB)"), \
                                    "application/json"
                        else:
                            return 400, _err("body must be str or bytes"), \
                                "application/json"
                        body_dict = parse_json_body(body)
                elif method not in ("GET",):
                    return 405, _err(f"method '{method}' not allowed, GET/POST only"), \
                        "application/json"
            except (ValueError, UnicodeDecodeError) as exc:
                return 400, _err(str(exc)), "application/json"
            return self.handle(route_path, params, body_dict, method)

        if method != "GET":
            return 405, _err("only GET is supported for page routes"), \
                "application/json"
        return self.render_shell(route_path, _parse_query(query))

    # ---- Phase 7: productivity apps + pro controller (additive) ----
    def _productivity_routes(self, path: str, method: str, body: dict):
        apps = self.services.get("productivity_apps")
        controller = self.services.get("pro_controller")
        if path == "/api/apps/catalog" and method == "GET":
            if apps is None:
                return 503, {"error": "productivity_apps_missing"}, "application/json"
            return 200, apps.catalog_view(), "application/json"
        if path == "/api/apps/install" and method == "POST":
            if apps is None:
                return 503, {"error": "productivity_apps_missing"}, "application/json"
            res = apps.install(str(body.get("name", "")))
            return 200 if res.get("ok") else 400, res, "application/json"
        if path == "/api/apps/uninstall" and method == "POST":
            if apps is None:
                return 503, {"error": "productivity_apps_missing"}, "application/json"
            res = apps.uninstall(str(body.get("name", "")))
            return 200, res, "application/json"
        if path == "/api/apps/launch" and method == "POST":
            if apps is None:
                return 503, {"error": "productivity_apps_missing"}, "application/json"
            res = apps.launch(str(body.get("name", "")))
            return 200 if res.get("ok") else 400, res, "application/json"
        if path == "/api/apps/close" and method == "POST":
            if apps is None:
                return 503, {"error": "productivity_apps_missing"}, "application/json"
            res = apps.manager.close(str(body.get("name", "")), reason="ui")
            return 200 if res.get("ok") else 400, res, "application/json"
        if path == "/api/pro/execute" and method == "POST":
            if controller is None:
                return 503, {"error": "pro_controller_missing"}, "application/json"
            res = controller.execute(str(body.get("action", "")),
                                     body.get("params") or {},
                                     confirm_token=body.get("confirm_token"))
            return 200 if res.get("ok") else 400, res, "application/json"
        if path == "/api/pro/privacy" and method == "GET":
            if controller is None:
                return 503, {"error": "pro_controller_missing"}, "application/json"
            return 200, controller.privacy_policy(), "application/json"
        return None

    def handle(self, route_path: str, params: Dict[str, str],
               body: Dict[str, Any], method: str = "GET"
               ) -> Tuple[int, Any, str]:
        """JSON-API dispatch (pure). Returns (status, payload, content_type)."""
        # Phase 7 (additive): productivity apps + pro controller routes
        prod = self._productivity_routes(route_path, method, body)
        if prod is not None:
            return prod
        methods = API_ROUTES.get(route_path)
        if methods is None:
            # path-parameter fallback: /api/mushaf/page/{n} - any single
            # segment suffix maps onto the page route; validation (integer,
            # range) happens inside the handler, so 'abc' becomes 400.
            if route_path.startswith("/api/mushaf/page/") and \
                    "/" not in route_path[len("/api/mushaf/page/"):]:
                tail = route_path[len("/api/mushaf/page/"):].strip()
                if tail:
                    params = dict(params)
                    params["page"] = tail
                    methods = API_ROUTES.get("/api/mushaf/page")
                    route_path = "/api/mushaf/page"
            if methods is None:
                return 404, _err(f"unknown api route '{route_path}'"), \
                    "application/json"
        handler = methods.get(method)
        if handler is None:
            return 405, _err(f"{method} not allowed on '{route_path}'"), \
                "application/json"
        try:
            return handler(self, params, body)
        except LookupError as exc:
            return 503, _err(str(exc)), "application/json"
        except ValueError as exc:
            return 400, _err(str(exc)), "application/json"
        except sqlite3.Error:
            return 500, _err("storage error (database)", storage_error=True), \
                "application/json"
        except Exception as exc:  # noqa: BLE001 - kiosk must not leak tracebacks
            return 500, _err(f"{type(exc).__name__}: {exc}"), "application/json"

    # ------------------------------------------------------------------
    # HTML kiosk shell
    # ------------------------------------------------------------------
    def render_shell(self, route_path: str, params: Dict[str, str]
                     ) -> Tuple[int, str, str]:
        """One generated HTML document for any non-/api path (kiosk shell)."""
        mode = self.current_theme_mode()
        resolved = theme_mod.resolve_theme(mode)
        st = self.theme_state()
        spec = theme_mod.THEMES.get(resolved, theme_mod.THEME_LIGHT)

        badge = self.speech_badge_from_state(self.current_speech_state())

        is_mushaf = route_path.startswith("/mushaf")
        lang_code = (params.get("lang") or params.get("lang_code") or "").strip().lstrip("/").lower()
        if not lang_code:
            # real device: the primary language comes from the user profile
            # (first-boot wizard writes primary_lang; query params win).
            lang_hook = self.services.get("profile_lang")
            if lang_hook is not None:
                try:
                    lang_code = str(lang_hook() or "").strip().lower()[:12]
                except Exception:
                    lang_code = ""
        rtl = is_mushaf or lang_code in RTL_LANGS
        html_dir = "rtl" if rtl else "ltr"

        # Phase 8: mic-mute badge + caption title from live services
        mic_vals = {"muted_class": "", "muted_icon": "", "mic_badge_label": ""}
        guard = self.services.get("guard")
        mic = getattr(guard, "mic_mute", None) if guard is not None else None
        if mic is not None:
            try:
                b = mic.badge(lang_code or "de")
                mic_vals["mic_badge_label"] = _html.escape(b.get("label") or "")
                mic_vals["muted_icon"] = "🔇" if b.get("mic_muted") else ""
                mic_vals["muted_class"] = " is-muted" if b.get("mic_muted") else ""
            except Exception:
                pass

        body_classes = [f"theme-{resolved}", f"data-font-scale-{st['font_scale']}"]

        style = _render_shell_css(spec, resolved, st["font_scale"])
        body_html = _render_shell_body(badge, is_mushaf, mic_vals)
        doc = _render_shell_doc(html_dir, style, body_classes, body_html,
                                route_path=route_path, lang=lang_code,
                                services=self.services)
        return 200, doc, "text/html; charset=utf-8"


# -----------------------------------------------------------------------
# shell renderers (fixed-key % maps: str.format is unusable, CSS has braces)
# -----------------------------------------------------------------------
def _render_shell_css(spec: theme_mod.ThemeSpec, resolved: str,
                      font_scale: str) -> str:
    parts = [_SHELL_CSS_STATIC, spec.apply_to_css_vars()]
    scale_vars = theme_mod.css_font_scale(font_scale)["vars"]
    rendered = "; ".join(f"--{k}: {v}" for k, v in scale_vars.items())
    parts.append(f'html[data-font-scale="{font_scale}"] {{ {rendered}; }}')
    if spec.extras:
        lines = "; ".join(f"{k.replace('_', '-')}: {v}"
                          for k, v in sorted(spec.extras.items()))
        parts.append(f'body.theme-high_contrast {{ {lines}; }}')
    return "\n".join(parts)


def _render_shell_body(badge: Dict[str, str], is_mushaf: bool,
                       mic_vals: Optional[Dict[str, str]] = None) -> str:
    label = _html.escape(badge["label"])
    state = _html.escape(badge["state"])
    vals: Dict[str, str] = {"speech_label": label, "speech_state": state,
                            "muted_class": "", "muted_icon": "",
                            "mic_badge_label": ""}
    if mic_vals:
        vals.update(mic_vals)
    body = _SHELL_BODY % vals
    if is_mushaf:
        body += "\n" + _MUSHAF_SKELETON
    return body


def _render_shell_doc(html_dir: str, style: str, body_classes: list,
                      body_html: str, route_path: str = "/",
                      lang: str = "", services: Optional[Dict[str, Any]] = None
                      ) -> str:
    class_attr = _html.escape(" ".join(c for c in body_classes if c))
    head = _SHELL_HEAD_TEMPLATE % {"html_dir": html_dir}
    home_html = _home_screen_html(services or {}, route_path, lang)
    if home_html:
        # the home/module content IS the <main> body (no empty skeleton)
        body_html = body_html.replace(
            '<main class="content" id="content"></main>',
            '<main class="content" id="content">\n' + home_html
            + '\n</main>', 1)
    return (head + "<style>\n" + style + "\n" + _HOME_CSS + "\n</style>\n"
            "</head>\n<body class=\"" + class_attr + "\">\n"
            + body_html
            + "\n<script>" + _HOME_JS + "</script>"
            + "\n<script>" + _CLIENT_JS + "</script>\n</body>\n</html>\n")


# -----------------------------------------------------------------------
# Phase 4b: home screen + module panels (echter Startbildschirm)
# -----------------------------------------------------------------------
# module tiles: (route, i18n key, svg icon, data-view key)
_HOME_TILES = (
    ("/mushaf", "module.mushaf", "book"),
    ("/module/afasy", "module.afasy", "audio"),
    ("/module/briefing", "module.briefing", "sun"),
    ("/module/recipes", "module.recipes", "pot"),
    ("/module/scribe", "module.scribe", "pen"),
    ("/module/diary", "module.diary", "diary"),
    ("/module/lists_calendar", "module.lists_calendar", "calendar"),
    ("/module/kids", "module.kids", "kids"),
    ("/module/senior50", "module.senior50", "heart"),
    ("/module/emergency", "module.emergency", "alert"),
    ("/module/system", "module.system", "gear"),
)
# view panels: which /api/<route> feeds which tile (data-view -> url)
_HOME_PANELS = {
    "briefing": "/api/briefing",
    "recipes": "/api/recipes/search?q=",
    "diary": "/api/diary/recent",
    "lists_calendar": "/api/calendar/today",
    "kids": "/api/kids/word",
    "senior50": "/api/health/senior50",
    "emergency": "/api/emergency/status",
    "system": "/api/diagnostics",
    "afasy": "/api/afasy/status?surah=112",
    "mushaf": "/api/mushaf/page/504",
}


def _home_tiles_html(lang: str) -> str:
    out = ['<nav class="home-grid" id="home-grid" '
           'aria-label="' + _html.escape(_i18n_mod.t("home.title",
                                                    lang or "de")) + '">']
    for route, key, icon in _HOME_TILES:
        label = _html.escape(_i18n_mod.t(key, lang or "de"))
        view_key = route.split("/")[-1]
        out.append(
            f'<button class="home-tile" data-action="open-module" '
            f'data-nav="{route}" data-view="{view_key}" '
            f'data-announce="{label}">{label}</button>')
    out.append('</nav>')
    return "\n".join(out)


def _home_screen_html(services: Dict[str, Any], route_path: str,
                      lang: str) -> str:
    """Home tile grid on "/", a live module panel on /module/<key>."""
    if route_path != "/" and not route_path.startswith("/module/"):
        return ""
    lang_eff = lang or "de"
    tiles = _home_tiles_html(lang_eff)
    if route_path == "/":
        return ('\n<section class="home-screen" id="home-screen" '
                'data-announce="' + _html.escape(
                    _i18n_mod.t("home.title", lang_eff)) + '">'
                + tiles + '</section>')
    view_key = route_path.split("/")[-1]
    if view_key not in _HOME_PANELS:
        return ('\n<section class="home-screen">' + tiles +
                '</section>')
    label = _html.escape(_i18n_mod.t("module." + view_key, lang_eff))
    back = _html.escape(_i18n_mod.t("home.back_home", lang_eff))
    loading = _html.escape(_i18n_mod.t("home.loading", lang_eff))
    return (f'\n<section class="module-panel" id="module-panel" '
            f'data-view="{view_key}" data-announce="{label}">'
            f'<h2 class="module-title">{label}</h2>'
            f'<div class="module-body" id="module-body">{loading}</div>'
            f'<button class="module-back" id="module-back" '
            f'data-action="navigate-back" data-announce="{back}">{back}'
            f'</button></section>')


_HOME_CSS = """
.home-screen { padding: 14px 12px; }
.home-grid { display: grid; grid-template-columns: repeat(2, 1fr);
             gap: 12px; padding: 4px 0 90px; }
.home-grid[aria-hidden], .home-grid:nth-child(n) { }
.home-tile { padding: 26px 10px; font-size: var(--font-control, 17px);
             border-radius: 14px; border: 2px solid var(--muted);
             background: var(--surface); color: var(--text);
             min-height: 92px; font-weight: 600; }
.module-panel { padding: 16px 14px 100px; }
.module-title { font-size: var(--font-heading, 20px); margin: 4px 0 14px; }
.module-body { background: var(--surface); border: 2px solid var(--muted);
               border-radius: 12px; padding: 14px; min-height: 52vh;
               font-size: var(--font-body, 17px); line-height: 1.5;
               white-space: pre-wrap; }
.module-back { margin-top: 14px; padding: 14px 18px; width: 100%;
               border-radius: 12px; border: 2px solid var(--muted);
               background: var(--bg); color: var(--text);
               font-size: var(--font-control, 17px); min-height: 52px; }
[dir="rtl"] .home-grid { direction: rtl; }
"""

def _json_panels() -> str:
    """Panel map JSON (module-level helper, defined before use)."""
    return json.dumps(_HOME_PANELS, ensure_ascii=False)


_HOME_JS = """
(function () {
  "use strict";
  function get(url, cb) {
    try {
      var xhr = new XMLHttpRequest();
      xhr.open("GET", url, true);
      xhr.onreadystatechange = function () {
        if (xhr.readyState === 4 && cb) { cb(xhr.status, xhr.responseText); }
      };
      xhr.send();
    } catch (err) { /* offline: silent */ }
  }
  /* home tiles navigate; module panels fetch their real /api payload */
  var PANELS = %s;
  var panel = document.getElementById("module-panel");
  if (panel) {
    var view = panel.getAttribute("data-view") || "";
    var url = PANELS[view];
    var body = document.getElementById("module-body");
    if (url && body) {
      get(url, function (status, text) {
        if (!body) { return; }
        var data = null;
        try { data = JSON.parse(text); } catch (err) { data = null; }
        if (!data || data.error) {
          body.textContent = status + " - Modul nicht verfuegbar";
          return;
        }
        body.textContent = _format(view, data);
      });
    }
  }
  function _flatten(obj, depth) {
    if (obj === null || obj === undefined) { return ""; }
    if (typeof obj !== "object") { return String(obj); }
    if (Array.isArray(obj)) {
      if (!obj.length) { return "-"; }
      if (depth > 1 || typeof obj[0] !== "object") {
        return obj.map(function (x) {
          return _flatten(x, depth + 1); }).join(", ");
      }
      return _flatten(obj[0], depth + 1) +
        (obj.length > 1 ? " (+" + (obj.length - 1) + ")" : "");
    }
    var out = [];
    Object.keys(obj).slice(0, 12).forEach(function (k) {
      out.push(k + ": " + _flatten(obj[k], depth + 1));
    });
    return out.join("\\n");
  }
  function _format(view, data) {
    try {
      if (view === "briefing" && data.sections) {
        var parts = [];
        Object.keys(data.sections).forEach(function (k) {
          var sec = data.sections[k];
          parts.push("* " + k + ": " + (typeof sec === "string"
            ? sec : _flatten(sec, 0)));
        });
        return parts.join("\\n") || "(leer)";
      }
      if (view === "recipes") {
        return (data.results || []).map(function (r) {
          return r.title || r.name || String(r); }).join("\\n")
          || "(keine Treffer)";
      }
      if (view === "diary") {
        return (data.entries || []).map(function (e) {
          return (e.created_at || "") + " " + (e.title || e.text || "");
        }).join("\\n") || "(noch keine Eintraege)";
      }
      if (view === "lists_calendar") {
        return (data.events || []).map(function (e) {
          return (e.start_at || e.start || "") + " "
            + (e.title || e.name || ""); }).join("\\n")
          || "(heute keine Termine)";
      }
      if (view === "mushaf") {
        return (data.ayat || []).map(function (a) {
          return a.text_uthmani || ""; }).join("\\n")
          || "(Mushaf-Seite leer)";
      }
    } catch (err) { /* fall through to generic */ }
    return _flatten(data, 0) || "(leer)";
  }
  window._lfHomeFormat = _format;
})();
""" % _json_panels()




# =====================================================================
# route implementations (each returns (status, payload, content_type))
# =====================================================================
def _require(services: Dict[str, Any], key: str, human: str) -> Any:
    svc = services.get(key)
    if svc is None:
        raise LookupError(f"service '{key}' not available "
                          f"({human} in degraded mode)")
    return svc


def _announce(voice: Any, text: str) -> None:
    """Voice parity hook (never breaks a UI action)."""
    if not voice:
        return
    try:
        announce = getattr(voice, "announce", None)
        if callable(announce):
            announce(text)
        elif callable(voice):
            voice(text)
    except Exception:
        pass


def _valid_int(value: Any, field: str) -> int:
    if isinstance(value, bool):
        raise ValueError(f"{field} must be an integer")
    if isinstance(value, int):
        result = value
    elif isinstance(value, str) and value.strip().lstrip("-").isdigit():
        result = int(value)
    else:
        raise ValueError(f"{field} must be an integer")
    if result < 1:
        raise ValueError(f"{field} must be >= 1")
    return result


def _valid_str(value: Any, field: str, max_len: int = 200) -> str:
    if not isinstance(value, str) or not value.strip():
        raise ValueError(f"{field} must be a non-empty string")
    if len(value) > max_len:
        raise ValueError(f"{field} too long (max {max_len})")
    return value


def _parse_query(query: str) -> Dict[str, str]:
    from urllib.parse import parse_qsl
    out: Dict[str, str] = {}
    if not query:
        return out
    try:
        pairs = parse_qsl(query, keep_blank_values=True, strict_parsing=False)
    except ValueError:
        return out
    for key, val in pairs[:32]:
        out[key[:64]] = val[:256]
    return out


def parse_json_body(body: Union[str, bytes]) -> Dict[str, Any]:
    """Defensive JSON body parsing. Raises ValueError for invalid input."""
    if isinstance(body, bytes):
        if len(body) > MAX_BODY_BYTES:
            raise ValueError("payload too large")
        body = body.decode("utf-8", "strict")
    raw = str(body)
    if len(raw) > MAX_BODY_BYTES:
        raise ValueError("payload too large")
    if not raw.strip():
        return {}
    try:
        parsed = json.loads(raw)
    except json.JSONDecodeError as exc:
        raise ValueError(f"invalid JSON body: {exc.msg}") from exc
    if not isinstance(parsed, dict):
        raise ValueError("JSON body must be an object")
    if len(parsed) > 64:
        raise ValueError("too many fields in body")
    return parsed


# ---------------------------------------------------------------------------
# theme
# ---------------------------------------------------------------------------
def _h_theme_get(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                 ) -> Tuple[int, Any, str]:
    mode = (params.get("mode") or "").strip().lower()
    if mode:
        if mode not in THEME_MODES:
            raise ValueError(f"mode must be one of {THEME_MODES}")
        resolved = theme_mod.resolve_theme(mode)
        spec = theme_mod.THEMES[resolved]
        return 200, {
            "mode": resolved,
            "name": spec.name,
            "colors": {k: getattr(spec, k) for k in
                       ("bg", "surface", "text", "muted", "accent")},
            "mushaf_paper": dict(spec.mushaf_paper),
            "mushaf_night": dict(spec.mushaf_night),
            "font_scales": theme_mod.css_font_scale_set(),
        }, "application/json"
    st = ui.theme_state()
    return 200, {"mode": st["mode"],
                 "resolved": theme_mod.resolve_theme(st["mode"]),
                 "font_scale": st["font_scale"]}, "application/json"


def _h_theme_post(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                  ) -> Tuple[int, Any, str]:
    if "mode" not in body:
        raise ValueError("mode required in body")
    font_scale = body.get("font_scale")
    if font_scale is not None and not isinstance(font_scale, str):
        raise ValueError("font_scale must be a string or null")
    result = ui.set_theme(body["mode"], font_scale)
    return 200, {**result, "persisted": True}, "application/json"


# ---------------------------------------------------------------------------
# mushaf
# ---------------------------------------------------------------------------
def _h_mushaf_page(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                   ) -> Tuple[int, Any, str]:
    sacred = _require(ui.services, "sacred", "mushaf reader")
    page_no = _valid_int(params.get("page"), "page")
    ayat = list(sacred.page(page_no))
    lang = (params.get("lang") or params.get("lang_code") or "").strip().lower()
    translations: Dict[str, Dict[str, str]] = {}
    translit: Dict[str, str] = {}
    if lang and ayat:
        ayat = ayat[:MUSHAF_PAYLOAD_CAP]     # page payload cap
        translation_map: Dict[int, Any] = {}
        translit_map: Dict[int, Any] = {}
        for surah_n in sorted({int(a["surah_number"]) for a in ayat}):
            try:
                translation_map[surah_n] = {
                    t["ayah_number"]: t
                    for t in sacred.ayat_with_translations(surah_n, lang)}
            except (ValueError, sqlite3.Error):
                translation_map[surah_n] = {}
            try:
                translit_map[surah_n] = {
                    t["ayah_number"]: t.get("transliteration") or ""
                    for t in sacred.ayat_with_transliteration(surah_n)}
            except (ValueError, sqlite3.Error):
                translit_map[surah_n] = {}
        for a in ayat:
            key = str(a["ayah_key"])
            sn = a["surah_number"]
            an = a["ayah_number"]
            trow = translation_map.get(sn, {}).get(an)
            if trow:
                translations[key] = {"text": trow.get("translation") or "",
                                     "translator": trow.get("translator_name") or ""}
            if translit_map.get(sn, {}).get(an):
                translit[key] = translit_map[sn][an]
    return 200, {"page": page_no, "text_dir": "rtl", "lang": lang or None,
                 "ayat": ayat, "translations": translations,
                 "transliteration": translit}, "application/json"


def _h_mushaf_annotate(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                       ) -> Tuple[int, Any, str]:
    sacred = _require(ui.services, "sacred", "mushaf reader")
    surah = _valid_int(params.get("surah"), "surah")
    ayah = _valid_int(params.get("ayah"), "ayah")
    data = sacred.ayah(surah, ayah)
    spoken = data.get("spoken_summary") or f"Sure {surah}, Vers {ayah}"
    try:
        tl_rows = sacred.ayat_with_transliteration(surah)
        by_num = {t["ayah_number"]: t for t in tl_rows}
        translit = by_num.get(ayah, {}).get("transliteration") or ""
    except (ValueError, sqlite3.Error, KeyError):
        translit = ""
    return 200, {"surah": surah, "ayah": ayah, "spoken_summary": spoken,
                 "transliteration": translit,
                 "text_uthmani": data.get("text_uthmani") or "",
                 "text_simple": data.get("text_simple") or ""}, \
        "application/json"


# ---------------------------------------------------------------------------
# recipes
# ---------------------------------------------------------------------------
def _h_recipes_search(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                      ) -> Tuple[int, Any, str]:
    engine = _require(ui.services, "recipes", "recipes")
    q = _valid_str(params.get("q") or params.get("query"), "q", 120)
    limit = 10
    if params.get("limit"):
        limit = min(_valid_int(params.get("limit"), "limit"), 50)
    results = engine.search(q, limit=limit)
    return 200, {"q": q, "results": results}, "application/json"


def _h_recipes_scale(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                     ) -> Tuple[int, Any, str]:
    engine = _require(ui.services, "recipes", "recipes")
    rid = _valid_int(body.get("recipe_id"), "recipe_id")
    factor = body.get("factor")
    if isinstance(factor, bool) or not isinstance(factor, (int, float)):
        raise ValueError("factor must be a number")
    return 200, engine.scale(rid, float(factor)), "application/json"


# ---------------------------------------------------------------------------
# lists / calendar
# ---------------------------------------------------------------------------
def _h_lists_get(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                 ) -> Tuple[int, Any, str]:
    svc = _require(ui.services, "lists", "lists")
    list_type = (params.get("list_type") or "").strip().lower()
    if list_type not in LIST_TYPES:
        raise ValueError(f"list_type must be one of {LIST_TYPES}")
    include_done = (params.get("include_done") or "").lower() in ("1", "true", "yes")
    return 200, {"list_type": list_type,
                 "items": svc.list_items(list_type, include_done=include_done)}, \
        "application/json"


def _h_lists_add(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                 ) -> Tuple[int, Any, str]:
    svc = _require(ui.services, "lists", "lists")
    list_type = _valid_str(body.get("list_type"), "list_type", 20).lower()
    if list_type not in LIST_TYPES:
        raise ValueError(f"list_type must be one of {LIST_TYPES}")
    title = _valid_str(body.get("title"), "title", 120)
    quantity = body.get("quantity")
    if quantity is not None and not isinstance(quantity, str):
        raise ValueError("quantity must be a string or null")
    return 200, svc.add_list_item(list_type, title, quantity=quantity), \
        "application/json"


def _h_lists_check(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                   ) -> Tuple[int, Any, str]:
    svc = _require(ui.services, "lists", "lists")
    item_id = _valid_int(body.get("id"), "id")
    return 200, svc.check_item(item_id), "application/json"


def _h_calendar_today(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                      ) -> Tuple[int, Any, str]:
    svc = _require(ui.services, "lists", "lists")
    return 200, {"events": svc.today()}, "application/json"


def _h_calendar_add(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                    ) -> Tuple[int, Any, str]:
    svc = _require(ui.services, "lists", "lists")
    title = _valid_str(body.get("title"), "title", 120)
    start_at = _valid_str(body.get("start_at"), "start_at", 40)
    return 200, svc.add_event(title, start_at), "application/json"


# ---------------------------------------------------------------------------
# diary (server-side auto-tagging happens inside DiaryService)
# ---------------------------------------------------------------------------
def _h_diary_recent(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                    ) -> Tuple[int, Any, str]:
    svc = _require(ui.services, "diary", "diary")
    n = min(_valid_int(params.get("n") or 10, "n"), 50)
    return 200, {"entries": svc.recent(n)}, "application/json"


def _h_diary_add(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                 ) -> Tuple[int, Any, str]:
    svc = _require(ui.services, "diary", "diary")
    content = _valid_str(body.get("content"), "content", 2000)
    lang_code = _valid_str(body.get("lang_code") or "de", "lang_code", 12)
    return 200, svc.add_entry(lang_code, "ltr", content), "application/json"


def _h_diary_search(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                    ) -> Tuple[int, Any, str]:
    svc = _require(ui.services, "diary", "diary")
    query = _valid_str(body.get("query"), "query", 200)
    results = svc.vector_search(query, top_n=5)
    return 200, {"query": query, "results": results}, "application/json"


# ---------------------------------------------------------------------------
# kids
# ---------------------------------------------------------------------------
def _h_kids_word(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                 ) -> Tuple[int, Any, str]:
    kids = _require(ui.services, "kids", "kids word cards")
    lang = _valid_str(params.get("lang") or "de", "lang", 12).lower()
    category = params.get("category") or None
    if category is not None and (not isinstance(category, str)
                                 or len(category) > 40
                                 or any(not (c.isalnum() or c == "-")
                                        for c in category.lstrip("-").replace("-", "a"))):
        raise ValueError("category contains invalid characters")
    word = kids.get_word(lang, category=category)
    if word is None:
        return 200, {"word": None, "asset_path": None,
                     "message": "no word for this language/category"}, \
            "application/json"
    return 200, {"word": word, "asset_path": word.get("asset_path"),
                 "emoji": word.get("emoji_char")}, "application/json"


def _h_kids_alphabet(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                     ) -> Tuple[int, Any, str]:
    kids = _require(ui.services, "kids", "kids alphabet")
    script = _valid_str(params.get("script") or "latin", "script", 12).lower()
    lang = _valid_str(params.get("lang") or "de", "lang", 12).lower()
    letters = kids.get_alphabet(script, lang)
    return 200, {"script": script, "lang": lang, "letters": letters,
                 "trace_svg_paths": [l.get("svg_path") for l in letters]}, \
        "application/json"


def _h_kids_enter(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                  ) -> Tuple[int, Any, str]:
    kids = _require(ui.services, "kids", "kids mode")
    pin = body.get("parent_pin")
    if not isinstance(pin, str) or len(pin) != 4 or not pin.isdigit():
        raise ValueError("parent_pin must be a 4-digit string")
    result = kids.activate(pin)
    if not result.get("ok"):
        return 400, _err(str(result.get("error", "activation failed"))), \
            "application/json"
    return 200, result, "application/json"


def _h_kids_exit(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                 ) -> Tuple[int, Any, str]:
    kids = _require(ui.services, "kids", "kids mode")
    math_answer = body.get("math")
    if math_answer is not None:
        if isinstance(math_answer, bool) or not isinstance(math_answer, int):
            raise ValueError("math must be an integer")
        result = kids.deactivate("", math_answer=math_answer)
    else:
        pin = body.get("parent_pin")
        if not isinstance(pin, str) or len(pin) != 4 or not pin.isdigit():
            raise ValueError("parent_pin must be a 4-digit string")
        result = kids.deactivate(pin)
    if not result.get("ok"):
        return 400, _err(str(result.get("error", "deactivation failed"))), \
            "application/json"
    return 200, result, "application/json"


# ---------------------------------------------------------------------------
# diagnostics / panic / speech / power / demo-seed / offline / announce
# ---------------------------------------------------------------------------
def _h_diagnostics(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                   ) -> Tuple[int, Any, str]:
    snap = _require(ui.services, "diagnostics", "diagnostics view")
    view = snap.as_view()
    # Phase 9: modem/emergency status block (graceful when absent)
    modem = ui.services.get("modem")
    if modem is not None:
        view["modem"] = snap.modem_view(modem)
    return 200, view, "application/json"


def _h_panic(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
             ) -> Tuple[int, Any, str]:
    panic = _require(ui.services, "panic", "kill-switch")
    report = panic.stop_all()
    failed = report.get("failed", [])
    return 200, {
        "ok": not failed,
        "stopped": report.get("stopped", []),
        "failed": failed,
        "errors": report.get("errors", {}),
        "spoken_summary": ("Alle Vorgaenge gestoppt" if not failed
                           else "Teilweise gestoppt"),
    }, "application/json"


def _h_speech_status(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                     ) -> Tuple[int, Any, str]:
    from audio.speech_status import (CANCELLED, IDLE, LISTENING, PROCESSING,
                                     SPEAKING)
    machine = _require(ui.services, "speech_status", "speech status")
    raw = body.get("state")
    if not isinstance(raw, str) or not raw.strip():
        raise ValueError("state required")
    normalized = raw.strip().lower()
    if normalized not in SPEECH_STATE_ALIASES:
        raise ValueError(f"illegal state '{raw}', expected one of "
                         f"{sorted(set(SPEECH_STATE_ALIASES.values()))}")
    canonical = SPEECH_STATE_ALIASES[normalized]
    state_value = {"LISTENING": LISTENING, "PROCESSING": PROCESSING,
                   "SPEAKING": SPEAKING, "CANCELLED": CANCELLED,
                   "IDLE": IDLE}[canonical]
    try:
        event = machine.transition(state_value)
    except ValueError as exc:
        return 400, _err(str(exc), illegal_transition=True), "application/json"
    return 200, {"ok": True, "event": event,
                 "badge": ui.speech_badge_from_state(state_value),
                 "spoken_summary": f"Status {canonical.title()}"}, \
        "application/json"


def _h_power(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
             ) -> Tuple[int, Any, str]:
    power = _require(ui.services, "power", "power manager")
    return 200, {"state": power.state,
                 "battery_pct": power.battery_pct,
                 "is_charging": power.is_charging,
                 "policy": power.current_policy()}, "application/json"


def _h_demo_seed(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                 ) -> Tuple[int, Any, str]:
    seeder = _require(ui.services, "seed", "demo seed")
    guard = ui.services.get("guard")
    if guard is not None:
        verified = False
        for candidate in (body.get("pin"), body.get("pin_hash")):
            if isinstance(candidate, str) and candidate.strip():
                try:
                    verified = bool(guard.verify_pin(candidate))
                except Exception:
                    verified = False
                if verified:
                    break
        if not verified:
            return 403, _err("forbidden: valid PIN required for demo seed"), \
                "application/json"
    try:
        result = seeder.seed_all()
    except RuntimeError as exc:
        return 409, _err(str(exc)), "application/json"
    except FileNotFoundError:
        return 500, _err("seed database missing"), "application/json"
    return 200, {"ok": True, "seeded": result,
                 "pin_gated": guard is not None}, "application/json"


def _h_demo_unseed(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                   ) -> Tuple[int, Any, str]:
    seeder = _require(ui.services, "seed", "demo seed")
    counts = seeder.unseed_all()
    return 200, {"ok": True, "deleted": counts}, "application/json"


def _h_offline_hints(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                     ) -> Tuple[int, Any, str]:
    offline = ui.services.get("offline")
    if offline is None:
        # degraded mode: offline is the normal state - no popups ever
        return 200, {"show_popups": False,
                     "badges": {"wifi": False, "cloud_only_functions": False},
                     "degraded": True}, "application/json"
    return 200, offline.ui_hints(), "application/json"


def _h_announce(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                ) -> Tuple[int, Any, str]:
    voice = ui.services.get("voice")
    text = _valid_str(body.get("text"), "text", 500)
    if voice is None:
        return 503, _err("voice service unavailable (degraded mode)"), \
            "application/json"
    try:
        voice.announce(text)
    except Exception as exc:  # noqa: BLE001 - voice must never break the UI
        return 500, _err(f"voice error: {type(exc).__name__}"), "application/json"
    return 200, {"ok": True, "announced": True, "text": text[:100],
                 "spoken_summary": "Element angesagt"}, "application/json"


SPEECH_STATE_ALIASES = {
    "listening": "LISTENING", "processing": "PROCESSING",
    "speaking": "SPEAKING", "cancelled": "CANCELLED", "cancel": "CANCELLED",
    "idle": "IDLE",
}


# -----------------------------------------------------------------------
# Phase 8: mic mute, power button, shortcuts, new modules, captions
# -----------------------------------------------------------------------
def _h_mic_state(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                 ) -> Tuple[int, Any, str]:
    guard = ui.services.get("guard")
    mic = getattr(guard, "mic_mute", None) if guard is not None else None
    if mic is None:
        return 503, _err("mic_mute service missing"), "application/json"
    return 200, mic.badge(), "application/json"


def _h_mic_toggle(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                  ) -> Tuple[int, Any, str]:
    guard = ui.services.get("guard")
    mic = getattr(guard, "mic_mute", None) if guard is not None else None
    if mic is None:
        return 503, _err("mic_mute service missing"), "application/json"
    lang = (body.get("lang") or params.get("lang") or "de").strip()[:12]
    res = mic.toggle(lang)
    return 200, res, "application/json"


def _h_power_button(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                    ) -> Tuple[int, Any, str]:
    power_machine = ui.services.get("power_button")
    if power_machine is None:
        return 503, _err("power_button service missing"), "application/json"
    kind = (body.get("event") or params.get("event") or "").strip().lower()
    if kind not in PHASE8_POWER_EVENTS:
        raise ValueError(f"event must be one of {PHASE8_POWER_EVENTS}")
    lang = (body.get("lang") or "de").strip()[:12]
    res = power_machine.event(kind, lang)
    return 200, res, "application/json"


def _h_shortcut_dispatch(ui: LiveFlowUI, params: Dict[str, str],
                         body: Dict[str, Any]) -> Tuple[int, Any, str]:
    dispatcher = ui.services.get("shortcuts")
    if dispatcher is None:
        return 503, _err("shortcuts dispatcher missing"), "application/json"
    key = _valid_str(body.get("key"), "key", 20)
    ctx = _valid_str(body.get("context"), "context", 30)
    if ctx not in PHASE8_CONTEXTS:
        raise ValueError(f"context must be one of {PHASE8_CONTEXTS}")
    mods = body.get("modifiers") or []
    if not isinstance(mods, list) or len(mods) > 3 or \
            any(not isinstance(m, str) for m in mods):
        raise ValueError("modifiers must be a short string list")
    in_text = bool(body.get("in_text_input"))
    res = dispatcher.dispatch(key, ctx, mods, in_text)
    return 200, res, "application/json"


def _h_shortcut_help(ui: LiveFlowUI, params: Dict[str, str],
                     body: Dict[str, Any]) -> Tuple[int, Any, str]:
    dispatcher = ui.services.get("shortcuts")
    if dispatcher is None:
        return 503, _err("shortcuts dispatcher missing"), "application/json"
    ctx = (params.get("context") or "home").strip()[:30]
    if ctx not in PHASE8_CONTEXTS:
        raise ValueError(f"context must be one of {PHASE8_CONTEXTS}")
    lang = (params.get("lang") or "de").strip()[:12]
    return 200, dispatcher.help_table(ctx, lang), "application/json"


def _h_daily_briefing(ui: LiveFlowUI, params: Dict[str, str],
                      body: Dict[str, Any]) -> Tuple[int, Any, str]:
    briefing = ui.services.get("briefing")
    if briefing is None:
        return 503, _err("briefing service missing"), "application/json"
    lang = (params.get("lang") or "de").strip()[:12]
    return 200, briefing.compose(lang), "application/json"


def _h_captions(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                ) -> Tuple[int, Any, str]:
    alerts = ui.services.get("visual_alerts")
    if alerts is None:
        return 503, _err("visual_alerts service missing"), "application/json"
    return 200, alerts.ui_payload(), "application/json"


def _h_visual_alert(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                    ) -> Tuple[int, Any, str]:
    alerts = ui.services.get("visual_alerts")
    if alerts is None:
        return 503, _err("visual_alerts service missing"), "application/json"
    kind = _valid_str(body.get("kind"), "kind", 30)
    message = _valid_str(body.get("message"), "message", 200)
    lang = (body.get("lang") or "de").strip()[:12]
    return 200, alerts.alert(kind, message, lang), "application/json"


def _h_canvas_enter(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                    ) -> Tuple[int, Any, str]:
    canvas = _require(ui.services, "kids_canvas", "kids drawing studio")
    lang = (body.get("lang") or "de").strip()[:12]
    return 200, canvas.enter(lang), "application/json"


def _h_canvas_stroke(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                     ) -> Tuple[int, Any, str]:
    canvas = _require(ui.services, "kids_canvas", "kids drawing studio")
    tool = _valid_str(body.get("tool"), "tool", 20)
    color = body.get("color")
    points = body.get("points")
    if not isinstance(points, list) or not 1 <= len(points) <= 4096:
        raise ValueError("points must be a list (max 4096 entries)")
    if canvas._paused:
        return 409, _err("kids_canvas paused (llm active)"), "application/json"
    if tool == "stamp":
        return 200, canvas.stamp(_valid_str(body.get("stamp"), "stamp", 20)), \
            "application/json"
    if not isinstance(color, str) or not color.strip():
        raise ValueError("color required for non-stamp tools")
    return 200, canvas.stroke(tool, color, points), "application/json"


def _h_canvas_color(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                    ) -> Tuple[int, Any, str]:
    canvas = _require(ui.services, "kids_canvas", "kids drawing studio")
    color = _valid_str(body.get("color"), "color", 20)
    lang = (body.get("lang") or canvas.announce_lang).strip()[:12]
    res = canvas.color_tapped(color)
    res["spoken"] = res["spoken"] if lang == canvas.announce_lang else \
        __import__("modules.i18n", fromlist=["i18n"]).spoken_color_name(color, lang)
    return 200, res, "application/json"


def _h_canvas_leave(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                    ) -> Tuple[int, Any, str]:
    canvas = _require(ui.services, "kids_canvas", "kids drawing studio")
    lang = (body.get("lang") or "de").strip()[:12]
    return 200, canvas.leave(lang), "application/json"


def _h_canvas_clear(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                    ) -> Tuple[int, Any, str]:
    canvas = _require(ui.services, "kids_canvas", "kids drawing studio")
    confirm = bool(body.get("confirm"))
    return 200, canvas.clear_all(confirm), "application/json"


def _h_finder_remember(ui: LiveFlowUI, params: Dict[str, str],
                       body: Dict[str, Any]) -> Tuple[int, Any, str]:
    finder = _require(ui.services, "finder", "quick finder")
    if body.get("text"):
        text = _valid_str(body["text"], "text", 300)
        res = finder.parse_and_remember(text, (body.get("lang") or "de")[:12])
        return (200 if res.get("ok") else 400), res, "application/json"
    item = _valid_str(body.get("item"), "item", 120)
    place = _valid_str(body.get("place"), "place", 200)
    return 200, finder.remember(item, place, (body.get("lang") or "de")[:12]), \
        "application/json"


def _h_finder_where(ui: LiveFlowUI, params: Dict[str, str],
                    body: Dict[str, Any]) -> Tuple[int, Any, str]:
    finder = _require(ui.services, "finder", "quick finder")
    if body.get("text"):
        text = _valid_str(body["text"], "text", 300)
        res = finder.parse_and_query(text)
        return (200 if res.get("ok") else 404), res, "application/json"
    item = _valid_str(body.get("item"), "item", 120)
    res = finder.where(item)
    return (200 if res.get("ok") else 404), res, "application/json"


def _h_notes_add(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                 ) -> Tuple[int, Any, str]:
    notes = _require(ui.services, "quick_notes", "quick notes + calc")
    text = _valid_str(body.get("text"), "text", 2000)
    return 200, notes.add_note(text, (body.get("lang") or "de")[:12]), \
        "application/json"


def _h_notes_read(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                  ) -> Tuple[int, Any, str]:
    notes = _require(ui.services, "quick_notes", "quick notes + calc")
    nid = _valid_int(body.get("id"), "id")
    res = notes.read_note_aloud(nid)
    return (200 if res.get("ok") else 404), res, "application/json"


def _h_calc(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
            ) -> Tuple[int, Any, str]:
    notes = _require(ui.services, "quick_notes", "quick notes + calc")
    mode = _valid_str(body.get("mode"), "mode", 20).casefold()
    if mode == "unit":
        a = body.get("amount")
        if isinstance(a, bool) or not isinstance(a, (int, float)) \
                or not 0 <= a <= 1_000_000:
            raise ValueError("amount must be a number")
        frm = _valid_str(body.get("from"), "from", 16)
        to = body.get("to")
        if to is not None and (not isinstance(to, str) or len(to) > 16):
            raise ValueError("to must be a short string or null")
        return 200, notes.unit_convert(float(a), frm, to), "application/json"
    if mode == "percent":
        total = body.get("total")
        pct = body.get("percent")
        if isinstance(total, bool) or isinstance(pct, bool) or \
                not isinstance(total, (int, float)) or \
                not isinstance(pct, (int, float)):
            raise ValueError("total/percent must be numbers")
        return 200, {"ok": True,
                     "result": notes.percentage(float(total), float(pct))}, \
            "application/json"
    if mode == "currency":
        a = body.get("amount")
        if isinstance(a, bool) or not isinstance(a, (int, float)) or a < 0 or a > 10**12:
            raise ValueError("amount must be a number")
        frm = _valid_str(body.get("from"), "from", 8).upper()
        to = _valid_str(body.get("to"), "to", 8).upper()
        return 200, notes.currency_convert(float(a), frm, to), "application/json"
    if mode == "parse":
        text = _valid_str(body.get("text"), "text", 200)
        res = notes.parse_convert(text)
        if res is not None:
            return 200, res, "application/json"
        pct = notes.parse_percentage(text)
        if pct is not None:
            return 200, {"ok": True, "result_pct": pct}, "application/json"
        raise ValueError("no_calculation_recognized")
    raise ValueError("mode must be unit|percent|currency|parse")


def _h_senior_state(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                    ) -> Tuple[int, Any, str]:
    senior = _require(ui.services, "senior", "senior mode")
    return 200, {"tiles": senior.home_tiles(),
                 "prompt": senior.med_due_now(), "touch_debounce_s":
                     senior.debounce.debounce_s}, "application/json"


def _h_senior_confirm_med(ui: LiveFlowUI, params: Dict[str, str],
                          body: Dict[str, Any]) -> Tuple[int, Any, str]:
    senior = _require(ui.services, "senior", "senior mode")
    name = _valid_str(body.get("name"), "name", 60)
    today = (body.get("today") or "day").strip()[:20]
    res = senior.confirm_med(name, today)
    return (200 if res.get("ok") else 400), res, "application/json"


def _h_reading_ruler(ui: LiveFlowUI, params: Dict[str, str],
                     body: Dict[str, Any]) -> Tuple[int, Any, str]:
    ruler = _require(ui.services, "reading_ruler", "reading ruler")
    action = _valid_str(body.get("action"), "action", 20).casefold()
    if action == "toggle":
        res = ruler.toggle()
    elif action == "step":
        res = ruler.step(body.get("direction"))
    elif action == "slow_rate":
        res = ruler.set_slow_rate(body.get("slow"))
    elif action == "low_stimulation":
        res = ruler.set_low_stimulation(body.get("on"))
    elif action == "state":
        res = ruler.css_overrides()
    else:
        raise ValueError("action must be toggle|step|slow_rate|"
                         "low_stimulation|state")
    return 200, res, "application/json"


def _h_guest_enter(ui: LiveFlowUI, params: Dict[str, str], body: Dict[str, Any]
                   ) -> Tuple[int, Any, str]:
    travel = _require(ui.services, "travel", "guest/travel mode")
    session = travel.guest_handoff()
    return 200, {"ok": True, "guest": True,
                 "allowed_modules": sorted(session.allowed),
                 "personal_access": False}, "application/json"


def _h_emergency_set(ui: LiveFlowUI, params: Dict[str, str],
                     body: Dict[str, Any]) -> Tuple[int, Any, str]:
    card = _require(ui.services, "emergency_card", "emergency card")
    kw: Dict[str, Any] = {}
    if "blood_group" in body:
        bg = body.get("blood_group")
        if bg is not None and (not isinstance(bg, str) or len(bg) > 8):
            raise ValueError("blood_group must be a short string")
        kw["blood_group"] = bg
    for field in ("allergies", "preconditions", "contacts"):
        if field in body:
            val = body.get(field)
            if val is not None and (not isinstance(val, list) or len(val) > 20):
                raise ValueError(f"{field} must be a list (max 20)")
            kw[field] = val
    if "lockscreen_visible" in body:
        kw["lockscreen_visible"] = bool(body.get("lockscreen_visible"))
    if "pin_protected" in body:
        kw["pin_protected"] = bool(body.get("pin_protected"))
    return 200, card.set(**kw), "application/json"


def _h_emergency_view(ui: LiveFlowUI, params: Dict[str, str],
                      body: Dict[str, Any]) -> Tuple[int, Any, str]:
    card = _require(ui.services, "emergency_card", "emergency card")
    pin_ok = bool(body.get("pin_ok"))
    res = card.view(pin_ok)
    return (200 if res.get("ok") else 403), res, "application/json"


def _h_travel_zone(ui: LiveFlowUI, params: Dict[str, str],
                   body: Dict[str, Any]) -> Tuple[int, Any, str]:
    travel = _require(ui.services, "travel", "travel utilities")
    zone = _valid_str(body.get("zone") or params.get("zone"), "zone", 40)
    return 200, travel.zone_time(zone), "application/json"


def _h_travel_currency(ui: LiveFlowUI, params: Dict[str, str],
                       body: Dict[str, Any]) -> Tuple[int, Any, str]:
    travel = _require(ui.services, "travel", "travel utilities")
    a = body.get("amount")
    if isinstance(a, bool) or not isinstance(a, (int, float)) or \
            not 0 <= a <= 10**12:
        raise ValueError("amount must be a number")
    frm = _valid_str(body.get("from"), "from", 8).upper()
    to = _valid_str(body.get("to"), "to", 8).upper()
    return 200, travel.currency(float(a), frm, to), "application/json"


# -----------------------------------------------------------------------
# Phase 10: live scribe & impulse board
# -----------------------------------------------------------------------
def _scribe(ui: LiveFlowUI):
    return _require(ui.services, "scribe_board", "schreib- & impuls-tafel")


def _h_scribe_state(ui: LiveFlowUI, params: Dict[str, str],
                    body: Dict[str, Any]) -> Tuple[int, Any, str]:
    board = _scribe(ui)
    state = board.ui_state()
    # drafts/pins overview
    state["drafts_count"] = len(board.drafts(limit=50))
    state["pins"] = board.pins()
    return 200, state, "application/json"


def _h_scribe_start(ui: LiveFlowUI, params: Dict[str, str],
                    body: Dict[str, Any]) -> Tuple[int, Any, str]:
    board = _scribe(ui)
    lang = (body.get("lang") or "de").strip()[:12]
    return 200, board.start(lang), "application/json"


def _h_scribe_choose_mode(ui: LiveFlowUI, params: Dict[str, str],
                          body: Dict[str, Any]) -> Tuple[int, Any, str]:
    board = _scribe(ui)
    lang = (body.get("lang") or "de").strip()[:12]
    mode = _valid_str(body.get("mode"), "mode", 20)
    return 200, board.choose_mode(mode, lang), "application/json"


def _h_scribe_design(ui: LiveFlowUI, params: Dict[str, str],
                     body: Dict[str, Any]) -> Tuple[int, Any, str]:
    board = _scribe(ui)
    lang = (body.get("lang") or "de").strip()[:12]
    design = _valid_str(body.get("design"), "design", 30)
    return 200, board.choose_design(design, lang), "application/json"


def _h_scribe_theme(ui: LiveFlowUI, params: Dict[str, str],
                    body: Dict[str, Any]) -> Tuple[int, Any, str]:
    board = _scribe(ui)
    theme = _valid_str(body.get("theme"), "theme", 20)
    return 200, board.set_theme(theme), "application/json"


def _h_scribe_font(ui: LiveFlowUI, params: Dict[str, str],
                   body: Dict[str, Any]) -> Tuple[int, Any, str]:
    board = _scribe(ui)
    scale = _valid_str(body.get("scale"), "scale", 10)
    return 200, board.set_font_scale(scale), "application/json"


def _h_scribe_append(ui: LiveFlowUI, params: Dict[str, str],
                     body: Dict[str, Any]) -> Tuple[int, Any, str]:
    board = _scribe(ui)
    lang = (body.get("lang") or "de").strip()[:12]
    via = (body.get("via") or "keyboard").strip()[:12]
    text = _valid_str(body.get("text"), "text", 2000)
    return 200, board.append(text, lang, via), "application/json"


def _h_scribe_dictate(ui: LiveFlowUI, params: Dict[str, str],
                      body: Dict[str, Any]) -> Tuple[int, Any, str]:
    board = _scribe(ui)
    lang = (body.get("lang") or "de").strip()[:12]
    prompt = body.get("prompt")
    if prompt is not None and (not isinstance(prompt, str) or len(prompt) > 200):
        raise ValueError("prompt must be a short string or null")
    return 200, board.dictate(lang, prompt), "application/json"


def _h_scribe_revise(ui: LiveFlowUI, params: Dict[str, str],
                     body: Dict[str, Any]) -> Tuple[int, Any, str]:
    board = _scribe(ui)
    lang = (body.get("lang") or "de").strip()[:12]
    text = _valid_str(body.get("text"), "text", 2000)
    return 200, board.revise_last(text, lang), "application/json"


def _h_scribe_paragraph(ui: LiveFlowUI, params: Dict[str, str],
                        body: Dict[str, Any]) -> Tuple[int, Any, str]:
    board = _scribe(ui)
    lang = (body.get("lang") or "de").strip()[:12]
    return 200, board.new_paragraph(lang), "application/json"


def _h_scribe_read(ui: LiveFlowUI, params: Dict[str, str],
                   body: Dict[str, Any]) -> Tuple[int, Any, str]:
    board = _scribe(ui)
    lang = (body.get("lang") or "de").strip()[:12]
    return 200, board.read_aloud(lang), "application/json"


def _h_scribe_polish(ui: LiveFlowUI, params: Dict[str, str],
                     body: Dict[str, Any]) -> Tuple[int, Any, str]:
    board = _scribe(ui)
    enabled = body.get("enabled")
    if enabled is not None and not isinstance(enabled, bool):
        raise ValueError("enabled must be bool or null")
    return 200, board.set_polish(enabled), "application/json"


def _h_scribe_pin(ui: LiveFlowUI, params: Dict[str, str],
                  body: Dict[str, Any]) -> Tuple[int, Any, str]:
    board = _scribe(ui)
    lang = (body.get("lang") or "de").strip()[:12]
    text = _valid_str(body.get("text"), "text", 4000)
    kind = (body.get("kind") or "text")
    if kind is not None and (not isinstance(kind, str) or len(kind) > 12):
        raise ValueError("kind must be a short string")
    display_dim = bool(body.get("display_dim"))
    mode = body.get("mode")
    if mode is not None and (not isinstance(mode, str) or len(mode) > 20):
        raise ValueError("mode must be a short string or null")
    design = body.get("design")
    if design is not None and (not isinstance(design, str) or len(design) > 30):
        raise ValueError("design must be a short string or null")
    return 200, board.pin_text(text, kind, mode, design, display_dim, lang), \
        "application/json"


def _h_scribe_pin_aya(ui: LiveFlowUI, params: Dict[str, str],
                      body: Dict[str, Any]) -> Tuple[int, Any, str]:
    board = _scribe(ui)
    lang = (body.get("lang") or "de").strip()[:12]
    surah = _valid_int(body.get("surah"), "surah")
    num = _valid_int(body.get("ayah"), "ayah")
    t_lang = (body.get("translation_lang") or "de").strip()[:12]
    with_tr = bool(body.get("with_translation", True))
    mode = (body.get("mode") or "handwriting").strip()[:20]
    design = (body.get("design") or "quran_calligraphy").strip()[:30]
    dim = bool(body.get("display_dim"))
    return 200, board.pin_aya(surah, num, t_lang, with_tr, mode, design, dim,
                              lang), "application/json"


def _h_scribe_unpin(ui: LiveFlowUI, params: Dict[str, str],
                    body: Dict[str, Any]) -> Tuple[int, Any, str]:
    board = _scribe(ui)
    pin_id = _valid_int(body.get("pin_id"), "pin_id")
    ok = board.unpin(pin_id)
    return (200 if ok else 404), {"ok": ok, "pin_id": pin_id}, \
        "application/json"


def _h_scribe_impulse(ui: LiveFlowUI, params: Dict[str, str],
                      body: Dict[str, Any]) -> Tuple[int, Any, str]:
    board = _scribe(ui)
    lang = (body.get("lang") or "de").strip()[:12]
    kind = (body.get("kind") or "advice").strip()[:12]
    return 200, board.daily_impulse(lang, kind), "application/json"


def _h_scribe_drafts(ui: LiveFlowUI, params: Dict[str, str],
                     body: Dict[str, Any]) -> Tuple[int, Any, str]:
    board = _scribe(ui)
    return 200, {"ok": True, "drafts": board.drafts()}, "application/json"


def _h_scribe_restore(ui: LiveFlowUI, params: Dict[str, str],
                      body: Dict[str, Any]) -> Tuple[int, Any, str]:
    board = _scribe(ui)
    lang = (body.get("lang") or "de").strip()[:12]
    draft_id = _valid_int(body.get("draft_id"), "draft_id")
    res = board.restore_draft(draft_id, lang)
    return (200 if res.get("ok") else 404), res, "application/json"


def _h_scribe_export(ui: LiveFlowUI, params: Dict[str, str],
                     body: Dict[str, Any]) -> Tuple[int, Any, str]:
    board = _scribe(ui)
    lang = (body.get("lang") or "de").strip()[:12]
    target = _valid_str(body.get("target"), "target", 12).casefold()
    if target == "notes":
        res = board.export_to_notes(lang)
    elif target == "diary":
        res = board.export_to_diary(lang)
    else:
        raise ValueError("target must be notes|diary")
    return (200 if res.get("ok") else 503), res, "application/json"


def _h_scribe_leave(ui: LiveFlowUI, params: Dict[str, str],
                    body: Dict[str, Any]) -> Tuple[int, Any, str]:
    board = _scribe(ui)
    lang = (body.get("lang") or "de").strip()[:12]
    return 200, board.leave(lang), "application/json"


# -----------------------------------------------------------------------
# Phase 11: unaufdringliche Quick-Control-Leiste (Lautstärke & Komfort)
# -----------------------------------------------------------------------
def _volume(ui: LiveFlowUI):
    return _require(ui.services, "volume", "volume manager")


def _h_volume_state(ui: LiveFlowUI, params: Dict[str, str],
                    body: Dict[str, Any]) -> Tuple[int, Any, str]:
    volume = _volume(ui)
    lang = (params.get("lang") or "de").strip()[:12]
    ctx = {"media_active": bool((body or {}).get("media_active"))}
    active = volume.active_channel(ctx)
    return 200, {
        "channels": volume.all_levels(),
        "active_channel": active,
        "active_label": _i18n_mod.t("volume.channel." + active, lang),
        "quick_drawn": True,
        "spoken": _i18n_mod.t("volume.state_spoken", lang),
    }, "application/json"


def _h_volume_adjust(ui: LiveFlowUI, params: Dict[str, str],
                     body: Dict[str, Any]) -> Tuple[int, Any, str]:
    volume = _volume(ui)
    lang = (body.get("lang") or "de").strip()[:12]
    action = _valid_str(body.get("action"), "action", 10).casefold()
    if action not in ("set", "up", "down", "mute", "unmute", "toggle"):
        raise ValueError("action must be set|up|down|mute|unmute|toggle")
    strength = (body.get("strength") or "coarse").strip().casefold()
    if strength not in ("fine", "coarse", "strong"):
        raise ValueError("strength must be fine|coarse|strong")
    ctx = {"media_active": bool(body.get("media_active"))}
    channel = body.get("channel") or volume.active_channel(ctx)
    if channel not in ("system_tts", "media_quran_books", "alarm_prayer"):
        raise ValueError("channel must be one of system_tts|media_quran_books|alarm_prayer")
    value = None
    if action == "set":
        value = body.get("value")
        if isinstance(value, bool) or not isinstance(value, int) \
                or not 0 <= value <= 100:
            raise ValueError("value must be int 0..100 for action 'set'")
    if strength == "strong" and action in ("up", "down"):
        res = volume.adjust(channel, action, None, "strong")
    else:
        res = volume.adjust(channel, action, value, strength, ctx)
    level = volume.get_channel_level(channel)
    muted = volume.is_muted(channel)
    if muted:
        spoken = _i18n_mod.t("volume.report_muted", lang)
    elif action in ("up", "down"):
        key = "volume.report_up_fine" if (action == "up" and strength == "fine") \
            else "volume.report_up_strong" if (action == "up" and strength == "strong") \
            else "volume.report_up" if action == "up" \
            else "volume.report_down_fine" if strength == "fine" \
            else "volume.report_down_strong" if strength == "strong" \
            else "volume.report_down"
        spoken = _i18n_mod.t(key, lang)
    elif action == "set":
        spoken = (_i18n_mod.t("volume.report_set", lang)
                  .replace("{v}", str(level)))
    else:
        spoken = _i18n_mod.t("volume.report_unmuted" if not muted
                             else "volume.report_muted", lang)
    label = _i18n_mod.t("volume.channel." + channel, lang)
    spoken = spoken.replace("{ch}", label)
    return 200, {
        "ok": True, "channel": channel, "level": level, "muted": muted,
        "action": action, "strength": strength,
        "quick_message": True,          # dezente UI-Statusmeldung, kein Popup
        "spoken": f"{spoken} ({label}: {level})",
    }, "application/json"


def _h_volume_channel(ui: LiveFlowUI, params: Dict[str, str],
                      body: Dict[str, Any]) -> Tuple[int, Any, str]:
    """Per-channel state + mute toggle (touch slider target)."""
    volume = _volume(ui)
    lang = (body.get("lang") or "de").strip()[:12]
    channel = _valid_str(body.get("channel"), "channel", 24)
    if channel not in ("system_tts", "media_quran_books", "alarm_prayer"):
        raise ValueError("channel must be system_tts|media_quran_books|alarm_prayer")
    op = (body.get("op") or "state").strip().casefold()
    if op not in ("state", "toggle_mute", "mute", "unmute", "set"):
        raise ValueError("op must be state|toggle_mute|mute|unmute|set")
    if op == "toggle_mute":
        volume.toggle_mute(channel)
    elif op == "mute":
        volume.mute(channel)
    elif op == "unmute":
        volume.unmute(channel)
    elif op == "set":
        value = body.get("value")
        if isinstance(value, bool) or not isinstance(value, int) \
                or not 0 <= value <= 100:
            raise ValueError("value must be int 0..100")
        volume.set_channel_level(channel, value)
    spoken = _i18n_mod.t("volume.state_spoken", lang) \
        .replace("{ch}", _i18n_mod.t("volume.channel." + channel, lang)) \
        .replace("{v}", str(volume.get_channel_level(channel)))
    return 200, {"ok": True, "channel": channel,
                 "level": volume.get_channel_level(channel),
                 "muted": volume.is_muted(channel),
                 "quick_message": True, "spoken": spoken}, "application/json"


# -----------------------------------------------------------------------
# Phase 12: setup-gated Al-Afasy Quran learn & sleep mode
# -----------------------------------------------------------------------
def _afasy(ui: "LiveFlowUI"):
    return _require(ui.services, "afasy", "quran al-afasy learn & sleep mode")


def _h_afasy_state(ui: LiveFlowUI, params: Dict[str, str],
                   body: Dict[str, Any]) -> Tuple[int, Any, str]:
    lang = (params.get("lang") or "de").strip()[:12]
    afasy = _afasy(ui)
    res = afasy.state(lang)
    # Phase 13: preinstalled/offline contract visible in the state payload
    try:
        res["preinstalled"] = afasy.preinstallation_status()
    except Exception:
        res["preinstalled"] = {"complete": False, "offline_only": True}
    return 200, res, "application/json"


def _h_afasy_status(ui: LiveFlowUI, params: Dict[str, str],
                    body: Dict[str, Any]) -> Tuple[int, Any, str]:
    afasy = _afasy(ui)
    surah = _valid_int(params.get("surah") or body.get("surah"), "surah")
    if not 1 <= surah <= 114:
        raise ValueError("surah must be 1..114")
    return 200, afasy.package_status(surah), "application/json"


def _h_afasy_download(ui: LiveFlowUI, params: Dict[str, str],
                      body: Dict[str, Any]) -> Tuple[int, Any, str]:
    afasy = _afasy(ui)
    surah = _valid_int(body.get("surah"), "surah")
    if not 1 <= surah <= 114:
        raise ValueError("surah must be 1..114")
    lang = (body.get("lang") or "de").strip()[:12]
    res = afasy.download_surah(surah, lang=lang)
    if res.get("gated"):
        return 403, res, "application/json"
    return 200, res, "application/json"


def _h_afasy_download_verify(ui: LiveFlowUI, params: Dict[str, str],
                             body: Dict[str, Any]) -> Tuple[int, Any, str]:
    """Download runner verify hook: mark bytes as verified (contract 2)."""
    afasy = _afasy(ui)
    rel = _valid_str(body.get("file"), "file", 300)
    verified = afasy.verify_segment(rel)
    return 200, {"ok": verified, "file": rel, "verified": verified,
                 "checksum_failed": not verified,
                 "spoken": "" if verified
                 else _announce_t("afasy.checksum_failed", ui)}, \
        "application/json"


def _announce_t(key: str, ui: LiveFlowUI) -> str:
    from modules import i18n as _i18n
    return _i18n.t(key, "de")


def _h_afasy_cancel_download(ui: LiveFlowUI, params: Dict[str, str],
                             body: Dict[str, Any]) -> Tuple[int, Any, str]:
    afasy = _afasy(ui)
    item = _valid_str(body.get("item"), "item", 120)
    return 200, afasy.cancel_download(item), "application/json"


def _h_afasy_play(ui: LiveFlowUI, params: Dict[str, str],
                  body: Dict[str, Any]) -> Tuple[int, Any, str]:
    afasy = _afasy(ui)
    surah = _valid_int(body.get("surah"), "surah")
    ayah = _valid_int(body.get("ayah"), "ayah")
    if not 1 <= surah <= 114 or not 1 <= ayah <= 286:
        raise ValueError("surah must be 1..114, ayah must be >= 1")
    lang = (body.get("lang") or "de").strip()[:12]
    trans_lang = (body.get("translation_lang") or "de").strip()[:12]
    try:
        res = afasy.play_ayah(surah, ayah, translation_lang=trans_lang,
                              lang=lang, display_off=bool(body.get(
                                  "display_off")))
    except ValueError as exc:
        raise ValueError(str(exc))
    if res.get("gated"):
        return 403, res, "application/json"
    if not res.get("ok"):
        return 409, res, "application/json"
    return 200, res, "application/json"


def _h_afasy_learning(ui: LiveFlowUI, params: Dict[str, str],
                      body: Dict[str, Any]) -> Tuple[int, Any, str]:
    afasy = _afasy(ui)
    lang = (body.get("lang") or "de").strip()[:12]
    if body.get("repeat_toggle"):
        res = afasy.repeat_toggle(lang)
        if res.get("gated"):
            return 403, res, "application/json"
        return 200, res, "application/json"
    trans_lang = (body.get("translation_lang") or "de").strip()[:12]
    surah = _valid_int(body.get("surah"), "surah")
    ayah = _valid_int(body.get("ayah"), "ayah")
    if not 1 <= surah <= 114 or not 1 <= ayah <= 286:
        raise ValueError("surah must be 1..114, ayah must be >= 1")
    res = afasy.learning_start(surah, ayah, translation_lang=trans_lang,
                               lang=lang)
    if res.get("gated"):
        return 403, res, "application/json"
    return 200, res, "application/json"


def _h_afasy_next(ui: LiveFlowUI, params: Dict[str, str],
                  body: Dict[str, Any]) -> Tuple[int, Any, str]:
    afasy = _afasy(ui)
    lang = (body.get("lang") or "de").strip()[:12]
    res = afasy.next_ayah(lang=lang)
    if res.get("gated"):
        return 403, res, "application/json"
    if not res.get("ok"):
        return 409, res, "application/json"
    return 200, res, "application/json"


def _h_afasy_sleep(ui: LiveFlowUI, params: Dict[str, str],
                   body: Dict[str, Any]) -> Tuple[int, Any, str]:
    afasy = _afasy(ui)
    lang = (body.get("lang") or "de").strip()[:12]
    minutes = body.get("minutes")
    if isinstance(minutes, bool) or not isinstance(minutes, int) \
            or not 1 <= minutes <= 720:
        raise ValueError("minutes must be int 1..720")
    res = afasy.sleep_start(minutes, lang=lang)
    if res.get("gated"):
        return 403, res, "application/json"
    return 200, res, "application/json"


def _h_afasy_sleep_state(ui: LiveFlowUI, params: Dict[str, str],
                         body: Dict[str, Any]) -> Tuple[int, Any, str]:
    afasy = _afasy(ui)
    lang = (params.get("lang") or "de").strip()[:12]
    return 200, afasy.sleep_state(lang), "application/json"


def _h_afasy_sleep_cancel(ui: LiveFlowUI, params: Dict[str, str],
                          body: Dict[str, Any]) -> Tuple[int, Any, str]:
    afasy = _afasy(ui)
    lang = (body.get("lang") or "de").strip()[:12]
    return 200, afasy.sleep_cancel(lang), "application/json"


def _h_afasy_resume(ui: LiveFlowUI, params: Dict[str, str],
                    body: Dict[str, Any]) -> Tuple[int, Any, str]:
    afasy = _afasy(ui)
    lang = (body.get("lang") or params.get("lang") or "de").strip()[:12]
    res = afasy.resume_position(lang)
    if res.get("gated"):
        return 403, res, "application/json"
    if not res.get("ok"):
        return 404, res, "application/json"
    return 200, res, "application/json"


def _h_afasy_stop(ui: LiveFlowUI, params: Dict[str, str],
                  body: Dict[str, Any]) -> Tuple[int, Any, str]:
    afasy = _afasy(ui)
    lang = (body.get("lang") or "de").strip()[:12]
    res = afasy.stop(lang=lang, source="manual")
    return 200, res, "application/json"


def _h_afasy_leave(ui: LiveFlowUI, params: Dict[str, str],
                   body: Dict[str, Any]) -> Tuple[int, Any, str]:
    afasy = _afasy(ui)
    lang = (body.get("lang") or "de").strip()[:12]
    return 200, afasy.leave(lang), "application/json"


def _h_afasy_tick(ui: LiveFlowUI, params: Dict[str, str],
                  body: Dict[str, Any]) -> Tuple[int, Any, str]:
    """Runtime tick: fire the sleep timer when expired (device scheduler)."""
    afasy = _afasy(ui)
    lang = (body.get("lang") or "de").strip()[:12]
    now = body.get("now")
    if now is not None:
        if isinstance(now, bool) or not isinstance(now, (int, float)) \
                or now < 0 or now > 10**9:
            raise ValueError("now must be a non-negative number")
        return 200, afasy.sleep_tick(float(now), lang), "application/json"
    return 200, afasy.sleep_tick(None, lang), "application/json"


def _h_afasy_translation(ui: LiveFlowUI, params: Dict[str, str],
                         body: Dict[str, Any]) -> Tuple[int, Any, str]:
    afasy = _afasy(ui)
    surah = _valid_int(body.get("surah"), "surah")
    ayah = _valid_int(body.get("ayah"), "ayah")
    if not 1 <= surah <= 114 or not 1 <= ayah <= 286:
        raise ValueError("surah must be 1..114, ayah must be >= 1")
    trans_lang = (body.get("translation_lang") or "de").strip()[:12]
    include = not bool(body.get("off"))
    res = afasy.view(surah, ayah, translation_lang=trans_lang,
                     include_translit=include)
    if res.get("gated"):
        return 403, res, "application/json"
    return 200, res, "application/json"


# -----------------------------------------------------------------------
# Phase 14: systemweite visuelle Aufwertung + gesunde Küche + 50+
# -----------------------------------------------------------------------
def _svc_or_503(ui: LiveFlowUI, key: str, human: str):
    return _require(ui.services, key, human)


def _healthy(ui: LiveFlowUI):
    return _svc_or_503(ui, "recipes", "recipes (healthy kitchen layer)")


def _h_healthy_categories(ui: LiveFlowUI, params: Dict[str, str],
                          body: Dict[str, Any]) -> Tuple[int, Any, str]:
    recipes = _healthy(ui)
    return 200, {"ok": True, "categories": recipes.healthy_categories()}, \
        "application/json"


def _h_healthy_recipes(ui: LiveFlowUI, params: Dict[str, str],
                       body: Dict[str, Any]) -> Tuple[int, Any, str]:
    recipes = _healthy(ui)
    category = _valid_str(body.get("category") or params.get("category"),
                          "category", 24).casefold()
    limit = 12
    if body.get("limit") is not None:
        limit = min(_valid_int(body.get("limit"), "limit"), 50)
    max_kcal = body.get("max_kcal")
    if max_kcal is not None:
        if isinstance(max_kcal, bool) or not isinstance(max_kcal, int) \
                or not 20 <= max_kcal <= 5000:
            raise ValueError("max_kcal must be int 20..5000")
    min_prot = body.get("min_protein_g")
    if min_prot is not None:
        if isinstance(min_prot, bool) or not isinstance(min_prot, (int, float)) \
                or not 0 <= min_prot <= 300:
            raise ValueError("min_protein_g must be number 0..300")
    goal_pct = body.get("goal_protein_pct")
    if goal_pct is not None:
        if isinstance(goal_pct, bool) or \
                not isinstance(goal_pct, (int, float)) \
                or not 0 <= goal_pct <= 100:
            raise ValueError("goal_protein_pct must be number 0..100")
    max_min = body.get("max_minutes")
    if max_min is not None:
        if isinstance(max_min, bool) or not isinstance(max_min, int) \
                or not 1 <= max_min <= 600:
            raise ValueError("max_minutes must be int 1..600")
    res = recipes.healthy_recipes(
        category, limit=limit, max_kcal=max_kcal,
        min_protein_g=min_prot if min_prot is not None else None,
        goal_protein_pct=goal_pct if goal_pct is not None else None,
        max_minutes=max_min)
    return 200, res, "application/json"


def _h_recipe_nutrition(ui: LiveFlowUI, params: Dict[str, str],
                        body: Dict[str, Any]) -> Tuple[int, Any, str]:
    recipes = _healthy(ui)
    recipe_id = _valid_int(body.get("recipe_id") or params.get("recipe_id"),
                           "recipe_id")
    servings = body.get("servings")
    if servings is not None:
        if isinstance(servings, bool) or not isinstance(servings, int) \
                or not 1 <= servings <= 50:
            raise ValueError("servings must be int 1..50")
    return 200, recipes.nutrition_for(recipe_id, servings), \
        "application/json"


def _h_healthy_cook_guide(ui: LiveFlowUI, params: Dict[str, str],
                          body: Dict[str, Any]) -> Tuple[int, Any, str]:
    recipes = _healthy(ui)
    recipe_id = _valid_int(body.get("recipe_id") or
                           params.get("recipe_id"), "recipe_id")
    return 200, recipes.healthy_cook_guide(recipe_id), "application/json"


def _h_senior50_routines(ui: LiveFlowUI, params: Dict[str, str],
                         body: Dict[str, Any]) -> Tuple[int, Any, str]:
    health = _svc_or_503(ui, "health", "health coach (50+ routines)")
    return 200, {"ok": True, "routines": health.senior50_routines()}, \
        "application/json"


def _h_senior50_start(ui: LiveFlowUI, params: Dict[str, str],
                      body: Dict[str, Any]) -> Tuple[int, Any, str]:
    health = _svc_or_503(ui, "health", "health coach (50+ routines)")
    slug = _valid_str(body.get("slug"), "slug", 40)
    return 200, health.start_senior50_routine(slug), "application/json"


def _h_senior50_safety(ui: LiveFlowUI, params: Dict[str, str],
                       body: Dict[str, Any]) -> Tuple[int, Any, str]:
    health = _svc_or_503(ui, "health", "health coach (50+ routines)")
    lang = (body.get("lang") or params.get("lang") or "de").strip()[:12]
    return 200, health.senior50_safety_note(lang), "application/json"


def _h_svg(ui: LiveFlowUI, params: Dict[str, str],
           body: Dict[str, Any]) -> Tuple[int, Any, str]:
    """Deterministic SVG generator route (visual step-by-step surfaces).

    body.kind = step_flow | progress_ring | pictogram | timer_bar |
    exercise_frame | trace_guide | nutrition_badges | compass_qibla |
    reward_progress | alert_glyph | ruler_guide | quran_page_scaffold |
    scribe_style_preview
    """
    from ui import svg_visuals
    kind = _valid_str(body.get("kind"), "kind", 40).casefold()
    theme = (body.get("theme") or "light").strip()[:20]
    if theme not in svg_visuals.THEME_MODES:
        raise ValueError(f"theme must be one of {svg_visuals.THEME_MODES}")
    font_scale = (body.get("font_scale") or "normal").strip()[:10]
    if font_scale not in svg_visuals.FONT_SCALES:
        raise ValueError("font_scale must be normal|large|xl")
    text_dir = (body.get("text_dir") or "ltr").strip()[:3]
    if text_dir not in ("ltr", "rtl"):
        raise ValueError("text_dir must be ltr|rtl")
    kw = {"theme": theme, "font_scale": font_scale, "text_dir": text_dir}

    def _opt_int(key: str, lo: int, hi: int) -> Optional[int]:
        v = body.get(key)
        if v is None:
            return None
        if isinstance(v, bool) or not isinstance(v, int) \
                or not lo <= v <= hi:
            raise ValueError(f"{key} must be int {lo}..{hi}")
        return int(v)

    def _opt_float(key: str, lo: float, hi: float) -> Optional[float]:
        v = body.get(key)
        if v is None:
            return None
        if isinstance(v, bool) or not isinstance(v, (int, float)) \
                or not lo <= v <= hi:
            raise ValueError(f"{key} must be number {lo}..{hi}")
        return float(v)

    if kind == "step_flow":
        steps = body.get("steps")
        if not isinstance(steps, list) or not steps or len(steps) > 8:
            raise ValueError("steps must be a non-empty list (max 8)")
        clean = []
        for s in steps:
            if not isinstance(s, dict):
                raise ValueError("step entries must be objects")
            clean.append({"n": _valid_int(s.get("n") or len(clean) + 1, "n"),
                          "label": str(s.get("label") or "")[:60],
                          "active": bool(s.get("active"))})
        return 200, svg_visuals.step_flow(clean, **kw), "application/json"
    if kind == "progress_ring":
        return 200, svg_visuals.progress_ring(
            _opt_float("pct", 0.0, 100.0) or 0.0, label=str(
                body.get("label") or "")[:60], **kw), "application/json"
    if kind == "pictogram":
        pk = _valid_str(body.get("pictogram"), "pictogram", 20).casefold()
        return 200, svg_visuals.pictogram(
            pk, label=str(body.get("label") or "")[:60], **kw), \
            "application/json"
    if kind == "timer_bar":
        return 200, svg_visuals.timer_bar(
            _opt_int("elapsed_sec", 0, 86_400) or 0,
            _opt_int("total_sec", 1, 86_400) or 1,
            label=str(body.get("label") or "")[:48], **kw), \
            "application/json"
    if kind == "exercise_frame":
        return 200, svg_visuals.exercise_frame(
            str(body.get("label") or "")[:56],
            pose=(body.get("pose") or "start").strip()[:10],
            variant=(body.get("variant") or "chair").strip()[:12],
            breath=(body.get("breath") or "neutral").strip()[:8],
            joint_safe=bool(body.get("joint_safe", True)), **kw), \
            "application/json"
    if kind == "trace_guide":
        return 200, svg_visuals.trace_guide(
            _opt_int("strokes", 1, 12) or 1,
            glyph=str(body.get("glyph") or "")[:2],
            label=str(body.get("label") or "")[:40], **kw), \
            "application/json"
    if kind == "nutrition_badges":
        return 200, svg_visuals.nutrition_badges(
            _opt_int("calories", 0, 5000),
            _opt_float("protein_g", 0.0, 500.0),
            estimated=bool(body.get("estimated", True)),
            servings=_opt_int("servings", 1, 50) or 1, **kw), \
            "application/json"
    if kind == "compass_qibla":
        return 200, svg_visuals.compass_qibla(
            _opt_float("bearing_deg", 0.0, 360.0) or 0.0,
            label=str(body.get("label") or "Qibla")[:40], **kw), \
            "application/json"
    if kind == "reward_progress":
        return 200, svg_visuals.reward_progress(
            _opt_int("stars_earned", 0, 10) or 0,
            _opt_int("stars_total", 1, 10) or 5,
            label=str(body.get("label") or "")[:40], **kw), \
            "application/json"
    if kind == "alert_glyph":
        ag = _valid_str(body.get("alert_kind"), "alert_kind", 20).casefold()
        if ag not in ("timer_expired", "timer-done", "alarm",
                      "prayer_adhan", "error", "battery_low", "info"):
            raise ValueError("alert_kind unknown")
        return 200, svg_visuals.alert_glyph(
            ag, label=str(body.get("label") or "")[:40], **kw), \
            "application/json"
    if kind == "ruler_guide":
        return 200, svg_visuals.ruler_guide(
            _opt_float("position_pct", 0.0, 100.0) or 0.0, **kw), \
            "application/json"
    if kind == "quran_page_scaffold":
        # SETUP GATE: sacred visuals only render when Islam is enabled
        afasy = ui.services.get("afasy")
        enabled = bool(afasy.islam_enabled()) if afasy is not None else False
        if not enabled:
            return 403, {"ok": False,
                         "spoken": _i18n_mod.t("afasy.gate_off", "de"),
                         "reason": "islam_not_enabled_in_setup"}, \
                "application/json"
        return 200, svg_visuals.quran_page_scaffold(
            _opt_int("page", 1, 604) or 1,
            _opt_int("ayahs", 0, 286) or 1,
            surah_name=str(body.get("surah_name") or "")[:40], **kw), \
            "application/json"
    if kind == "scribe_style_preview":
        return 200, svg_visuals.scribe_style_preview(
            (body.get("render_mode") or "handwriting").strip()[:16],
            (body.get("design") or "editorial_clean").strip()[:30], **kw), \
            "application/json"
    raise ValueError("kind must be a known ui/svg_visuals generator")


# -----------------------------------------------------------------------
# Phase 9: emergency multi-press + voice goal + modem status
# -----------------------------------------------------------------------
def _h_emergency_press(ui: LiveFlowUI, params: Dict[str, str],
                       body: Dict[str, Any]) -> Tuple[int, Any, str]:
    trigger = ui.services.get("emergency_trigger")
    if trigger is None:
        return 503, _err("emergency_trigger service missing"), \
            "application/json"
    lang = (body.get("lang") or "de").strip()[:12]
    if body.get("now") is not None:
        now = body.get("now")
        if isinstance(now, bool) or not isinstance(now, (int, float)) \
                or now < 0 or now > 10**9:
            raise ValueError("now must be a non-negative number")
        res = trigger.press(float(now), lang)
    else:
        res = trigger.press(None, lang)
    return 200, res, "application/json"


def _h_emergency_reset(ui: LiveFlowUI, params: Dict[str, str],
                       body: Dict[str, Any]) -> Tuple[int, Any, str]:
    trigger = ui.services.get("emergency_trigger")
    if trigger is None:
        return 503, _err("emergency_trigger service missing"), \
            "application/json"
    lang = (body.get("lang") or "de").strip()[:12]
    reason = _valid_str(body.get("reason"), "reason", 30)
    return 200, trigger.reset(reason, lang), "application/json"


def _h_emergency_status(ui: LiveFlowUI, params: Dict[str, str],
                        body: Dict[str, Any]) -> Tuple[int, Any, str]:
    trigger = ui.services.get("emergency_trigger")
    if trigger is None:
        return 503, _err("emergency_trigger service missing"), \
            "application/json"
    return 200, trigger.status(), "application/json"


def _h_emergency_goal_propose(ui: LiveFlowUI, params: Dict[str, str],
                              body: Dict[str, Any]) -> Tuple[int, Any, str]:
    trigger = ui.services.get("emergency_trigger")
    if trigger is None or trigger.store is None:
        return 503, _err("emergency goal store missing"), \
            "application/json"
    kind = _valid_str(body.get("kind"), "kind", 20)
    label = _valid_str(body.get("label"), "label", 80)
    detail = body.get("detail") or ""
    lang = (body.get("lang") or "de").strip()[:12]
    return 200, trigger.store.propose(kind, label, detail, lang), \
        "application/json"


def _h_emergency_goal_confirm(ui: LiveFlowUI, params: Dict[str, str],
                              body: Dict[str, Any]) -> Tuple[int, Any, str]:
    trigger = ui.services.get("emergency_trigger")
    if trigger is None or trigger.store is None:
        return 503, _err("emergency goal store missing"), \
            "application/json"
    kind = _valid_str(body.get("kind"), "kind", 20)
    label = _valid_str(body.get("label"), "label", 80)
    detail = body.get("detail") or ""
    lang = (body.get("lang") or "de").strip()[:12]
    return 200, trigger.store.confirm(kind, label, detail, lang), \
        "application/json"


def _h_emergency_goal_get(ui: LiveFlowUI, params: Dict[str, str],
                          body: Dict[str, Any]) -> Tuple[int, Any, str]:
    trigger = ui.services.get("emergency_trigger")
    if trigger is None or trigger.store is None:
        return 503, _err("emergency goal store missing"), \
            "application/json"
    goal = trigger.store.get()
    if goal is None:
        return 404, _err("no goal configured", configured=False), \
            "application/json"
    return 200, {"ok": True, "goal": goal}, "application/json"


def _h_emergency_feedback(ui: LiveFlowUI, params: Dict[str, str],
                          body: Dict[str, Any]) -> Tuple[int, Any, str]:
    """Visual counter badge state for the kiosk ('3 von 6' style)."""
    trigger = ui.services.get("emergency_trigger")
    if trigger is None:
        return 503, _err("emergency_trigger service missing"), \
            "application/json"
    lang = (params.get("lang") or "de").strip()[:12]
    st = trigger.status()
    pressed = st.get("pressed", 0)
    spoken = _i18n_mod.t("emergency.count_feedback", lang) \
        .replace("{n}", str(pressed)).replace("{m}", str(st["min_presses"]))
    return 200, {"pressed": pressed, "min_presses": st["min_presses"],
                 "progress": f"{pressed} / {st['min_presses']}",
                 "spoken": spoken, "lang": lang}, "application/json"


def _h_modem_status(ui: LiveFlowUI, params: Dict[str, str],
                    body: Dict[str, Any]) -> Tuple[int, Any, str]:
    modem = ui.services.get("modem")
    if modem is None:
        return 503, _err("modem service missing"), "application/json"
    return 200, modem.status(), "application/json"


# route table: path -> {method: handler}
API_ROUTES: Dict[str, Dict[str, Callable[..., Tuple[int, Any, str]]]] = {
    # --- Phase 8: mic/power/shortcuts/new modules ---
    "/api/mic": {"GET": _h_mic_state},
    "/api/mic/toggle": {"POST": _h_mic_toggle},
    "/api/power/button": {"POST": _h_power_button},
    "/api/shortcuts/dispatch": {"POST": _h_shortcut_dispatch},
    "/api/shortcuts/help": {"GET": _h_shortcut_help},
    "/api/briefing": {"GET": _h_daily_briefing},
    "/api/captions": {"GET": _h_captions},
    "/api/alerts": {"POST": _h_visual_alert},
    "/api/canvas/session": {"POST": _h_canvas_enter},
    "/api/canvas/stroke": {"POST": _h_canvas_stroke},
    "/api/canvas/color": {"POST": _h_canvas_color},
    "/api/canvas/leave": {"POST": _h_canvas_leave},
    "/api/canvas/clear": {"POST": _h_canvas_clear},
    "/api/finder/remember": {"POST": _h_finder_remember},
    "/api/finder/where": {"POST": _h_finder_where},
    "/api/notes/add": {"POST": _h_notes_add},
    "/api/notes/read": {"POST": _h_notes_read},
    "/api/calc": {"POST": _h_calc},
    "/api/senior": {"GET": _h_senior_state},
    "/api/senior/confirm_med": {"POST": _h_senior_confirm_med},
    "/api/reading_ruler": {"POST": _h_reading_ruler},
    "/api/guest/enter": {"POST": _h_guest_enter},
    "/api/emergency/set": {"POST": _h_emergency_set},
    "/api/emergency/view": {"POST": _h_emergency_view},
    "/api/travel/zone": {"POST": _h_travel_zone},
    "/api/travel/currency": {"POST": _h_travel_currency},
    # --- Phase 9: emergency + modem ---
    "/api/emergency/press": {"POST": _h_emergency_press},
    "/api/emergency/reset": {"POST": _h_emergency_reset},
    "/api/emergency/status": {"GET": _h_emergency_status},
    "/api/emergency/goal/propose": {"POST": _h_emergency_goal_propose},
    "/api/emergency/goal/confirm": {"POST": _h_emergency_goal_confirm},
    "/api/emergency/goal": {"GET": _h_emergency_goal_get},
    "/api/emergency/feedback": {"GET": _h_emergency_feedback},
    "/api/modem/status": {"GET": _h_modem_status},
    # --- Phase 10: live scribe & impulse board ---
    "/api/scribe": {"GET": _h_scribe_state},
    "/api/scribe/start": {"POST": _h_scribe_start},
    "/api/scribe/mode": {"POST": _h_scribe_choose_mode},
    "/api/scribe/design": {"POST": _h_scribe_design},
    "/api/scribe/theme": {"POST": _h_scribe_theme},
    "/api/scribe/font": {"POST": _h_scribe_font},
    "/api/scribe/append": {"POST": _h_scribe_append},
    "/api/scribe/dictate": {"POST": _h_scribe_dictate},
    "/api/scribe/revise": {"POST": _h_scribe_revise},
    "/api/scribe/paragraph": {"POST": _h_scribe_paragraph},
    "/api/scribe/read": {"POST": _h_scribe_read},
    "/api/scribe/polish": {"POST": _h_scribe_polish},
    "/api/scribe/pin": {"POST": _h_scribe_pin},
    "/api/scribe/pin_aya": {"POST": _h_scribe_pin_aya},
    "/api/scribe/unpin": {"POST": _h_scribe_unpin},
    "/api/scribe/impulse": {"POST": _h_scribe_impulse},
    "/api/scribe/drafts": {"GET": _h_scribe_drafts},
    "/api/scribe/restore": {"POST": _h_scribe_restore},
    "/api/scribe/export": {"POST": _h_scribe_export},
    "/api/scribe/leave": {"POST": _h_scribe_leave},
    # --- Phase 11: quick volume & comfort control ---
    "/api/volume": {"GET": _h_volume_state},
    "/api/volume/adjust": {"POST": _h_volume_adjust},
    "/api/volume/channel": {"POST": _h_volume_channel},
    # --- Phase 12: setup-gated Quran Al-Afasy learn & sleep mode ---
    "/api/afasy": {"GET": _h_afasy_state},
    "/api/afasy/status": {"GET": _h_afasy_status},
    "/api/afasy/download": {"POST": _h_afasy_download},
    "/api/afasy/download/verify": {"POST": _h_afasy_download_verify},
    "/api/afasy/download/cancel": {"POST": _h_afasy_cancel_download},
    "/api/afasy/play": {"POST": _h_afasy_play},
    "/api/afasy/learning": {"POST": _h_afasy_learning},
    "/api/afasy/next": {"POST": _h_afasy_next},
    "/api/afasy/translation": {"POST": _h_afasy_translation},
    "/api/afasy/sleep": {"POST": _h_afasy_sleep},
    "/api/afasy/sleep/state": {"GET": _h_afasy_sleep_state},
    "/api/afasy/sleep/cancel": {"POST": _h_afasy_sleep_cancel},
    "/api/afasy/resume": {"POST": _h_afasy_resume},
    "/api/afasy/stop": {"POST": _h_afasy_stop},
    "/api/afasy/leave": {"POST": _h_afasy_leave},
    "/api/afasy/tick": {"POST": _h_afasy_tick},
    # --- Phase 14: visual step-by-step + healthy kitchen + 50+ ---
    "/api/healthy/categories": {"GET": _h_healthy_categories},
    "/api/healthy/recipes": {"POST": _h_healthy_recipes},
    "/api/recipes/nutrition": {"POST": _h_recipe_nutrition},
    "/api/recipes/cook_guide": {"POST": _h_healthy_cook_guide},
    "/api/health/senior50": {"GET": _h_senior50_routines},
    "/api/health/senior50/start": {"POST": _h_senior50_start},
    "/api/health/senior50/safety": {"GET": _h_senior50_safety},
    "/api/svg": {"POST": _h_svg},
    # --- legacy routes (Phase 4-7) ---
    "/api/theme": {"GET": _h_theme_get, "POST": _h_theme_post},
    "/api/mushaf/page": {"GET": _h_mushaf_page},
    "/api/mushaf/annotate": {"GET": _h_mushaf_annotate},
    "/api/recipes/search": {"GET": _h_recipes_search},
    "/api/recipes/scale": {"POST": _h_recipes_scale},
    "/api/lists": {"GET": _h_lists_get},
    "/api/lists/add": {"POST": _h_lists_add},
    "/api/lists/check": {"POST": _h_lists_check},
    "/api/diary/recent": {"GET": _h_diary_recent},
    "/api/diary/add": {"POST": _h_diary_add},
    "/api/diary/search": {"POST": _h_diary_search},
    "/api/calendar/today": {"GET": _h_calendar_today},
    "/api/calendar/add": {"POST": _h_calendar_add},
    "/api/kids/word": {"GET": _h_kids_word},
    "/api/kids/alphabet": {"GET": _h_kids_alphabet},
    "/api/kids/enter": {"POST": _h_kids_enter},
    "/api/kids/exit": {"POST": _h_kids_exit},
    "/api/diagnostics": {"GET": _h_diagnostics},
    "/api/panic": {"POST": _h_panic},
    "/api/speech/status": {"POST": _h_speech_status},
    "/api/power": {"GET": _h_power},
    "/api/demo/seed": {"POST": _h_demo_seed},
    "/api/demo/unseed": {"POST": _h_demo_unseed},
    "/api/offline/hints": {"GET": _h_offline_hints},
    "/api/announce": {"POST": _h_announce},
}


# -----------------------------------------------------------------------
# http.server plumbing (thin adapter; tests bypass via route()/handle())
# -----------------------------------------------------------------------
class _KioskHandler(BaseHTTPRequestHandler):
    """Thin adapter: forwards to LiveFlowUI.route(); never leaks tracebacks."""

    ui: "LiveFlowUI"

    def do_GET(self) -> None:  # noqa: N802 - http.server naming convention
        self._dispatch("GET", None)

    def do_POST(self) -> None:  # noqa: N802
        length_header = self.headers.get("Content-Length")
        try:
            length = int(length_header) if length_header else 0
        except ValueError:
            length = -1
        if length < 0 or length > MAX_BODY_BYTES:
            self._send(413, {"error": True, "message": "payload too large"})
            return
        raw = self.rfile.read(length) if length else b""
        self._dispatch("POST", raw)

    def _send(self, status: int, payload_obj: Dict[str, Any]) -> None:
        payload = json.dumps(payload_obj, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        try:
            self.wfile.write(payload)
        except (BrokenPipeError, ConnectionResetError, OSError):
            pass

    def _dispatch(self, method: str, raw: Optional[bytes]) -> None:
        try:
            status, out, ctype = self.ui.route(self.path, method, raw)
        except Exception as exc:  # noqa: BLE001 - never leak a traceback
            status, out, ctype = 500, _err(f"internal error: {type(exc).__name__}"), \
                "application/json"
        if isinstance(out, bytes):
            payload = out
        elif isinstance(out, str):
            payload = out.encode("utf-8")
        else:
            payload = json.dumps(out, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(payload)))
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        try:
            self.wfile.write(payload)
        except (BrokenPipeError, ConnectionResetError, OSError):
            pass

    def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
        pass  # kiosk: no per-request journald spam


def _make_handler(ui: "LiveFlowUI") -> type:
    """Bind one LiveFlowUI instance into a fresh handler class."""

    class _BoundHandler(_KioskHandler):
        pass

    _BoundHandler.ui = ui
    return _BoundHandler


# -----------------------------------------------------------------------
# HTML kiosk shell templates (single generated document, zero assets)
# -----------------------------------------------------------------------
_SHELL_HEAD_TEMPLATE = """<!DOCTYPE html>
<html lang="de" dir="%(html_dir)s">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>LiveFlow</title>
"""

_SHELL_BODY = """<header class="topbar" role="toolbar" aria-label="Mikrofonstatus">
  <span id="mic-pill" class="mic-pill state-%(speech_state)s"
        data-announce="Mikrofonstatus: %(speech_label)s"
        data-action="show-speech-status">
    <span id="speech-label">%(speech_label)s</span>
  </span>
  <span id="mic-muted-badge" class="mic-muted-badge%(muted_class)s"
        role="status" aria-live="assertive"
        data-announce="%(mic_badge_label)s" data-action="mic-state">
    <span class="mic-muted-icon">%(muted_icon)s</span>%(mic_badge_label)s
  </span>
  <h1 class="app-title">LiveFlow</h1>
</header>
<main class="content" id="content"></main>
<section id="live-caption" class="live-caption" role="log" aria-live="polite"
         data-announce="Live-Untertitel" data-action="captions">
  <div id="caption-line" class="caption-line"></div>
</section>
<section id="quick-ctl" class="quick-ctl" role="region" aria-live="off"
         aria-label="Schnell-Einstellungen"
         data-announce="Schnell-Einstellungen" data-action="quick-ctl"
         data-open="0">
  <button id="quick-ctl-tab" class="quick-ctl-tab"
          data-announce="Schnell-Einstellungen oeffnen"
          data-action="quick-ctl-tab">⚙</button>
  <div id="quick-ctl-panels" class="quick-ctl-panels">
    <div class="quick-ctl-volumes" id="quick-ctl-volumes"></div>
    <div class="quick-ctl-actions">
      <button data-announce="Zurueck" data-action="qc-back">←</button>
      <button data-announce="Display aus, Audio laeuft weiter"
              data-action="qc-display">Display</button>
      <button data-announce="Touch-Sperre zwei Sekunden halten"
              data-action="qc-lock">🔒 2s</button>
      <button data-announce="Schrift groesser" data-action="qc-font-up">A+</button>
      <button data-announce="Schrift kleiner" data-action="qc-font-down">A-</button>
      <button data-announce="Theme wechseln" data-action="qc-theme">🌓</button>
    </div>
  </div>
  <div id="quick-ctl-status" class="quick-ctl-status" role="status"
       aria-live="polite"></div>
</section>
<footer class="bottombar" aria-label="Dauerleiste">
  <button id="btn-back" class="btn-back"
          data-announce="Zurueck zur vorherigen Ansicht"
          data-action="navigate-back">Zurück</button>
  <button id="btn-panic" class="btn-panic"
          data-announce="Alles stoppen: aktivitaeten beenden"
          data-action="panic-stop">Alles stoppen</button>
  <button id="btn-display-off" class="btn-display-off"
          data-announce="Display aus oder an schalten"
          data-action="toggle-display-off">Display aus</button>
</footer>
"""

_MUSHAF_SKELETON = ("""<section class="mushaf-page" id="mushaf-page" """
                    """data-announce="Mushaf-Ansicht" """
                    """data-action="read-mushaf" """
                    """data-surah="1" data-ayah="1"></section>""")

# client behavior: panic POST, display-off body class (session-local only),
# touch-explorer /api/announce contract, mushaf highlight fetch.
_CLIENT_JS = """
(function () {
  "use strict";
  function post(url, body, cb) {
    try {
      var xhr = new XMLHttpRequest();
      xhr.open("POST", url, true);
      xhr.setRequestHeader("Content-Type", "application/json");
      xhr.onreadystatechange = function () {
        if (xhr.readyState === 4 && cb) { cb(xhr.status, xhr.responseText); }
      };
      xhr.send(body ? JSON.stringify(body) : "{}");
    } catch (err) { /* offline kiosk: rendering must never break */ }
  }
  function get(url, cb) {
    try {
      var xhr = new XMLHttpRequest();
      xhr.open("GET", url, true);
      xhr.onreadystatechange = function () {
        if (xhr.readyState === 4 && cb) { cb(xhr.status, xhr.responseText); }
      };
      xhr.send();
    } catch (err) { /* no network: silent */ }
  }
  var panicBtn = document.getElementById("btn-panic");
  if (panicBtn) {
    panicBtn.addEventListener("click", function () { post("/api/panic", {}); });
  }
  var backBtn = document.getElementById("btn-back");
  if (backBtn) {
    backBtn.addEventListener("click", function () {
      if (window.history.length > 1) { window.history.back(); }
    });
  }
  var displayBtn = document.getElementById("btn-display-off");
  if (displayBtn) {
    displayBtn.addEventListener("click", function () {
      document.body.classList.toggle("display-off");
      /* display-off is session-local by contract; nothing is persisted */
    });
  }
  /* touch-explorer contract: single tap announces via /api/announce */
  document.addEventListener("click", function (ev) {
    var el = ev.target.closest ? ev.target.closest("[data-announce]") : null;
    if (!el) { return; }
    post("/api/announce", { text: el.getAttribute("data-announce") });
  });
  /* ---- Phase 11: quick-control drawer (state-preserving: AJAX only) ---- */
  var quickCtl = document.getElementById("quick-ctl");
  var quickStatus = document.getElementById("quick-ctl-status");
  var quickIdleTimer = null;
  function quickSetOpen(open) {
    if (!quickCtl) { return; }
    quickCtl.setAttribute("data-open", open ? "1" : "0");
    if (open) { quickCtl.classList.add("quick-open"); }
    else { quickCtl.classList.remove("quick-open"); }
  }
  function quickIsOpen() {
    return quickCtl && quickCtl.getAttribute("data-open") === "1";
  }
  function quickFlash(msg) {
    if (quickStatus) { quickStatus.textContent = msg; }
  }
  var QUICK_CTLS = document.getElementById("quick-ctl-tab");
  if (QUICK_CTLS) {
    QUICK_CTLS.addEventListener("click", function () {
      quickSetOpen(!quickIsOpen());
      if (quickIsOpen()) { quickScheduleAutoClose(); }
    });
  }
  function quickScheduleAutoClose() {
    if (quickIdleTimer) { clearTimeout(quickIdleTimer); }
    quickIdleTimer = setTimeout(function () { quickSetOpen(false); }, 6000);
  }
  document.addEventListener("click", function (ev) {
    if (!quickIsOpen() || !quickCtl) { return; }
    if (!quickCtl.contains(ev.target)) { quickSetOpen(false); }
  });
  function qcShow(status, text) {
    try {
      var data = JSON.parse(text);
      quickFlash(data.spoken || "");
    } catch (err) { quickFlash(""); }
  }
  function qcBind(id, url, body) {
    var btn = document.getElementById(id);
    if (!btn) { return; }
    btn.addEventListener("click", function () {
      post(url, body, qcShow);
      post("/api/announce", { text: btn.getAttribute("data-announce") || "" });
      quickScheduleAutoClose();
    });
  }
  (function quickVolumes() {
    var host = document.getElementById("quick-ctl-volumes");
    if (!host) { return; }
    get("/api/volume?lang=de", function (status, text) {
      var data = null;
      try { data = JSON.parse(text); } catch (err) { return; }
      if (!data || !data.channels) { return; }
      var LABELS = { system_tts: "Sprache", media_quran_books: "Koran & Bücher",
                     alarm_prayer: "Wecker & Gebet" };
      Object.keys(data.channels).forEach(function (ch) {
        var row = document.createElement("div");
        row.className = "qc-vol-row";
        var label = document.createElement("label");
        label.textContent = LABELS[ch] || ch;
        var range = document.createElement("input");
        range.type = "range"; range.min = "0"; range.max = "100";
        range.value = data.channels[ch].level;
        var pct = document.createElement("span");
        pct.className = "qc-pct"; pct.textContent = data.channels[ch].level + "%";
        var muteBtn = document.createElement("button");
        muteBtn.textContent = data.channels[ch].muted ? "🔇" : "🔊";
        range.addEventListener("input", function () {
          pct.textContent = range.value + "%";
        });
        range.addEventListener("change", function () {
          post("/api/volume/channel", { channel: ch, op: "set",
                                        value: parseInt(range.value, 10) }, qcShow);
          quickScheduleAutoClose();
        });
        muteBtn.addEventListener("click", function () {
          post("/api/volume/channel", { channel: ch, op: "toggle_mute" }, qcShow);
          quickScheduleAutoClose();
        });
        row.appendChild(label);
        row.appendChild(range);
        row.appendChild(pct);
        row.appendChild(muteBtn);
        host.appendChild(row);
      });
    });
  })();
  qcBind("qc-back", "/api/shortcuts/dispatch",
         { key: "Left", context: "home", modifiers: ["alt"] });
  qcBind("qc-display", "/api/shortcuts/dispatch",
         { key: "d", context: "home", modifiers: ["ctrl", "shift"] });
  qcBind("qc-lock", "/api/shortcuts/dispatch",
         { key: "l", context: "home", modifiers: ["ctrl"] });
  qcBind("qc-font-up", "/api/shortcuts/dispatch",
         { key: "+", context: "home", modifiers: ["ctrl"] });
  qcBind("qc-font-down", "/api/shortcuts/dispatch",
         { key: "-", context: "home", modifiers: ["ctrl"] });
  qcBind("qc-theme", "/api/shortcuts/dispatch",
         { key: "t", context: "home", modifiers: ["ctrl", "shift"] });
  /* 2-finger gestures: vertical = volume, horizontal = back (state-free) */
  var qcTouch = { x: 0, y: 0, fingers: 0 };
  document.addEventListener("touchstart", function (ev) {
    if (ev.touches.length === 2) {
      qcTouch.x = (ev.touches[0].clientX + ev.touches[1].clientX) / 2;
      qcTouch.y = (ev.touches[0].clientY + ev.touches[1].clientY) / 2;
      qcTouch.fingers = 2;
    }
  }, { passive: true });
  document.addEventListener("touchend", function (ev) {
    if (qcTouch.fingers !== 2) { return; }
    qcTouch.fingers = 0;
    var changed = ev.changedTouches[0];
    if (!changed) { return; }
    var dx = changed.clientX - qcTouch.x;
    var dy = changed.clientY - qcTouch.y;
    var UP = "up", DOWN = "down";
    var adx = Math.abs(dx), ady = Math.abs(dy);
    if (ady < 24 && adx < 24) { return; }
    if (ady >= 3 * adx) {          /* vertical: volume */
      post("/api/volume/adjust", { action: dy < 0 ? UP : DOWN, lang: "de" },
           qcShow);
    } else if (adx >= 3 * ady) {   /* horizontal: back */
      post("/api/shortcuts/dispatch",
           { key: "Left", context: "home", modifiers: ["alt"] }, qcShow);
    }
  }, { passive: true });
  /* mushaf: fetch the currently playing segment (ayah highlight) */
  var mushaf = document.getElementById("mushaf-page");
  if (mushaf) {
    get("/api/mushaf/annotate?surah=" + (mushaf.dataset.surah || "1") +
        "&ayah=" + (mushaf.dataset.ayah || "1"), function (status, text) {
      try {
        var data = JSON.parse(text);
        var node = document.createElement("div");
        node.className = "ayah ayah-highlight";
        node.setAttribute("data-announce", "Aktuelle Vers");
        node.textContent = data.spoken_summary || "";
        if (data.transliteration) {
          var sub = document.createElement("div");
          sub.className = "ayah-translit";
          sub.textContent = data.transliteration;
          node.appendChild(sub);
        }
        mushaf.appendChild(node);
      } catch (err) { /* leave the reader empty on parse errors */ }
    });
  }
})();
"""

_SHELL_CSS_STATIC = """
html { font-size: var(--font-base, 16px); }
body { background: var(--bg); color: var(--text); margin: 0; min-height: 100vh;
       font-family: 'Noto Sans', 'DejaVu Sans', sans-serif;
       font-size: var(--font-base, 16px); }
.topbar { display: flex; align-items: center; gap: 14px; padding: 12px 16px;
          background: var(--surface); border-bottom: 1px solid var(--muted); }
.app-title { font-size: var(--font-heading, 20px); margin: 0; flex: 1; }
.mic-pill { display: inline-flex; align-items: center; gap: 6px;
            padding: 6px 14px; border-radius: 999px;
            border: 2px solid var(--accent);
            color: var(--accent); font-size: var(--font-pill, 14px);
            text-transform: uppercase; letter-spacing: 0.04em; }
.mic-pill.state-listening { background: var(--accent); color: var(--bg); }
.mic-pill.state-processing { color: var(--text); }
.mic-pill.state-speaking { color: var(--text); }
.mic-pill.state-cancelled { border-color: #cc0000; color: #cc0000; }
.mic-pill.state-idle { opacity: 0.72; }
.content { padding: 16px; min-height: 60vh; }
.bottombar { position: fixed; bottom: 0; left: 0; right: 0; display: flex;
             gap: 10px; padding: 10px 14px; background: var(--surface);
             border-top: 2px solid var(--muted); }
.bottombar button { flex: 1; padding: 16px 8px;
                    font-size: var(--font-control, 17px);
                    border-radius: 10px; border: 2px solid var(--muted);
                    background: var(--bg); color: var(--text);
                    min-height: 52px; }
.bottombar .btn-panic { border-color: #cc0000; color: #cc0000; font-weight: 700; }
.bottombar .btn-display-off { border-color: var(--accent); color: var(--accent); }
button:focus-visible, [data-announce]:focus {
  outline: var(--focus-outline-width, 3px) solid var(--focus-outline-color, var(--accent)); }
body.display-off { background: #0a0a0a; }
body.display-off .content, body.display-off .topbar,
body.display-off .bottombar { opacity: 0.04; }

/* ---- Mushaf parchment (light) / night (dark) variants ------------------ */
.mushaf-page { border-radius: 12px; padding: 18px; min-height: 40vh;
  background: var(--mushaf-paper-bg, #f5ecd8);
  color: var(--mushaf-paper-ink, #4a3b1a); }
body.theme-dark .mushaf-page {
  background: var(--mushaf-night-bg, #0d1210);
  color: var(--mushaf-night-ink, #d8c690); }
.ayah { margin: 12px 0; line-height: 2; }
.ayah-number { color: var(--mushaf-paper-accent, #8a6d3b); padding: 0 6px; }
body.theme-dark .ayah-number { color: var(--mushaf-night-accent, #ffcc80); }
.ayah-translation, .ayah-translit { font-size: var(--font-body, 17px);
                                    margin-top: 4px; opacity: 0.85; }
.ayah-highlight { outline: 3px solid var(--accent); outline-offset: 4px;
                  border-radius: 6px; }

/* ---- Kids cards & alphabet trace --------------------------------------- */
.kids-card { background: var(--surface); border-radius: 12px; padding: 12px;
             display: flex; gap: 12px; align-items: center;
             border: 2px solid var(--muted); }
.kids-card .asset svg { width: 96px; height: 96px; }
svg.trace-path { stroke: var(--accent); fill: none; stroke-width: 6px;
                 stroke-linecap: round; }
[dir="rtl"] .content, [dir="rtl"] .mushaf-page { text-align: right; direction: rtl; }

/* ---- Phase 11: Quick-Control drawer (unobtrusive) ----------------------- */
.quick-ctl { position: fixed; top: 0; right: 0; left: 0; z-index: 60;
           transform: translateY(-92%); transition: transform 0.25s ease;
           background: var(--surface); border-bottom: 2px solid var(--muted);
           padding: 10px 14px 12px; }
.quick-ctl.quick-open { transform: translateY(0); }
.quick-ctl-tab { position: absolute; right: 14px; bottom: -40px; width: 44px;
               height: 40px; font-size: 20px; border-radius: 0 0 10px 10px;
               border: 2px solid var(--muted); background: var(--surface);
               color: var(--text); }
.quick-ctl-panels { display: flex; gap: 10px; flex-wrap: wrap;
                  align-items: flex-start; }
.quick-ctl-volumes { flex: 1 1 380px; display: grid; gap: 6px; }
.qc-vol-row { display: flex; gap: 8px; align-items: center;
            font-size: var(--font-pill, 14px); }
.qc-vol-row label { flex: 1 1 130px; }
.qc-vol-row input[type="range"] { flex: 2 1 180px; min-height: 34px; }
.qc-vol-row .qc-pct { width: 46px; text-align: right; }
.qc-vol-row button { padding: 6px 10px; min-height: 34px; }
.quick-ctl-actions { display: flex; gap: 8px; flex-wrap: wrap; }
.quick-ctl-actions button { padding: 10px 12px; min-height: 44px;
                          font-size: var(--font-control, 17px); }
.quick-ctl-status { min-height: 20px; opacity: 0.85; margin-top: 6px;
                  font-size: var(--font-pill, 14px); }
"""
