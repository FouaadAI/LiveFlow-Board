# 💾 Savepoint 2026-12-07 — LiveFlow OS Phase 12 (Al-Afasy Learn & Sleep) COMPLETE

> Wiederaufnahme-Anchor nach Phase 12. **Nächste Session: FreeCAD-Lauf** (Gehäuse-/Bauraum-Prüfung) — von hier sauber wechseln.

## Was abgeschlossen ist

- **Phase 12 — Setup-gated Quran Al-Afasy Learn- & Einschlaf-Modus:** vollständig implementiert + 103 Tests + Gesamt-Suite **1259/1259 grün** (1138 → 1259, 0 Regressionen; Baseline vor Phase 12 war 1138/1138).
- Neues Modul: `modules/quran_afasy_mode.py` (QuranAfasyMode + SegmentStore).
- Router-Erweiterung: `core/fast_router.py` (6 neue Intents + Extraktoren).
- UI-Erweiterung: `ui/server.py` (16 Routen `/api/afasy*`).
- i18n-Erweiterung: `modules/i18n.py` (18 `afasy.*`-Keys, Core-7 direkt, 40-Sweep 720/720).
- Docs aktuell: `workflow.md` (Phase 12 + Gate-Check), `ptompt.md` (§8), `liveflow_os_reference.md` (§5j), `docs/LIVEFLOW_OS_COMPLETE_OVERVIEW.md` (Kap. 2.3/2.6/3/7.3).
- Prod-DB-Postcheck: `liveflow.db.session_checkpoints = 0`, `sacred_islam.db.afasy-Bookmarks = 0`, `quick_check ok` auf beiden — echte DBs NICHT durch Tests berührt.
- Alle pytest-tmp-Verzeichnisse entfernt (0 Bytes Restlast im Repo).

## Verbindliche Phase-12-Kontrakte (nicht ändern ohne Gate-Test)

1. Setup-Gate: `islam_enabled()` = SetupGate-Proxy ODER `user_profile.religion_mode == 'islam'` (fail-closed). Ohne Gate: play/learn/sleep/resume verweigern (i18n + UI 403), `state()` KEINE aktive Fläche.
2. Verifizierter Download: SHA-256 + Größen-Prüfung gegen Manifest Pflicht; Disk-Guard VOR Download; Abbruch verwirft Partial-Bytes; Offline = strukturierte Ergebnisse (nie Popups).
3. Rezitation: NUR echte `quran_audio_segments` (ar.alafasy) — niemals TTS/KI-Stimmen.
4. Übersetzung strikt 1:1 aus `quran_translations` (kind/lang_code) mit `translation_exact_source`-Marker.
5. Schlaf-Resume: Ablauf/stop/leave speichert exakte Position (Sure/Vers/Segment-Index) + setzt das Bookmark auf die NÄCHSTE Position (kein Neustart, keine Schleife); getrennt vom Lern-Lesezeichen (`learning`).
6. Auto-Close: `leave()` = Resume speichern + Audio stoppen + 0-Restlast + Lesezeichen-Trennung bestätigt.

## Nächster Schritt — FreeCAD-Session

1. FreeCAD/MCP starten (siehe `brain/README.md`-Index → `.liveflow-mcp-servers.json`).
2. Gehäuse-/Bauraumläufe: v6-CAD-Kontext in `brain/HARDWARE_NOTES.md` + `PARAMETER_UEBERSICHT_v6.md`.
3. Phase-12-Relevanz fürs Gehäuse: keine neuen Bauteile (nur Software), Al-Afasy-Downloads landen auf der SD (`user_data/segments`) — keine Bauraum-Impact, nur Speicher-Pfad.

## Dateianker

- Phase-12-Code: `modules/quran_afasy_mode.py`
- Phase-12-Tests: `tests/test_quran_afasy_mode.py`
- Phase-12-Doku: `workflow.md` (Phase 12), `ptompt.md` (§8), `liveflow_os_reference.md` (§5j), `docs/LIVEFLOW_OS_COMPLETE_OVERVIEW.md`
- Brain: `brain/PROJECT_STATE.md` (Phase-12-Details), `brain/LEARNINGS.md` (Phase-12-Learnings)
- Vorheriger Savepoint: `brain/SAVEPOINT_2026-12-07_LiveFlowOS_phase11_comfort_complete.md`
