# 💾 Savepoint 2026-12-07 — LiveFlow OS Phase 13 (100 % Offline Preinstalled Afasy) COMPLETE

> Wiederaufnahme-Anchor nach Phase 13. **Nächste Session: FreeCAD-Lauf** (Gehäuse-/Bauraum-Prüfung) — von hier sauber wechseln.

## Was abgeschlossen ist

- **Phase 12 — Setup-gated Quran Al-Afasy Learn- & Einschlaf-Modus:** vollständig + 103 Tests (Gate, verifizierter Download-Path, Sync/Exaktheit 1:1, Schlaf-Timer + exakte Fortsetzung ohne Schleife, getrennte Lesezeichen, UI-Routen, Parität).
- **Phase 13 — 100 % Offline-Vorinstallation:** ALLE Al-Afasy-Audiodateien liegen lokal vorinstalliert; kein WLAN/Internet für Einrichtung/Freischaltung/Wiedergabe/Lern/Schlaf/Resume nötig (alle Antworten `network_used=False`/`offline_only=True`).
  - Neues Modul: `setup/preinstalled_afasy.py` (Package-Quelle + idempotente Materialisierung + Manifest-JSON).
  - `modules/quran_afasy_mode.py` offline-first: `manifest_file`-Auto-Load, `preinstallation_status()`, `preinstall()`-Wrapper, `download_surah()` = lokale Verifizierungs-Kurzschluss-Aktion, `cancel_download()` = Offline-NoOp.
  - 3 neue i18n-Keys (`afasy.preinstalled_ready/preinstalled_incomplete/net_free`, 21-Key-Sweep 840/840).
  - UI: `/api/afasy` liefert `preinstalled`-Block.
  - Tests: 118 in `tests/test_quran_afasy_mode.py` (inkl. neuer `TestOfflinePreinstalled`-Klasse).
- **Gesamtsuite: 1277/1277 grün** (1259 → 1277, 0 Regressionen, 84 s).
- Prod-DB-Postcheck: `liveflow.db.session_checkpoints = 0`, `sacred_islam.db.afasy-Bookmarks = 0`, `quick_check ok` — echte DBs NICHT durch Tests berührt; alle pytest-tmp-Verzeichnisse entfernt.

## Verbindliche Phase-13-Kontrakte (nicht ändern ohne Gate-Test)

1. OFFLINE ONLY: kein Codepfad startet einen Netz-Download; `download_surah` = lokale Verify-Kurzschluss-Aktion; `network_used=False` in jeder afasy-Antwort.
2. Vorinstallations-Paket: `ensure_preinstalled()` idempotent (2. Lauf = 0 Kopien, Status `preinstalled_ready`); Manifest-JSON mit echten SHA-256+Größen, atomar geschrieben; strukturierte Status (auch bei defekter Quelle/DB: `preinstalled_incomplete`, nie Raise, nie Block).
3. Setup-Gate: unverändert — nur `islam_enabled` aktiviert die Laufzeit-Oberfläche.
4. Rezitation: nur echte `ar.alafasy`-Segmente; exakte 1:1-Übersetzung aus `quran_translations`.
5. Schlaf-Resume/Lern-Bookmark/Schleifenverbot/Auto-Close: identisch zu Phase 12.

## Nächster Schritt — FreeCAD-Session

1. FreeCAD/MCP starten (siehe `brain/README.md`-Index → `.liveflow-mcp-servers.json`).
2. Gehäuse-/Bauraumläufe: v6-CAD-Kontext in `brain/HARDWARE_NOTES.md` + `PARAMETER_UEBERSICHT_v6.md`.
3. Phase-13-Relevanz: Al-Afasy-Audio liegt auf der SD (`user_data/afasy_segments`, ~2,4 GB Formel für 12 472 Segmente → Gehäuse: SD-Slot/64–128 GB-Sheet beachten); keine neuen Bauteile.

## Dateianker

- Phase-13-Code: `setup/preinstalled_afasy.py`, aktualisiert `modules/quran_afasy_mode.py`, `modules/i18n.py`, `ui/server.py`
- Phase-13-Tests: `tests/test_quran_afasy_mode.py` (118)
- Doku: `workflow.md` (Phase 13 + Gate-Check), `ptompt.md` (§9), `liveflow_os_reference.md` (§5k), `docs/LIVEFLOW_OS_COMPLETE_OVERVIEW.md`
- Brain: `brain/PROJECT_STATE.md` (Phase-13-Details), `brain/LEARNINGS.md` (Phase-13-Learnings)
- Vorheriger Savepoint: `brain/SAVEPOINT_2026-12-07_LiveFlowOS_phase12_afasy_complete.md`
