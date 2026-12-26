# 💾 Savepoint 2026-12-07 — LiveFlow OS Phase 14 (Visual Step-by-Step + Healthy Kitchen + 50+) COMPLETE

> Wiederaufnahme-Anchor nach Phase 14. Vorherige Savepoints: `..._phase12_afasy_complete.md`, `..._phase13_offline_preflight_complete.md`. **Nächste Session: FreeCAD-Lauf für `liveflow-v6.FCStd`** (Gehäuse-/Bauraum-Prüfung).

## Was abgeschlossen ist

- **Phase 12 — Setup-gated Quran Al-Afasy Learn- & Einschlaf-Modus** (103 Tests).
- **Phase 13 — 100 % Offline-Vorinstallation Al-Afasy** (kein WLAN für Einrichtung/Freischaltung/Wiedergabe; `setup/preinstalled_afasy.py` + offline-first Modul) — 18 Tests.
- **Phase 14 — Systemweite visuelle Aufwertung + Gesunde Küche + Bewegung 50+:**
  - `ui/svg_visuals.py`: 13 deterministische SVG-Generatoren (keine Assets, kein Netz, 4 Themes, 3 Schriftgrößen, LTR/RTL-Spiegelung, XSS-Escape, `data-offline="1"` je Grafik).
  - `modules/recipes_healthy_ext.py`: Gesunde Küche (3 Kategorien, Kalorien-Limit, Protein-Ziel, Protein-Anteil-Ranking, ehrliche Schätzwerte), gesunde Süßigkeiten, SVG-Schritt-Kochführung.
  - `modules/health_coach_senior_ext.py`: 4 gelenkschonende 50+-Routinen mit Pausen-/Tempo-Schritten und Sicherheit-Hinweis ohne Heilversprechen.
  - 7 neue Router-Intents; 8 neue UI-Routen (Mushaf-Scaffold SETUP-GATED 403); 13 neue i18n-Keys (520/520).
  - Tests: `tests/test_phase14_visuals.py` (112).
- **Gesamtsuite: 1402/1402 grün** (1277 → 1402, 0 Regressionen, 79 s).
- **System-Sweep (Nutzerhinweis Malware-Verdacht):** kein Befund — Fake-Task weiterhin entfernt, alle Prozesse legitime Session-MCP-Helper, DBs quick_check ok.
- Prod-DB-Postcheck: liveflow ok/0, recipes ok, sacred ok/0; alle pytest-tmp-Verzeichnisse entfernt.

## Verbindliche Phase-14-Kontrakte (nicht ändern ohne Gate-Test)

1. SVG = deterministisch, rein lokal, ohne externe Ressourcen (`data-offline="1"`, kein `<image>/xlink/http außer xmlns`); XSS-escape überall.
2. Mushaf-Scaffold NUR im Setup-Gate (403 + gesprochene `afasy.gate_off`).
3. Gesunde Küche: `estimate_nutrition` trägt IMMER `estimated: True` + „Geschaetzt" — nie Analysedaten-Look.
4. 50+-Routinen: konstanter Sicherheit-Hinweis („keine Therapie"), `medical_claims: False` auf jeder Oberfläche.
5. Einkaufslisten-Übernahme/Portions-Skalierung aus Phase 3 bit-identisch.
6. Alle Systemregeln: Auto-Close, Arbiter-Schutz, VolumeManager, AccessibilityVoice, Live-Untertitel, Offline = Normalzustand, 40-Sprachen-Parität.

## Nächster Schritt — FreeCAD-Session

1. FreeCAD/MCP starten (`.liveflow-mcp-servers.json`, `brain/README.md`-Index).
2. Gehäuse-/Bauraumläufe gegen `liveflow-v6.FCStd`, Kontext: `brain/HARDWARE_NOTES.md`, `PARAMETER_UEBERSICHT_v6.md`.
3. Phase-14-Relevanz: keine neuen Bauteile; SD-Bedarf durch Al-Afasy-Vorinstallation (~2,4 GB Formel/Sure-Download-Plan) im 64/128-GB-Sheet erwähnen.

## Installations-/Voraussetzungs-Notiz (für Nutzer-Gerät)

- Keine neuen Pakete: stdlib-only (svg/xmln/escape/json/sqlite3/re/unicodedata/math).
- Voraussetzungen unverändert: Python ≥ 3.11, SQLite mit FTS5+WAL, `pytest` (+ `pytest-timeout` im Host optional; Suite läuft ohne Hardware/Netzwerk).
- Vor installierten Al-Afasy-Segmenten: `python -c "from modules.quran_afasy_mode import QuranAfasyMode; print(QuranAfasyMode.preinstall('storage/sacred_islam.db','user_data/afasy_segments'))"` (idempotent, offline).

## Dateianker

- Phase-14-Code: `ui/svg_visuals.py`, `modules/recipes_healthy_ext.py`, `modules/health_coach_senior_ext.py`, aktualisiert `modules/recipes_engine.py`, `modules/health_coach.py`, `core/fast_router.py`, `ui/server.py`, `modules/i18n.py`
- Phase-14-Tests: `tests/test_phase14_visuals.py` (112)
- Doku: `workflow.md` (Phase 14 + Gate-Check), `ptompt.md` (§10), `liveflow_os_reference.md` (§5l), `docs/LIVEFLOW_OS_COMPLETE_OVERVIEW.md` (3 Module + Test-Tabelle)
- Brain: `brain/PROJECT_STATE.md`, `brain/LEARNINGS.md`
