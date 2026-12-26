# 🧠 Project State — LiveFlow Board

> Aktualisiert bei jedem Milestone. Aktueller Stand: **CAD v6 final + Software Phasen 0–14 (1402/1402) + 1:1 Geraetesimulator (2026-12-11, 36 neue Tests).**

## Projekt in einem Satz

Sprachgesteuertes Smart-Display (Tablet-Form, 221×224×14,2 mm): lokaler Whisper/Piper-Sprachkanal + GLM 5.3 Flash via OpenRouter, Wetter (Open-Meteo, Berlin), Nachrichten (ntv/Tagesschau). CM5-NANO-B, 8" Waveshare-IPS-Touch, 14,2 mm Slim-Design.

## Meilenstein-Historie

| Datum | Meilenstein |
|---|---|
| (Vorgeschichte) | Plan + Software Phase 2 komplett (75 Tests, 81,8 % Coverage), Slim-Entwurf v5 |
| 2026-12-05 | **v6 Design-Freeze:** alle Komponenten als Hüllkörper/verifizierte Maße im CAD, 14,2 mm Spine-Architektur, Pre-Print-Fixes |
| 2026-12-05 | **Design-Freeze-Audit** (3 Beweise): Kantenpassung / Pads-Magnetebene / 17 echte Öffnungen |
| 2026-12-05 | Print-Fixes: Button versenkt, Sound-Slots in Frame-Steg, Exporte aktualisiert |
| 2026-12-05 | Savepoint + BRAINO-Learnings + dieses `brain/`-Verzeichnis angelegt |
| 2026-12-07 | **CAD Component-Integration:** Kühlstapel (TP3+Cu+Frame-Pocket), LTE/SIM (Reader unter Carrier im Türloch, SIM-Fenster in Klappe, Antennen+Coax Ostwand), Speaker Nordbucht mit Endwand-Ports, Mic mit Akustikkanal, BattLids, Magnet3-Trim — Kollisionsmatrix pairwise clean; Backup `liveflow-v6.pre-integration-backup.FCBak`; 14 Beweis-PNGs (Interieur/Maßblätter/SIM-Serie/Final/Schnitte) |
| 2026-12-08 | **CAD-Full-Audit:** M13-Auflösung (9,0-mm³-"Lippe" war Sound-Slot-Geometriefehler → alle 5 Slots als echte Panel-Durchbrüche 1,5 mm @ x16,4–33,9/y192–204 neu geschnitten, Residual 0,0); `liveflow-tablet-v6-front.{stl,step,3mf}` re-exportiert; Render-Fixes (Display-/Seiten-/Schnittansichten zoom-fähig, dimsheets mit Annotationen); Docs-Sync (PROJECT_STATE-Oberfläche, OVERVIEW Teststände, HARDWARE_NOTES-Kernmaße, Savepoint-Backup-Hinweis M14 Backup-Rotation) |
| 2026-12-11 | **1:1 Geraetesimulator:** `tools/device_simulator.py` + `start_simulator.bat` + `tests/test_device_simulator.py` (36 Tests, alle grün). Echtes OS (Phasen 0–14) im Edge/Chrome `--app`-Fenster: Tablet-Frame 800×1280 (221×224 mm proportioniert), HW-Deck (Power 3-Stufen, Notfall 6–10×, Akku/Temp/SIM/Signal/WLAN-Slider, Setup-Gate-Toggle, FastRouter-Textzeile), DB-Kopien via sqlite-backup-API in `.sim_runtime/` (Originale `storage/*.db` nie mutiert, Hash-verified). SVG-Fix: `alert_glyph`/`ruler_guide` akzeptieren jetzt `font_scale` (Route-Kontrakt) |
| 2026-12-12 | **Echtes First-Boot-Geraet + Gemma 4 E2B:** Simulator-Deck entfernt → reiner 800×1280-Kiosk. `setup/first_boot.py` (echter Wizard über `system_meta.first_boot_completed`, 8 Schritte, 11 neue i18n-Keys core-7 + 40-Fallback), `core/llm_gemma.py` (echtes lokales LLM: `llama-server.exe` b13171 CPU + `gemma-4-E2B-it-Q4_K_M.gguf` 2,96 GB in `models/llm/`, n_ctx 2048, Thinking-Strip, DE/EN/AR verifiziert), `tools/first_boot_device.py` + `start_liveflow.bat` (1-Click, ohne Option = frisch-gekauft-Reset, `--keep-runtime` = fortsetzen), 45 Tests in `tests/test_first_boot_device.py` grün. Originale DBs hash-verified unberührt |
| 2026-12-12 | **Kiosk-Home + Wizard-Delivery Bugfix (D9):** Nutzer-Screenshot zeigte leere Shell — Root-Cause: Wizard war nie ausgeliefert (`_boot_wizard_html` tot) + `<main id="content">` Skelett. Jetzt: `/` liefert im First-Boot den echten 8-Schritte-Wizard (inkl. laptop-Mic-Bridge via Web Speech + `/api/boot/tts` Piper-Brücke), nach `finish` den echten Startbildschirm mit 11 Modul-Kacheln (`module.*` i18n-40, RTL via `profile_lang`-Hook aus `user_profile.primary_lang`) + `/module/<key>`-Live-Panels über echte APIs (`/api/briefing`, `/api/diary/recent`, `/api/calendar/today`, `/api/diagnostics`, …). `tests/test_device_simulator.py` gelöscht (D8-historisch); First-Boot-Suite 45→52 Tests grün; Phase-4-Shell + i18n-Parität 287 Tests grün |

## Aktueller Zustand

### ✅ Fertig
- **First-Boot-Geraet v2 (2026-12-12):** `tools/first_boot_device.py` + `start_liveflow.bat` (reiner Kiosk, kein Deck) — echtes Neu-Kauf-Erlebnis mit vollem Einrichtungs-Wizard, lokalem Gemma-4-E2B-LLM (`core/llm_gemma.py`), 45 Tests
- **1:1 Geraetesimulator v1 (2026-12-11):** durch First-Boot-Geraet v2 abgelöst (Deck-Entscheidung D8); `tests/test_device_simulator.py` wurde am 2026-12-12 gelöscht (Bugs aus der Ablösephase, Suite importierte gelöschtes Modul)
- **Echter OS-Startbildschirm + Wizard-Delivery (2026-12-12, D9):** `/` = Wizard im First-Boot, sonst 11-Modul-Home + `/module/<key>`-Live-Panels; 52 First-Boot-Tests + 287 Shell/Parität-Tests grün
- CAD: `enclosure/liveflow-v6.FCStd` (38 Objekte, Pairwise-Kollisionsmatrix 0 Konflikte, Stand 2026-12-07/08)
- Exporte: `liveflow-tablet-v6-shell.*` (unverändert 05.12.) + `liveflow-tablet-v6-front.{stl,step,3mf}` (slot-true, 08.12.)
- Datenblatt: `PARAMETER_UEBERSICHT_v6.md` (🍀/🟡/🧮-Quellenmarks, Audit-Abschn. 10, Component-Integration Abschn. 7b)
- Druckanleitung: `DRUCKANLEITUNG_v6_SLIM.md` (ASA, kein Support, BOM, Montage-Checkliste)
- Beweis-PNGs: `enclosure/views/` (31 Stück: Interieur/Maßblätter/SIM-Serie/Final/Schnitte + 4 Audits)
- Savepoints: `SAVEPOINT_2026-12-07_cad_v6_component_integration.md` + Software-Phasen-Savepoints
- Software Phasen 0–14: **1402/1402 Tests grün** (Stand 07.12. 16:32 inkl. Sicherheits-Sweep)

### ⏳ Bewusst verschoben (Nutzerweisung „nur Design")
- Hardware-Bestellung: CM5 Lite 8 GB / 8-DSI-TOUCH-A / 3× LP515488 (UL2054) / N52 Ø15×3 / NANO-B
- 🟡 Hüllkörper gegen echte Bauteil-STEP tauschen (`brain/HARDWARE_NOTES.md` Checklist)
- KiCad Custom-Carrier 90×55 (nach Prototyp-Test)

## Nächste Schritte (wenn User weitermacht)

1. **🟡-Hüllkörper nach Bestellung gegen echte STEP/Datenblätter tauschen** (`brain/HARDWARE_NOTES.md` Nach-Kauf-Checkliste: USB-C/USB-A-Steckerform, Button, INMP441-/USB-Mic, Speaker inkl. SH-1,25-4P-Anschlusslage, LTE-Modem, FPC-Antennen, Push-Push-SIM-Reader, DSI-FPC-Verlauf, BMS/PCM)
2. **Druckauftrag** Shell + Front an externen Service nach `DRUCKANLEITUNG_v6_SLIM.md`
3. **Hardware-BOM bestellen** an eingefrorenes Design (UL2054-Zellen + BMS/PCM fordern)
4. **Prototyp bauen** nach Montage-Checkliste (Abschn. Druckanleitung); auf echtem CM5: Mikrofon-Overlay, thermisches Verhalten unter Last (llama.cpp qwen2.5-3b q4_k_m), Audio-/Funk-Performance
5. Piper-Stimmen hr/ms (aktuell espeak-Fallback), pt_PT-Dateiname `pt_PT-tugão-medium`, `language_packs`-Migration, KiCad-Custom-Carrier 90×55 nach Prototyp-Test

## Dateilinks

| Zweck | Datei |
|---|---|
| Wiederaufnahme-Anchor | `SAVEPOINT_2026-12-07_cad_v6_component_integration.md` (neuester) · `SAVEPOINT_2026-12-05_v6_FINAL.md` · `SAVEPOINT_2026-12-07_LiveFlowOS_phase1[2-4]_*.md` |
| **Copilot-Brain (projektlokal)** | `brain/README.md` → Learningsspeicher, Entscheidungen, Fehler, Bauteilmaße, Projekt-State |
| CAD-Modell | `enclosure/liveflow-v6.FCStd` |
| Druckteile | `enclosure/liveflow-tablet-v6-shell.{stl,3mf,step}` · `enclosure/liveflow-tablet-v6-front.{stl,3mf,step}` |
| Datenblatt | `PARAMETER_UEBERSICHT_v6.md` |
| Druckanleitung | `DRUCKANLEITUNG_v6_SLIM.md` |
| Beweis-PNGs | `enclosure/views/` |
| Projekt-Plan (autoritativ) | `Projekt Plan.md` |
| System-Setup | `System Prompt & Einrichung.md` |
| Software-Einstieg | `liveflow/` (`intents.py`, `brain_openrouter.py`) |
| Learnings (BRAINO) | `D:\brain\BRAINO\workspace\memory\learnings.md` |
| **Copilot-Brain (projektlokal)** | `brain/` — `README.md` als Einstieg |


---

## 2026-12-06 — LiveFlow OS (Phase 0 + Phase 1 + Kids-Erweiterung + Phase 2)

**LiveFlow OS-Entwicklung gestartet** (separat vom v6-Gehäuse-Projekt; Referenz: `liveflow_os_reference.md`, `workflow.md`, Masterprompt = `ptompt.md`):

| Phase | Status | Details |
|---|---|---|
| **Phase 0** | ✅ Gate bestanden | Ordnerstruktur (`setup/ audio/ brain/ modules/ tools/ ui/ storage/ releases/ tests/`), Python 3.13.9 + SQLite FTS5/WAL verifiziert |
| **Phase 1** | ✅ Gate 41/41 | `liveflow.db` (16 Tabellen, WAL, 40 Sprachpakete), `recipes.db` (86 970 Rezepte, 38 kuratierte arabische/Maghreb-Gerichte, 1150 Aliase, 20 Dialekt-Codes, FTS5 < 1 ms, 1288 Duplikate entfernt), `sacred_islam.db` (114 Suren/6236 Verse/604 Seiten lückenlos, 6 Übersetzungen + 3 Transliterationen, 24 Rezitatoren, 149664 Audio-Segmente, 267 Adhkar), `kids_learn.db` (2467 Vokabeln in **allen 40 language_packs-Sprachen**, Artikel+Silben+TTS, 138 Alphabet-Einträge, 57 OpenMoji-SVGs) |
| **Phase 2** | ✅ Gate 28/28 | `brain/fast_router.py` (0-ms-Intent-Routing, en/de/ar, <5 ms Budget), `brain/context_guard.py` (1600-Token-Hartbudget, Checkpoints nach 4 Schritten/1100 Tokens in `session_checkpoints`), `brain/agent_self_monitor.py` (65 °C-Drossel, 75 °C-LLM-Pause, 62 °C-Hysterese, RAM-Guard→Fast-Router-Fallback) |

**Gesamt-Tests: 69/69 bestanden** (test_databases.py + test_phase2_brain.py).

WichtigeLearnings: masterprompt.md = ptompt.md (gleiche Datei, Nutzer bestätigt); Wikibooks-API braucht 5+ s Abstand (429-Rate-Limit); Recipes-DB 287 MB = inhaltsgetrieben (kein Bloat, VACUUM-geprüft); Koran-Audio bleibt URL-basiert (Nachlade via package_manager, keine Blob-Bloats in der DB); Kids-Vokabular: kuratierte Fallback-Tabellen schlagen CLDR-Keywords (kinderfreundlich).

**Nächster Schritt: Phase 3** (Fachmodule in `modules/`: sacred_islam.py, recipes_engine.py, reader.py, diary.py, lists_calendar.py, flashcards.py, health_coach.py, kids_mode.py-Integration, system_guard.py).


---

## 2026-12-06 — LiveFlow OS: Phase 2b (Alltags- & Prototyp-Komfort) ✅

**Gate-Check 2b bestanden:** 72/72 neue Tests, Gesamt 141/141 (2b + Phase 2 + Gate 1), Repo-Gesamtsuite 216/216 — keine Regressionen.

**12 neue Dateien, alle 10 Schwerpunkte umgesetzt:**

| Nr. | Schwerpunkt | Umsetzung |
|---|---|---|
| 1 | Theme-Modus light/dark/auto | `ui/theme.py` — ThemeSpec (LIGHT/DARK mit Mushaf-Paper/Night-Sets), AUTO-Resolver (Tageszeit + Lux-Sensor), CSS-Variablen-Export |
| 2 | „Alles stoppen"-Killswitch | `modules/panic_stop.py` — PanicStop-Registry, idempotent, Fehler isoliert pro Komponente |
| 3 | 3 Lautstärkekanäle + Soft-Limiter | `audio/volume_profiles.py` (Kanäle 0–100, Master-Cap 95 %, Kontext-Dämpfung) + `audio/soft_limiter.py` (Envelope-Follower, Ceiling 0,95, 100 ms Anti-Pop — echtes DSP, kein Clipping) |
| 4 | Mikrofon-Status-Maschine | `audio/speech_status.py` — LISTENING/PROCESSING/SPEAKING/CANCELLED, legal-transition-Validierung, thread-safe |
| 5 | Offline = Normalzustand | `brain/offline_state.py` — Popups strukturell unmöglich, dezente Badges, Cloud-Request-Contract |
| 6 | Akku-/Netzbetrieb-Logik | `brain/power_manager.py` — 5 Zustände (CHARGING→AUTO_SHUTDOWN), Sparstufen-Policies, Auto-Shutdown nur mit Opt-in |
| 7 | Sauberes Shutdown/WAL-Protokoll | `setup/shutdown_protocol.py` — geordnete Sequenz (services→checkpoint TRUNCATE→integrity→sync), gegen Kopien der echten DBs getestet, dry_run-Guard |
| 8 | Download-Feedback | `setup/download_manager.py` — Fortschritt (MB/%, Speed, ETA, Restfrei), Abbrechen verwirft partial, >50 MB-Hinweis, <1 GB-Aufräumen-Hinweis |
| 9 | Diagnose-Vertrag | `modules/diagnostics.py` — Snapshot (Version/Modell/Uptime/RAM/SD/Temp/Akku/Update/Log-Ring), as_view()-UI-Rows, Selbsttest |
| 10 | Demo-Seed (PIN-geschützt vorgesehen) | `modules/demo_seed.py` — Kalender/Einkauf/Tagebuch mit `[Demo]`-Markierung, idempotent, unseed_all mit ID-Tracking + Marker-Sicherheitsnetz, parametrisiertes SQL |

**Learnings:** Subagent-Ausführung spart Kontext (141 Tests ohne Regressionen); WAL-Protokoll-Tests nur auf Kopien der echten DBs (nie Originals mutieren); Auto-Shutdown bewusst Opt-in-only; panic_stop idempotent für UI-Sicherheit.

**Nächster Schritt: Phase 3** (Fachmodule mit Einbindung von Phase-2b-Contracts).


---

## 2026-12-06 — LiveFlow OS: Phase 3a/3b (Blind-First + Fachmodule) ✅

**Gate-Check 3 bestanden: 374/374 Tests** (3a Accessibility 49 · 3b Module 184 · 2b Comfort 72 · Phase 2 Brain 28 · Gate 1 DB 41) — auch nach `brain/`→`core/`-Migration unverändert grün.

**Phase 3a — Accessibility (audio/accessibility_voice.py):**
- Blindenmodus per Stimme (de/en/ar/fr/es/tr) und 3-s-2-Finger-Geste; gesprochene First-Boot-Begrüßung (Loop bis Aktivierung/Interaktion)
- 7 synthetische Earcons (MIC_OPEN/PROCESSING/CONFIRM/ERROR/LIST_END/NAV_TOP/NAV_BOTTOM), paarweise-Korrelation < 0,95 verifiziert, playbar über Volume-Kanäle
- TouchExplore: Tipp=vorlesen, Doppeltipp=aktivieren, Wisch=blättern, 2-Finger-Zurück; Fokus-Zyklus mit Rand-Signalen
- SpellInputSession: Zeichen-für-Zeichen mit Ziffernwort-Mapping („eins"→1) für PIN/WLAN, korrigieren/fertig/„Aktuellen Stand"
- Low-Vision: high_contrast-Theme + normal/large/xl; Power-Taster-Trigger-Contract

**Audio-Layer:** stt_whisper.py (AGC −6 dBFS/×1–32, Idle-Unload), tts_piper.py (Voice-Switch + Volume-Kanal), media_player.py (Kind→Kanal-Mapping). **DSP-Fix M#2:** SoftLimiter gab am ersten Sample 0,994 > Ceiling aus — jetzt per-sample Hard-Guard (|out| ≤ ceiling garantiert, Envelope bleibt smooth). brain/→core/-Ordner-Verwechslung (M#1) behoben, Importe migrationsgrün.

**Phase 3b — 10 Fachmodule (Subagent, 184 Tests):**
- `sacred_islam.py`: 604-Seiten-Mushaf-API, Lesezeichen, Übersetzungen+Transliterationen, **echte astronomische Gebetszeiten** (Sonnenneigung+Zeitgleichung, 4 Methoden, Hanafi-Asr, ±2 min gegen Berlin/Mekka verifiziert), Adhan-Scheduler, Adhkar, 24 Rezitatoren
- `recipes_engine.py`: FTS5+Alias, Skalierung 0,5–4×, Einkaufsliste, Kochschritt-Führung, User-Rezept-Editor
- `reader.py` (One-Active-Book + Satz-Sync), `diary.py` (Auto-Tags, Zusammenfassung, Gedanken-Spiegel), `lists_calendar.py` (.ics-Import, Erinnerungen), `flashcards.py` (SM-2), `health_coach.py` (Routinen/Pomodoro/4-7-8/Wochen-Summary), `system_guard.py` (2-s-Touch-Lock-FSM, PIN konstant-zeit, Privacy, Sleep-Timer, Telemetrie), `package_manager.py` (Katalog mit DownloadManager-Anbindung), `sacred_other.py` (Stubs)
- **Voice-Parität**: jedes Modul akzeptiert injiziertes `voice` und liefert `spoken_summary`/Announces; E2E-Blindtest (Mushaf→Ayah→Rezept→Timer ausschließlich über FakeVoice) besteht

**Nächster Schritt: Phase 4** (Touch-UI 800×1280, Mushaf-Renderer, First-Boot-Wizard inkl. Zero-Sight-Wizard + Theme-Schritt).


## 2026-12-06 — Pflicht-Checkliste (Gate 3.5) ✅ Nachbesserungen

User-Checkliste geprüft, 5 Lücken gefunden und sofort nachgerüstet (13 neue Gap-Tests, alle grün):
1. `diary.py`: **`vector_search`** ergänzt — semantische Suche über `diary_embeddings` mit deterministischem lokalen n-gram-Embedding (Offline, kein ONNX nötig), ONNX-Injection-Contract (`embed_fn`), automatische Persistenz fehlender Vektoren, dim-Mismatch-Recompute; `summarize_all` als gesprochene Zusammenfassung.
2. `sacred_islam.py`: **Tasbih** (`tasbih_start/count/reset/announce`), **`prayer_times_dst`** (IANA-Zone via zoneinfo, Berlin Sommer +2/Winter +1 verifiziert), **PanicStop-Killswitch-Bindung** (`register_with_panic`→`stop_audio`), **Display-aus/Audio-weiter** (`set_display_off_audio` via `media_quran_books`-Kanal).
3. `kids_mode.py`: **`kids_profile_pins`**-Tabelle (gesalzenes SHA-256, konstant-zeit Vergleich) + **Daten-Isolations-Contract** (`personal_data_isolation`: kids dürfen niemals diary/lists/calendar lesen).
4. Fehler-/Offline-Verhalten bereits aus Phase 2b/3a abgedeckt (1 Nachfrage → Hilfe, kein Dauerton; Offline-Normalzustand; 2-s-Touch-Lock in system_guard).
5. Engine-vs-Dev-Trennung dokumentiert: whisper.cpp (AGC + Idle-Unload, Dry-Mode ohne Binary), Piper (Dry/injected), llama.cpp (nur als Profil in agent_self_monitor) — keine verborgenen Stubs.

**Tests: 387/387.** Danach: Phase 4 (Web-Kiosk-UI-Layer + Mushaf-Renderer + Zero-Sight-Wizard), Phase 5 (Updater) und Phase 6 (Pi-Image) laufen als Batch-Agent, Gate 4-6 folgen.


---

## 2026-12-06 — LiveFlow OS: Phase 4 + 5 + 6 ✅ (Projekt-Softwarekern VOLLSTÄNDIG)

**FINALER STAND: 501/501 Tests bestanden** (Gate 1 DBs 41 · Phase 2 Brain 28 · Phase 2b Comfort 72 · Phase 3a Accessibility 49 · Phase 3b Module 184 · Gap-Checkliste 13 · Phase 4/5/6 114).

### Phase 4 — Touch-UI-Layer (ui/server.py, 59 Tests)
- `LiveFlowUI`: stdlib-Kiosk-Server (127.0.0.1-bind, start/stop) + sockelfreie `route()`-Dispatch → 26 JSON-API-Routen (Theme, Mushaf RTL+Annotationen, Rezepte, Listen/Kalender, Diary + Vektorsuche, Kids word/alphabet/enter/exit, Diagnose, Panic-Killswitch, Speech-Status mit 400 auf illegale Übergänge, Power-Policy, PIN-geschützter Demo-Seed (403 ohne PIN), Offline-Hints, /api/announce)
- Ein einziges generiertes HTML (keine externen Assets): untere Leiste **Zurück + „Alles stoppen" + Display-aus**, Mikrofon-Status-Pill, **Touch-Explore-Contract** (`data-announce`/`data-action`), `data-font-scale` (normal/large/xl), `dir="rtl"` für/`/mushaf`+ar/he/fa/ur, **Mushaf-Pergament #f5ecd8/#4a3b1a + Nacht #0d1210/#d8c690**, Vers-Rosetten
- `ui/theme.py` erweitert: **THEME_HIGH_CONTRAST** (schwarz/weiß/gelb, 3px-Fokus-Ränder) + `css_font_scale` — 2b-Suite bleibt grün
- Sicherheit: 64-KB-Body-Cap, defensives JSON, XSS-sicheres HTML

### Phase 5 — Updater (setup/updater.py, 43 Tests)
- `check()` hermetisch (offline → `{'result':'offline'}`, niemals Exception)
- `apply_update()`: **SHA-256-Verify vor jeder Mutation** → WAL-Checkpoint → sqlite3-**Backup-API** (nicht Dateikopie) → Staging + atomarer Swap → idempotente Migrationen → Auto-Rollback bei fehlgeschlagenem Health-Check (DBs UND getauschte Dateien)
- **Strikter Nutzerdaten-Vertrag**: `DATA_TABLES` + `verify_user_data_survived` — Tagebuch-Eintrag überlebt Update UND Rollback (getestet auf DB-Kopien)

### Phase 6 — Pi-Integration (setup/pi_image.py + boot/, 12 Tests)
- `generate_config_txt()`: `vc4-kms-dsi-waveshare-8inc` + Goodix-Touch + `dtparam=audio=on` + INMP441-Platzhalter 🟡 (vor Flash gegen `brain/HARDWARE_NOTES.md` verifizieren!)
- `generate_systemd_units()`: ui/audio/core mit `Restart=always` + `WatchdogSec`, Power-Button-`path`-Unit
- `generate_boot_script()`: whisper.cpp (`-DWHISPER_NO_BLAS`), llama.cpp (`-DGGML_NATIVE`), Piper
- `shutdown_protocol.poweroff_command()`: Reihenfolge erzwungen (Dienste → WAL-Checkpoint → sync → poweroff), executes niemals

### Betriebshinweise
- Tests auf Windows-Host benötigen `PYTHONUTF8=1` (Arabisch/Emoji-Inhalte vs. cp1252) — keine Produkt-Auswirkung, Py-Pi-Native-Runner unproblematisch
- Disk-Space-Hinweis: `tools/_raw/` enthält ~162 MB Build-Cache (dpap_tarball + filtered jsonl etc.) — bei Platzdruck löschbar (recipes.db ist der Build-Output)

**Alle 6 Phasen + Phase 2b/3a des LiveFlow-OS-Softwarekerns abgeschlossen.** Verbleibend für Geräteproduktion: Phase-6-Hardware-Verifikation auf echtem CM5 (🟡-Markierungen), Mushaf-Font (KFGQPC Uthmanic) bundling, LLM-Binary-Build.


## 2026-12-06 — Pre-Hardware-Vorbereitung abgeschlossen ✅

**40-Sprachen-Verifikation (Subagent + Hauptagent kombiniert):**
- **Text:** 40/40 geprüft; Kern komplett (kids 73/73 + recipes + quran): en, tr — Kids voll: 5/40 (de/en/ar/es/fr/tr-Basis); quran-Übersetzungen 7/40 (en/de/tr/fr/es/ru + Transliterationen en/tr/ru); UI-Strings de/en/ar = Kern, Rest Phase-4-nachziehbar
- **TTS (Piper): 38/40 komplett** — nur `hr`/`ms` ohne Piper-Voice (v1.0.0 + main 404) → espeak-ng-Fallback dokumentiert; 15 language_packs-Zeilen sind stale (ur/he/ko/bn/ta/te/th neu entdeckte medium-Stimmen) → Migrations-Satz für Phase 5 vorbereitet, **keine DB-Mutation**
- **STT (Whisper): 40/40** (inkl. en-GB→en), `models/whisper/ggml-base.bin` (141 MB) + `ggml-small.bin` (465 MB) heruntergeladen
- **Piper-Stimmen:** 38 Sprachen als medium heruntergeladen (2,33 GB), `models/piper/SHA256SUMS` (78 Einträge); gesamt ~2,92 GB bei 357 GB frei
- Tracking-Logs: `brain/LANG_40_COVERAGE.md` (Matrix + Gaps + Fallbacks) & Fortschrittszähler im Agent STDOUT

**Tools installiert:** cmake (+cpack/ctest via winget), 7-Zip (Link-Refresh nötig); vorhanden: sqlite3, ffmpeg, curl, jq, git, ninja

**Mushaf-Font:** verifiziert — `KFGQPCUthmanicScriptHAFS.ttf` (237 KB, 1 412 Glyphen: 256 arabisch + 332 FUA-F0xx) + Tajweed-FarbfaltAlternative; offizielle CDN-URL 404 → GitHub-Mirror; siehe `brain/PREFLASH_ARTIFACTS.md` (inkl. 604-Seiten-QCF-Pfad-Hinweis)

**llama.cpp:** Tag `v1.1.1` gepinnt; Qwen2.5-3B-Q4_K_M = 1,96 GB (passt ins 2,5-GB-Budget) + 1,5B-Fallback (1,12 GB) — Größen rekord, kein Download (auf Pi nachziehen)

**🟡-Abgleich:** alle 6 pi_image-Marker klassifiziert — Mik-MEMS-Overlay = POST-HARDWARE-CHECK; Kiosk-Binary/dwc2 = image-konfigurierbar; Boot-Flags = verifiziert

**Datenbanken/Updater:** alle 4 Originale `integrity_check=ok` (read-only); Updater-Trockenzyklus auf Kopien: SHA→WAL→Backup-API→Swap→Migration→Rollback, alle 9 DATA_TABLES überlebt, Integrität ok

**pytest: 501/501** (Windows-Host-Hinweis: `--basetemp` auf D: wegen C:-Platzdruck; `PYTHONUTF8=1`)

**Offen bis Hardware-Eintreffen:** Mik-Modul-Variante (INMP441 vs. USB-Codec) festlegen → Overlay, Magnete/Stand-Pads physisch, DSI-FPC-Routing, Piper für hr/ms (espeak-ng oder Voice-Findung), 15 stale language_packs-Migration ausrollen.


## 2026-12-07 — Phase 7: Productivity-Apps & Pro-Tablet-Controller ✅

**Suite: 620/620 grün** (136 s) — bestehende 576/576 unangetastet + 44 neue Phase-7-Tests.

**Doku:** `liveflow_os_reference.md` §3e (On-Demand-Katalog, Auto-Close, LLM-Exklusiv-Priorität, Pro-Controller + Privacy-Sandbox), `workflow.md` **Phase 7** mit Gate-Check 7, Masterprompt `ptompt.md` §2d.

**Implementierung:**
| Datei | Kern |
|---|---|
| `core/app_lifecycle_manager.py` | Kuratierter ARM64-Katalog (abiword/gnumeric/LibreOffice-Option/OnlyOffice/evince/qpdfview), **Blockliste hart** (social/streaming/messenger/auto_start_daemon — gesprochene Ablehnung), RAM-Budgets (Einzel ≤ 500 MB / gesamt ≤ 700 MB, erzwungen vor Start), **Auto-Close**: Save-Hook → SIGTERM (Grace) → SIGKILL/Popen.kill → 0-Restlast; Fokus-Verlust + 30 s Idle; Windows-safe Liveness-Probe (Popen-basiert statt os.kill-0, das auf Windows harte Kills macht!), PanicStop-Komponente pro App |
| `core/llm_resource_arbiter.py` | `inference_begin()` pausiert nur Backgrounds (SIGSTOP-Contract via `pause_fn`-Injection), **PROTECTED/Critical unberührt** (media_player/soft_limiter/TTS-STT/VoiceEngine/PanicStop/SystemGuard; alarm/adhan/timer — Namens-Override erzwungen), `inference_end()` → 10 s Cooldown → `tick()`-Release (SIGCONT), `release_now()` = PanicStop-Hook ohne Cooldown, Reentrancy + MAX_PAUSE_SETS-Guard |
| `core/pro_tablet_controller.py` | `execute(action, params, confirm_token)`-Gateway: **Privacy-Sandbox** (diary/calendar/lists/pins/private_documents verlassen Gerät NIE — Exfiltration-Guard VOR allem, Bestätigung kann Übergehung nicht erlauben), **Confirm-Pflicht** für 13 destruktive/System-Aktionen (One-Shot-Tokens, 120 s TTL, ohne Token → gesprochene Ablehnung), 15 steerbare Handler (open_module/open_app/create_document/create_spreadsheet/set_theme/set_timer/set_alarm/read_aloud/mushaf_open/recipe_search/diagnostics/tts_say/delete_entry/shutdown/reboot/…), Log-Redaction persönlicher Keys |
| `setup/productivity_apps.py` | Katalog-View (Größen/Install-Status/Budgets), Install/Uninstall via Installer-Injection (Disk-Guard), Launch erfordert Install |
| `ui/server.py` | 7 additive Routen: `/api/apps/catalog|install|uninstall|launch|close`, `/api/pro/execute|privacy` (503-Degrade ohne Services, 400 auf fehlender Bestätigung) |

**Test-getriebene Fixes (Phase 7):**
- `test_phase2_brain.py`: Monitor-Tests RAM-deterministisch gemacht (Host hatte nur ~940 MB frei → RAM-Guard erzwang korrekt 0-ms-Fallback; Tests injecten jetzt 5 GB frei)
- `test_databases.py`: FTS-Perf-Test → Best-of-3-Warm-Messung (Cold-Query auf belastetem Host 14,8 ms ≠ Device-Contract <5 ms warm)
- `modules/flashcards.py`: **echter Bug gefixt** — `next_review_at`-Stamps waren Format-gemischt (date-iso vs datetime → lexikografischer Vergleich schlug fehl); jetzt uniform `YYYY-MM-DD HH:MM:SS`, neue Karten sind sofort fällig; `test_phase3_modules.py` Due-Cut dynamisch
- `core/app_lifecycle_manager.py`: Windows-`os.kill(pid,0)`-Problematik (harte Kills!) durch Popen-basierte Liveness-Probe ersetzt; Grace via `LIVEFLOW_TERM_GRACE_S` überstimmbar

**Gate-Check 7: alle Kriterien erfüllt** (Auto-Close + Save-Hook + 0 Restlast, Blocklisten-Ablehnung gesprochen, Arbiter-Pause→Cooldown→Release mit geschützten Ausnahmen, Privacy-Block, Confirm-Ablehnung, UI-Routen integriert).
## LiveFlow OS — Meilenstein-Historie (Fortsetzung, Software)

| Datum | Meilenstein |
|---|---|
| 2026-12-06 | **LiveFlow OS Phasen 0-7 komplett:** 4 DBs (recipes 87k/Sacred 6.236 Verse/Kids 2.467 Vokabeln/liveflow 16 Tabellen), Brain-Kern in `core/`, Blind-First, 10 Fachmodule, Touch-UI, Updater, Pi-Image, Pre-HW-Verifizierung, Productivity/Pro-Controller — **620/620 Tests** |
| 2026-12-07 | **Malware-Vorfall** auf Dev-PC entdeckt & neutralisiert (Fake-Task `XblGameCachesTask` → obfuskierte `onedrive-sync.ps1`, alle 60 s seit Mai); Persistenz-Sweep komplett clean; dokumentiert in `brain/MISTAKES.md` |
| 2026-12-07 | **Phase 8 komplett:** Mic-Mute-Vollstopp + 3-Stufen-Power-Taster + Kontext-Tastatur (`core/shortcuts.py`), verbindliche 40-Sprachen-Schicht (`modules/i18n.py` + Paritäts-Test), 8 neue inklusive/Alltags-Module (`kids_canvas`, `quick_finder`, `quick_notes_calc`, `daily_briefing`, `visual_alerts`, `senior_mode`, `reading_ruler`, `travel_emergency`), UI: 27 neue Routen + Mic-Badge + Live-Untertitel — **739/739 Tests** (620 Alt + 119 Neu, isolierte DB-Kopien, keine Regression) |
| 2026-12-07 | **Phase 9 komplett:** 6–10x-Notfall-Mehrfachdruck + Voice-Notfallziel (`core/emergency_trigger.py`: FSM mit konfigurierbar Schwelle 6..10, effektives Zeitfenster, Touch-Lock-Reset, per-Press-Earcon+Zähler-Feedback, temporärer Mikrofon-Notfallbypass mit garantierter Wiederherstellung, Fallback-Hierarchie kein-Netz/Ziel-erreichbar-kein-Ziel) + SIM/LTE-Modem-Schnittstelle (`core/modem_manager.py`: SIM-FSM, RSSI-Balken, place_call-Contract, Notfallpfad cellular>wlan>local_card) + Diagnostics-Modem-Block + 15 i18n-Keys (Core-7) + 9 UI-Routen — **858/858 Tests** (739 Alt + 119 Neu). Bug-Isolation: ContextGuard-Test-Geleak in liveflow.db bereinigt (452 Zeilen), Tests auf Kopien

### Phase-8-Details (2026-12-07)
- `core/shortcuts.py`: `MicMuteController` (Capture-Stop + whisper-Unload + Wake-Block, Badge über `SystemGuard.mic_mute_status()`), `PowerButtonMachine` (kurz=Mic, Doppel=PanicStop, lang=Shutdown-Overlay via `SystemGuard.shutdown_confirmation()`), `ShortcutDispatcher` (Mushaf-RTL-Pfeil-Inversion, Lesemodus-Buchstabensperre, Ctrl+1..9, vorlesbare F1-Hilfe).
- `modules/i18n.py`: `LANG_40` = exakter Spiegel von `language_packs`; Fallback exakt→Familie→en→Key (nie eine Lücke); RTL ar/he/fa/ur+Varianten; Farbnamen-Registry für den Zeichner.
- Neue Module folgen ALLE den Systemregeln: Auto-Close (0-Restlast), LLM-Vorrang (`pause()/resume()`-Hooks), PanicStop-/VolumeProfiles-Anbindung, Offline-normal, parameterized SQL, i18n-Parität.
- UI: `/api/mic*`, `/api/power/button`, `/api/shortcuts/*`, `/api/canvas/*`, `/api/finder/*`, `/api/notes/*`, `/api/calc`, `/api/senior*`, `/api/reading_ruler`, `/api/guest/enter`, `/api/emergency/*`, `/api/travel/*`, `/api/briefing`, `/api/captions`, `/api/alerts` + Mic-Badge/Live-Untertitel in der Kiosk-Shell (`render_shell` dynamisch).
- Fix-Artefakte: Reading-Ruler-Deadlock (self-lock re-entry) durch `_ui_state_locked()` gelöst; QuickFinder-Regex (Artikel-Handling); VisualAlerts-`captions()`-Leerlisten-Slice.
- Doku synchron: `liveflow_os_reference.md` §5f + Verzeichnisbaum, `workflow.md` Phase 8 (Unterphasen 8.1-8.4 + Gate-Check 8), `ptompt.md` §3b.

### Phase-9-Details (2026-12-07)
- `core/emergency_trigger.py`: `EmergencyTrigger` (Schwelle 6..10 konfigurierbar, effektives Fenster = max(6,0 s, (min-1)×1,2 s + Eps), Intervall-Gap 1,2 s mit 10 ms Boundary-Toleranz, `reset(reason)` + Touch-Lock-Priorität, per-Press-Feeback über i18n/Zähler) + `EmergencyGoalStore` (eigenes Table in emergency.db, propose/confirm-Flow gesprochen und persistiert) + Fallbacks (kein Netz → Status `Kein Netz / kein Mobilfunk` + Hook NICHT aufgerufen; Ziel nicht erreichbar → lokaler Alarm aktiv; keine Zielkonfig → klarer Setup-Hinweis).
- Mikrofon-Notfall-Interaktion: temporärer Notfall-Bypass an `MicMuteController` (`emergency_bypass_begin/end`), normale Mute-Logik außerhalb des Notfalls UND nach der Freigabe exakt wiederhergestellt, Bypass-Grant auch bei defekter Mikrofon-HW robust.
- `core/modem_manager.py`: SIM-FSM, RSSI-Balken (0–5), `place_call()` mit strukturiertem Ergebnis-Contract, Notfallpfad-Hierarchie cellular > wlan > local_card, `DiagnosticsSnapshot.modem_view()` als Geräte-Check.
- UI-Integration: `/api/emergency/press|reset|status|goal/propose|goal/confirm|goal|feedback` + `/api/modem/status` + Diagnostics-Modem-Block (validiert, 503-Degrad, 404 ohne Ziel).
- Doku synchron: `liveflow_os_reference.md` §5g + Verzeichnisbaum, `workflow.md` Phase 9 (Unterphasen 9.1–9.3 + Gate-Check 9), `ptompt.md` §5.

### Phase-10-Details (2026-12-07, Schreib- & Impuls-Tafel — vor FreeCAD-Lauf)
- `modules/live_scribe_board.py` (NEU): `ScribeBoard` — Pflicht-Modus-Auswahl (`start()` → `asking_mode`; Append/Revise/Paragraph/Read/Pins verweigern ohne `choose_mode(handwriting|computer_design)`), 6 Design-Presets (`editorial_clean/quran_calligraphy/focus_minimal/warm_daily/calm_night/poster_quote`) mit Live-Wechsel ohne Textverlust (quran_calligraphy ↔ handwriting), Theme LIGHT/DARK/AUTO/high_contrast, Font-Skalen normal/large/xl mit Auto-Fit (Dichte-Grenzen 480/320/200), Live-Diktat (`dictate()` über STT-Injection, klarer Nicht-verstanden-Status), `revise_last`/Absatzmarker/Vorlesen inkl. Captions-Mirror.
- KI-Formatierung: `set_polish()` + `polish_fn` (llama.cpp-Hook in der Geräte-Laufzeit) mit sicherem Rohtext-Fallback in 3 Fällen (deaktiviert, Arbiter `inference_active()`, Hook-Exception/`PolishFallback`) + `naive_polish` offline (ar/he caseless-sicher).
- Impuls-Pins: `pin_text` (text/quote/advice/aya) + `pin_aya` (Uthmani immer RTL + Übersetzung mit eigener Richtung, `display_dim`), `unpin`; Tages-Impuls `daily_impulse` (Aya-Rotation 112:1–3 mit Sacred, sonst lokalisierter Rat + offene Aufgaben) + `daily_impulse_text()`-Briefing-Slot — OHNE Kalender-Überladung (`DailyBriefing.compose` hat jetzt „Impuls:“-Absatz).
- Drafts & Export: `scribe_drafts`/`scribe_pins` in strikt isolierter `scribe_board.db` (Produktions-DBs bleiben unberührt — eigener Mutationsguard-Test), `restore_draft`; Export an `quick_notes`/`diary` (on-device, text_dir-korrekt).
- Auto-Close: `leave()` speichert den Entwurf und leert den Session-Buffer komplett (0 Restzeilen, Mode zurück in Frage-Zustand).
- Integration: FastRouter-Intent `scribe_open` (de/en/ar-Triggersätze getestet, <5 ms), Pro-Controller `STEERABLE += scribe_board` + `_do_scribe_board` (10 Ops, Privacy-Sandbox bleibt), Shortcuts `scribe_board`-Kontext (Buchstaben erlaubt — kein Lese-Modus), `DailyBriefing` Impuls-Slot, sacred_islam-Aya-Vertrag.
- i18n: 36 neue Keys (scribe.* incl. 6 Design-Namen) — Core-7 komplett, 40-Sweep 0 Lücken.
- UI: 20 neue Routen `/api/scribe*` (state inkl. drafts_count+pins, start/mode/design/theme/font/append/dictate/revise/paragraph/read/polish/pin/pin_aya/unpin/impulse/drafts/restore/export/leave) — validiert, 503-Degradation, 404 für fehlende Drafts/Pins.
- Tests: `tests/test_live_scribe_board.py` — **128 Tests** (Trigger-Matrix, Pflicht-Modus, Design-Switch ohne Textverlust, Auto-Fit-Stepwise, Polish-Fallbacks, Aya-Pins, Impuls/Briefing-Slot, Export+text_dir, Auto-Close, DB-Isolation + Prod-Mutationsguard, 20 UI-Routen, Parität). **Gesamtsuite 1014/1014 grün (858→1014, 0 Regressionen).**

### Phase-11-Details (2026-12-07, Flexible Lautstärke- & Komfort-Steuerung — vor FreeCAD-Lauf)
- `audio/volume_profiles.py` (erweitert): `step_channel` (fine ±2 / coarse ±15 / strong ±45, hart 0..100 geclamped), `set_channel_level` (absolut, mute-bewusst), verlustfreies `mute/unmute/toggle_mute` (Level bleibt gespeichert, gemeldet 0, Restore exakt beim Unmute; Up-Step belebt den Ton), `active_channel` (media aktiv → media_quran_books, sonst system_tts; **alarm_prayer wird NIE automatisch angesprochen**), `adjust()` Ein-Aufruf-Schnittstelle; `get_effective_gain` respektiert Mute + MASTER_GAIN_CAP.
- `core/fast_router.py` (erweitert): 9 neue Intents (`volume_up/down/set/mute/unmute`, `comfort_back/home/display_off/font/theme`, `panic_stop`) mit Parameter-Extraktion (strength fine/coarse/strong, channel-Aliase de/en/ar, percent 0..100, font-Richtung). Prioritätsdisambiguierung: volume/comfort/panic schlagen gleichstarke Domain-Intents („Koran lauter" = Volumen, nicht Sure öffnen). Latenz bleibt < 5 ms (0,07 ms im Test), 0 Rückfragen, 0 Popups.
- `core/shortcuts.py` (erweitert): Ctrl+Alt+↑/↓ = Lautstärke, F8 = Stumm-Toggle (jeder Kontext inkl. scribe_board; Lese-Modus-Pfeile unberührt); `TwoFingerGestures` (vertikal = Lautstärke up/down, horizontal = Zurück; zu kurze <24 px + diagonale Wisch-Gesten sauber abgelehnt, keine Rateei).
- `ui/server.py` (erweitert): 3 Routen (`GET /api/volume` Kanalzustände + aktiver Kanal, `POST /api/volume/adjust` action/strength/value/context, `POST /api/volume/channel` op-Whitelist state/set/mute/unmute/toggle_mute) — validiert, 503-Degradation; **Quick-Control-Schubblade** in der Kiosk-Shell (Topbar-Tip/Wisch; Slider je Kanal + Stumm-Toggle + Schnellaktionen Zurück/Display-aus/2s-Lock/A±/Theme + Statuszeile; **Auto-Einklappen bei 6-s-Inaktivität oder Außen-Antippen; AJAX-only — kein Modul-Reload, kein Zustandsverlust**); 2-Finger-Gesten-Listener (Touchstart/Touchend-Handler).
- Ruhige Rückmeldung: `volume.report_*`-Berichte dezent als Statuszeile + Live-Untertitel; gesprochen nur im Blind-First-Modus; laufendes Vorlesen/Medien wird NICHT abgewürgt (nur Gain-Anpassung, SoftLimiter unberührt).
- i18n: 14 neue Volume-Keys (3 Kanal-Labels + state_spoken + 9 Berichte/Statuszeilen/Titel) — Core-7 komplett, 40-Sweep 0 Lücken, RTL unverändert.
- Tests: `tests/test_volume_comfort.py` — **110 Tests** (Router-Matrix incl. Nicht-Regression auf Domain-Intents + Latenzbudget, Schritt-Mathematik incl. Clamping, Mute-Verlustfreiheit, aktiver Kanal, Gesten-Klassifikation, Shortcut-Dispatch incl. Lese-Modus-Stabilität, alle UI-Routen incl. 503/400, Shell-Drawer-Marker, 40-Sprachen-Parität). **Gesamtsuite 1138/1138 grün (1014→1138, 0 Regressionen).**

## 2026-12-07 — Phase 9: Notfall-Mehrfachdruck, Voice-Notfallziel & Modem-Schnittstelle ✅

**Suite: 858/858 grün** (116,9 s) — 739 Alt unangetastet + 101 neue Phase-9-Tests + 18 Paritäts-Sweeps der neuen Keys.

**Doku:** `liveflow_os_reference.md` §5g + Verzeichnisbaum, `workflow.md` **Phase 9** (9.1–9.3 + Gate-Check 9), `ptompt.md` §5, `brain/PROJECT_STATE.md` Phase-9-Details, `brain/SAVEPOINT_2026-12-07_LiveFlowOS_phase9_complete.md`.

**Implementierung:**
| Datei | Kern |
|---|---|
| `core/emergency_trigger.py` (NEU) | `EmergencyTrigger`: `min_presses` 6..10 hart validiert (`clamp_min_presses`), effektives Fenster `max(6,0 s, (min-1)×1,2 s + Eps)` — Volltempo-Ablauf kann nie fälschlich verfallen; Intervall-Gap 1,2 s mit 10 ms Boundary-Toleranz (Float-Jitter an der exakten Grenze); `reset(reason)` mit gesprochener Rückgabe; Touch-Lock-Priorität vor dem Zähler (kein Trigger bei aktivem Lock); **per-Press-Feedback**: Earcon-`PROCESSING`-Takt + gesprochener i18n-Zähler („3 von 6“, alle 40 Sprachen); `touch_lock_check`-Injection. `EmergencyGoalStore`: `emergency_goal`-Tabelle (emergency.db, wie Notfallkarte), Voice-Setup `propose`(spricht Vorschlag + Bestätigungsfrage)→`confirm`(speichert + spricht Ziel), Persistenz-getestet. `_execute_flow()`: lokaler Alarm (VisualAlert-Fullscreen-Puls) + Vorlesen der Notfallkarte + Kontakt-Hook NUR bei Netz — Fallbacks: `no_network` (Hook NICHT aufgerufen), `no_goal_configured`, `target_unreachable` (Hook-Crash strukturiert, nie Exceptions), `flow_complete` |
| `core/shortcuts.py` (erweitert) | `MicMuteController`: `emergency_bypass_begin()` → Restorer-Callable; Bypass schaltet nur den Notfall-Bypass (wake_ok_during_emergency), Muted-Zustand selbst bleibt unverändert; `emergency_bypass_end()` stellt exakt die normale Logik wiederher. Ohne Mute → None (kein No-op-Bypass) |
| `core/modem_manager.py` (NEU) | `ModemManager`: injizierbare Proben (`probe_fn/sim_read_fn/signal_fn/wlan_probe/call_hook`), SIM-FSM (no_sim→pin_required→ready→registered/roaming/denied; unbekannt→no_sim), `rssm_to_bars()` 0..5 (≤ -100 dBm = 0), `place_call()` mit strukturiertem Ergebnis-Contract (kein Modem/SIM nicht reg./kein Hook/Hook-Crash = strukturierte Gründe, nie raise), `status()` mit Notfallpfad-Hierarchie `cellular > wlan > local_card` |
| `modules/diagnostics.py` (erweitert) | `modem_view()`: Diagnose-Zeilen (Modem/SIM/Registered/Signal X/5/Emergency path) + roher Status fürs UI-Badge; graceful ohne Modem („not detected") |
| `modules/i18n.py` (erweitert) | 15 neue Keys (13 emergency.* + 5 modem.*) — alle mit Core-7-Direkteinträgen, Arabisch in echter Schrift, count_feedback mit `{n}/{m}`-Platzhaltern |
| `ui/server.py` (erweitert) | 8 neue Routen: `/api/emergency/press|reset|status|goal/propose|goal/confirm|goal|feedback`, `/api/modem/status` + Diagnostics-Route um `modem`-Block erweitert. Alle validiert (`now`-Range, kind-Whitelist, label-Länge), 503-Degradation ohne Services, 404 ohne Ziel |
| `tests/test_phase9_emergency_modem.py` (NEU) | 101 Tests: Schwelle 6..10 + Bounds-Verweigerung, Volltempo-Ablauf, Intervall-Gap/Fenster-Reset, Touch-Lock-Reset, per-Press-Feedback-Shape, Voice-Goal-Flow + Persistenz, alle Notfall-Fallbacks, Visual-Alert-Fired, Card-Read, Mic-Bypass-Grant+Restore (inkl. defekter Mic), Modem-SIM-Matrix + RSSI + Call-Contract + Pfad-Hierarchie, Diagnostics-Rows, 8 UI-Routen inkl. Validierung/503/404, 40-Sprachen-Parität (Core-7-Direkt + all-40-resolution + Arabisch-Schrift-Assert) |

**Bug-Isolation-Fix (wichtige Lücke geschlossen):** `tests/test_phase2_brain.py::TestContextGuard` nutzte vorher die ECHTE `storage/liveflow.db` und schrieb 452 Checkpoint-Zeilen hinein (Verstoß gegen die Phase-8-Regel „echte DBs nie von Tests berührt"). Jetzt: schema-copys in tempfile; geleakete 452 Zeilen gelöscht (`DELETE FROM session_checkpoints` + `wal_checkpoint(TRUNCATE)`, quick_check ok).

**Gate-Check 9: alle Kriterien erfüllt** (Schwelle 6–10 konfigurierbar/grenzwertig, Zeitfenster + Intervall + Reset sauber, Feedback pro Druck, Voice-Setup-Flow, Mikrofon-Interaktion mit exakter Wiederherstellung, Modem-/SIM-Status vollständig im Geräte-Check, 40-Sprachen-Parität, UI-Routen, Gesamtsuite grün, echte DBs unberührt).

### Code-Review-Doku (2026-12-07)
- `docs/LIVEFLOW_OS_COMPLETE_OVERVIEW.md` (NEU, 49,9 KB / 327 Zeilen): vollständig code-basierte Systemübersicht (Phasen 0–9, 858/858 Tests) für Sponsoren/Händler/Endnutzer — 7 Kapitel: Executive Summary, Architektur & Datenhaltung (Schichtenmodell, 68 API-Routen, DB-Zeilenzahlen, Ressourcenverträge), Modul-Lexikon A–Z, Bedienung (Power 3-Stufen, Shortcuts, Notfall 6–10×, Modem), Inklusion/40 Sprachen, Händler-/HW-Hinweise inkl. bewusst offener Punkte (FreeCAD/Gehäuse separat vorgemerkt), Review-Befunde (ContextGuard-Geleak behoben, Boundary-Epsilon, sacred_other-Kurated-Design, wizard/releases-Ordnerstatus als bewusstes Design, keine Stubs).

## Phase 11 (2026-12-07) — Flexible Lautstärke- & Komfort-Steuerung ✅

**Suite: 1138/1138 grün** — 1014 Alt unangetastet + 110 neue Phase-11-Tests.

**Doku:** `liveflow_os_reference.md` §5i + Tree, `workflow.md` Phase 11 (11.1–11.3 + Gate-Check 11), `ptompt.md` §7, `docs/LIVEFLOW_OS_COMPLETE_OVERVIEW.md` (quick_control_layer-Abschnitt + Shortcut-Tabelle), `brain/PROJECT_STATE.md` Phase-11-Details, `brain/SAVEPOINT_2026-12-07_LiveFlowOS_phase11_comfort_complete.md`.

**Implementierung:**
| Datei | Kern |
|---|---|
| `audio/volume_profiles.py` | `step_channel` (fine ±2/coarse ±15/strong ±45, hart 0..100 geclamped), verlustfreies Mute (Level bleibt gespeichert, Restore beim Unmute, Up-Step belebt den Ton), `active_channel` (media-Kontext → media; alarm_prayer NIE automatisch), `adjust()` Ein-Aufruf-Surface |
| `core/fast_router.py` | 9 neue Intents `volume_up/down/set/mute/unmute` + `comfort_back/home/display_off/font/theme` + `panic_stop`; Extraktion strength/channel/percent/font-direction; Prioritätsdisambiguierung („Koran lauter" = Volumen); 0,07 ms Ø Latenz |
| `core/shortcuts.py` | Ctrl+Alt+↑/↓ + F8 (alle Kontexte); `TwoFingerGestures` (vertikal = Lautstärke, horizontal = Zurück, <24 px/diagonal abgelehnt) |
| `ui/server.py` | `GET /api/volume` + `POST /api/volume/adjust` + `POST /api/volume/channel` (op-Whitelist, 503-Degradation); Quick-Control-Schublade mit Slidern/Toggles/Schnellaktionen, Auto-Einklappen (6 s Idle/Außen-Tap, AJAX-only = kein Modul-Reload); 2-Finger-Touch-Listener |
| `modules/i18n.py` | 14 neue volume.*-Keys — Core-7 komplett, 40-Sweep 0 Lücken |

**Test-getriebene Fixes (Phase 11):**
- `_acc`-Fold-Quirk: „ö"→„o" UND „ß"→„ss" — Font-Richtungs-Erkennung matcht jetzt gefaltete Formen („grosser").
- Arabische Volumen-Trigger mit AL-Artikel-Varianten („أعلى الصوت" UND „أعلى صوت").
- Prioritätsdisambiguierung mit 0,06-Toleranz (Float-Grenze 0.9−0.85 > „exakt 0.05" durch Binary-Jitter).
- `_h_volume_channel` op-Whitelist („destroy"-Op wurde fälschlich als no-op akzeptiert).
- Router-Non-Regression: alle Domain-Intents (Rezepte/Timer/Koran/Einkauf/Kids/Diary) unverändert grün.

**Gate-Check 11: alle Kriterien erfüllt** (deterministische Intents < 5 ms ohne Rückfragen/Popups, verlustfreies Mute, Kanal-Automatik mit alarm-Exklusion, Gesten + Shortcuts + Schublade ohne Modul-Reload, ruhige Rückmeldung mit Live-Untertiteln, 40-Sprachen-Parität, 0 Regressionen, echte DBs unberührt).

## 2026-12-07 — Phase 12: Setup-gated Quran Al-Afasy Learn- & Einschlaf-Modus ✅

**Suite: 1259/1259 grün** (104 s) — 1138 Alt unangetastet + 103 neue Phase-12-Tests.

| Datei | Kern |
|---|---|
| `modules/quran_afasy_mode.py` (NEU) | `QuranAfasyMode` (Setup-Gate fail-closed über `user_profile.religion_mode`/SetupGate-Proxy; `SegmentStore` SHA-256+Größe gegen Manifest; verifizierter Download über DownloadManager mit Disk-Guard/Abbruch/Offline-Vertrag; exakte DB-Sync-Anzeige inkl. `translation_exact_source`; Display-aus/Audio-weiter-Kanal; Lern-/Wiederholungs-Modus mit separatem `learning`-Bookmark + `learning_progress`-Zeile; Schlaf-Timer 1..720 (injizierbare Uhr) mit genauem Resume: Ablauf/stop/leave speichert Sure/Vers/Segment-Index in `sleep_resume`-Tabelle + `sleep_resume`-Bookmark mit NÄCHSTER Position; PanicStop-Komponente `afasy_media`; eigene strikt isolierte `afasy_sleep.db`) |
| `core/fast_router.py` (erweitert) | 6 neue Intents `afasy_play/status/resume/translation/repeat` + `sleep_timer` (Minuten-Extraktion inkl. de/en/ar Zahwörter, An/Aus-Extraktion der Übersetzung); Prioritätsliste erweitert; Router-Latenz bleibt < 5 ms; Anti-Falsch-Positiv-Matrix grün (Timer/Rezepte/Mushaf/Volume unverändert) |
| `ui/server.py` (erweitert) | 16 Routen `/api/afasy*` (state/status/download/verify/cancel/play/learning/next/translation/sleep/sleep-state/sleep-cancel/resume/stop/leave/tick) — Validierung 400, Gate 403, fehlende Position 404, unverifiziertes Segment 409, 503-Degradation |
| `modules/i18n.py` (erweitert) | 18 neue `afasy.*`-Keys — Core-7-Direkteinträge, Arabisch in echter Schrift, 40-Sweep 720/720 |
| Tests | `tests/test_quran_afasy_mode.py` (103): Gate aktiv/inaktiv + fail-closed + echte-DB-Standard, Download-Verifikation/-Ablehnung/-Disk-Guard/-Offline, Sync-/Übersetztions-Exaktheit 1:1, Display-off, Lern-Wiederholung + Fortschritt, Timer + exakte Fortsetzung ohne Schleife + Lesezeichen-Trennung, Sprachbefehle + Latenzbudget, 16 UI-Routen, 40-Sprachen-Parität, DB-Isolation + Mutation-Guards |

**Gate-Check 12: alle Kriterien erfüllt** (Setup-Gate aktiv/inaktiv, verifizierter Download + Offline-Fallback, Sync + exakte Übersetzung, Schlaf-Timer mit benutzerdefinierten Minuten + exakte Fortsetzung ohne Schleife, Lern-Wiederholung, Sprachbefehle, UI-Routen, 40 Sprachen, DB-Schutz). Prod-DB-Postcheck: checkpoints 0, afasy-Bookmarks 0, quick_check ok — echte `storage/*.db` nie berührt.

**Nächster Schritt:** FreeCAD-Session (Gehäuse-/Bauraumläufe) — Savepoint gesetzt.

**Savepoints:** `brain/SAVEPOINT_2026-12-07_LiveFlowOS_phase12_afasy_complete.md` · `brain/SAVEPOINT_2026-12-07_LiveFlowOS_phase13_offline_preflight_complete.md` · `brain/SAVEPOINT_2026-12-07_LiveFlowOS_phase14_visuals_healthy_complete.md`

## 2026-12-07 — Phase 13: 100 % Offline-Vorinstallation Al-Afasy ✅

**Suite: 1277/1277 grün** (84 s) — 1259 Alt unangetastet + 18 neue/angeglichene Phase-13-Tests.

| Datei | Kern |
|---|---|
| `setup/preinstalled_afasy.py` (NEU) | 100 % offline paketierter Al-Afasy-Store: `PREINSTALLED_SOURCE_DIRS` (Repo `audio/afasy_preinstalled` / Gerät `/opt/liveflow/app/packages/afasy_preinstalled` / Fallback), `MANIFEST_FILE = user_data/afasy_manifest.json`, `load_segment_rows(_source)` (read-only ar.alafasy-Zeilen), `build_manifest_from_source` (SHA-256+Größe je Segment, strikt all-or-nothing-Report), `ensure_preinstalled` (idempotent Quelle→Store + atomarer Manifest-Write; Status `preinstalled_seeded/ready/incomplete`; `network_used` IMMER False; niemals Raise), `preinstallation_status` (Existenz+Größe-Status, `deep_verify`-Audit), Lazy-Imports gegen Zirkel |
| `modules/quran_afasy_mode.py` (erweitert) | `manifest_file`-Param (auto-loads Vorinstallations-Manifest), `preinstallation_status()` + `QuranAfasyMode.preinstall()`-Wrapper, `OFFLINE_PREINSTALLED=True`/`_offline_mode`-Contract, `download_surah()` = rein lokale Verifizierungs-Kurzschluss-Aktion (`already_verified` + gesprochenes `preinstalled_ready` ODER strukturierte `preinstalled_incomplete`-Refusal; NIE Netz/NIE DownloadManager-Aufruf), `cancel_download()` = Offline-NoOp (`network_used:False`), 3 neue i18n-Keys referenziert |
| `modules/i18n.py` (erweitert) | 3 neue Keys `afasy.preinstalled_ready` / `afasy.preinstalled_incomplete` / `afasy.net_free` — Core-7 direkt, 21-Key-Sweep 840/840 |
| `ui/server.py` (erweitert) | `/api/afasy`-Status liefert `preinstalled`-Block (`offline_only: True`, `complete`) |
| Tests: `tests/test_quran_afasy_mode.py` | +18 (118 gesamt): Offline-Erstbetrieb ohne WLAN und ohne manager (Play/Lern/Schlaf/Resume), idempotente Vorinstallation (2. Lauf = 0 Kopien), Download-Kurzschluss offline (Item nie geplant), unvollständiges Paket strukturiert ohne Netz, Gate bleibt über Vorinstallation hinaus aktiv, quellen-robust/DB-missing strukturiert, Status-Route-Contract, 21-Key-Parität |

**Garantien (getestet):** kein WLAN/Internet in Einrichtung/Freischaltung/Wiedergabe/Lern/Schlaf/Resume; alle Antworten tragen `network_used=False`/`offline_only=True`; Legacy-Hooks nie blockierend; Setup-Gate unverändert; exakte Fortsetzung ohne Schleife unangetastet; Auto-Close/Arbiter/Volume/i18n unberührt.

**Nächster Schritt:** FreeCAD-Session (Savepoint verweist auf Phase 13).

## 2026-12-07 — Phase 14: Systemweite visuelle Aufwertung + Gesunde Küche + 50+ ✅

**Suite: 1402/1402 grün** (79 s) — 1277 Alt unangetastet + 112 neue Phase-14-Tests.

| Datei | Kern |
|---|---|
| `ui/svg_visuals.py` (NEU) | 13 deterministische SVG-Generatoren (Step-Flow LTR/RTL-gespiegelt, Progress-Ring, 20 Piktogramme, Timer-Bar RTL-Füllrichtung, Exercise-Frames mit Posen/Atem-/Gelenk-Markern + Sitz-/Steh-/Balance-/Dehn-Variante, Trace-Guides mit nummerierter Strichfolge, Nutrition-Badges mit ~-Schätzmarker, Qibla-Kompass, Belohnungs-Sterne, Alert-Glyphen, Ruler-Vorschau, Mushaf-Scaffold (setup-gated), Scribe-Style-Vorschau); 4 Themes + 3 Schriftgrößen; `data-offline="1"`-Marker + XSS-Escape + Determinismus-Garantie |
| `modules/recipes_healthy_ext.py` (NEU) | Healthy-Kitchen-Layer: 3 Kategorien mit strikten Tag-Regeln, 2-stufiges Ranking (Pre-Score → Nutrition-Pass auf 400 Kandidaten, 0,8 s statt 3 s), Kalorien-Limit/Protein-Ziel/Protein-Anteil-Vorzug; `estimate_nutrition` Referenzformel (kcal/Protein je 100 g + Gramm-Hints in Namen) IMMER mit `estimated: True` + „Geschaetzt"-Marker; `healthy_cook_guide` mit SVG-Piktogramm je Schritt + Timer-Balken; Mixin-Attach auf RecipesEngine |
| `modules/health_coach_senior_ext.py` (NEU) | 4 gelenkschonende Low-Impact-Routinen 50+ (Mobilisation 8 / Kräftigung 9 / Gleichgewicht 7 mit Stütze / Dehnung 7 Schritte) mit Pause-/Tempo-Schritten, Sitz-/Steh-Wechseln, Voice-Parität und konstantem Sicherheits-Hinweis ohne Heilversprechen (`medical_claims: False`); Mixin-Attach auf HealthCoachService |
| `core/fast_router.py` (erweitert) | 7 neue Intents: healthy_meals/sweets/goal (kcal- + Protein-Extraktion + %-Anteil), senior50_routine (Slug-Ableitung), step_next/step_prev (ue/ü-tolerant), exercise_pause; de/en/ar; Anti-Falsch-Positiv unverändert |
| `ui/server.py` (erweitert) | 8 Routen: healthy/categories+recipes, recipes/nutrition+cook_guide, health/senior50(+start+safety), /api/svg (13-Kind-Dispatch, validiert 400, 503-Degradation; Mushaf-Scaffold SETUP-GATED 403 + gesprochene afasy.gate_off) |
| `modules/i18n.py` (erweitert) | 13 neue Keys (Kategorien, kcal-/Protein-Ziele, estimated-Note, senior50-Titel/Safety/Steps/Pause, visuals-Titel/Offline-Note) — Core-7 direkt, 40-Sweep 520/520 |
| Tests: `tests/test_phase14_visuals.py` (112) | SVG-Kinds deterministisch+themes+RTL+XSS+Validation, Healthy-Kitchen-Ranking/Filter/Estimated-Honesty/Cook-Guide, 4×50+-Routinen + Safety + Voice, Router-Matrix + Latenz, 8 UI-Routen inkl. Gate 403, 40-Sprachen, DB-Schutz + Offline-Contract je Grafik |

**Gate-Check 14: alle Kriterien erfüllt** (deterministische SVGs ohne Netz/Assets, systemweite Integration der betroffenen Module, Gesunde Küche mit kcal/Protein-Zielen und ehrlicher Schätzwert-Kennzeichnung, 50+-Routinen sachlich ohne Heilversprechen, Sprachbefehle, UI-Routen, 40 Sprachen, DB-Schutz). Prod-DB-Postcheck: liveflow ok/0, recipes ok, sacred ok/0 — 0 Leaks.

**Verbindliche Hinweise:** Kein Heilversprechen in Bewegungsroutinen; ab Gelenkbelastung/50+ sachliche, schonende Führung mit Pausen und Hinweis auf eigenes Tempo/ärztliche Abklärung.

**Systemprüfung (Zwischenstand vom 07.12., 16:32):** Vollständiger Sicherheits-Sweep nach Nutzerhinweis (Malware-Verdacht) — Fake-Task `XblGameCachesTask` weiterhin NICHT vorhanden, `onedrive-sync.ps1` gelöscht, keine Hidden-PowerShell-Auto-Starts, alle laufenden Prozesse sind legitime MCP-Helper der aktiven Session (loopback-only), DBs `quick_check ok`. Kein Befund.
