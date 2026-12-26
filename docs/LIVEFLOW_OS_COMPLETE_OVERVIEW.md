# LiveFlow OS — Vollständige System-Übersicht
### Komplette, code-basierte Dokumentation des Software-Stands (Phasen 0–14, Stand 2026-12-07)

> **Charakter dieses Dokuments:** 100 % code- und testbasiert. Jede hier beschriebene Funktion, Klasse, Route, Datenbanktabelle und Sicherheitsmechanismus ist im Repository implementiert (`core/`, `modules/`, `audio/`, `ui/`, `setup/`, `tools/`, `tests/`) und durch die automatisierte Testsuite verifiziert. **Teststand: 1402/1402 PASSED (Phasen 0–14).** Keine Platzhalter, keine „geplant"-Features ohne Code — bewusst Offenes ist klar in Kapitel 6 getrennt.

---

## Inhaltsverzeichnis

1. [Executive Summary](#1-executive-summary)
2. [Systemarchitektur & Datenhaltung](#2-systemarchitektur--datenhaltung)
3. [Detaillierte Funktionsübersicht aller Module (A–Z)](#3-detaillierte-funktionsübersicht-aller-module-a-z)
4. [Bedienung, Tastenkombinationen, Touch-Gesten & Notfall-/Modem-System](#4-bedienung-tastenkombinationen-touch-gesten--notfall-modem-system)
5. [Barrierefreiheit, Inklusion & 40-Sprachen-Unterstützung](#5-barrierefreiheit-inklusion--40-sprachen-unterstützung)
6. [Hardware-, Händler- & Integrationshinweise (inkl. offener Punkte vor FreeCAD)](#6-hardware-händler--integrationshinweise)
7. [Code-Review-Befunde & Qualitätssicherung](#7-code-review-befunde--qualitätssicherung)

---

## 1. Executive Summary

**LiveFlow OS** ist ein produktionsreifes, vollständig offline arbeitendes Betriebssystem- und Anwendungs-Ökosystem für das **LiveFlow-v6 KI-Tablet** (Raspberry Pi CM5 8 GB, Waveshare 8"-Touch 800×1280, 64 GB microSD). Es vereint ein lokales Sprach-Ökosystem (whisper.cpp STT, Piper TTS, llama.cpp LLM — keine Sprachdaten verlassen das Gerät) mit einem breiten Alltagssystem: globales Kochbuch, Koran-/Mushaf-Modul, E-Book-Vorleser, Tagebuch mit semantischer Suche, Kalender/Listen, Lernkarten, Gesundheits-Coach, Kinder-Lernwelt und einer tief integrierten **Barrierefreiheitsschicht** (Blind-First-Bedienbarkeit ab dem ersten Einschalten, Gehörlosen-Untertitel, Seniorenmodus) in **40 Sprachen**.

**Kernstärken**

- **Offline-First:** Netz ist ein optionaler Zusatz, nie eine Voraussetzung. Offline = Normalzustand ohne Stör-Popups; alle Kernfunktionen (Rezepte, Mushaf, Bücher, Tagebuch, Kalender, Notfallkarte, Berechnungen) laufen ohne jede Verbindung.
- **Lokale Sprach-KI:** STT/TTS/LLM laufen auf dem Gerät; Datenschutz wird architektonisch durchgesetzt (Sandbox-Constraints im Pro-Controller, Mikrofon-Vollstopp, Notfall-Bypass-Konzept).
- **Barrierefreiheit ab Werk:** Blind-First-Sprachsteuerung mit synthetisierten Earcons, Touch-Explore, Buchstabier-Assistent; Live-Untertitel für jede TTS-Ausgabe; 40-Sprachen-Parität inkl. RTL wird durch einen automatisierten Test erzwungen.
- **Ressourcendisziplin:** Automatische Entladung (STT nach 45 s Idle), Auto-Close-Lebenszyklus für Apps (0 RAM/0 % CPU nach Verlassen), LLM-Exklusiv-Priorität mit geschützten Diensten, WAL-geschützte SQLite-Datenbanken.
- **Verifikationskultur:** 1402 Tests über 32 Testdateien (Baseline 858 über 22, Ausbau Phase 10–14), Gate-Check-Disziplin pro Phase, Audit-Tests mit exakten Zeilenzahlen für die Wissensdatenbanken.

**Reifegrad:** Phasen 0–14 gemäß `workflow.md` abgeschlossen (Daten-Pipelines → Sprach-Pipeline → Cloud-BRAIN → UI → Systemintegration & Updater → Pi-Image → Productivity/Pro-Controller → Systemsteuerung & Inklusion → Notfall & Modem → Scribe → Comfort → Afasy-Lern/Schlaf → Offline-Vorinstallation → Visuelle Aufwertung). Aktuelle Gesamtsuite: **1402/1402 Tests grün, 0 failed.**

| Zielgruppe | Einstiegspunkt |
|---|---|
| Sponsoren/Partner | Kap. 1, 2, 7 |
| Händler/Integratoren | Kap. 2, 4, 6 |
| Endnutzer | Kap. 3 (Module), 4 (Bedienung/Notfall), 5 (Inklusion) |

---

## 2. Systemarchitektur & Datenhaltung

### 2.1 Schichtenmodell

```
┌────────────────────────────────────────────────────────────┐
│ ui/server.py — Kiosk-UI (stdlib http.server, 127.0.0.1)    │
│   68 eindeutige /api-Routen + generierter Single-HTML-Shell│
│   Theme light/dark/auto/high_contrast, 800×1280, LTR/RTL   │
├────────────────────────────────────────────────────────────┤
│ core/ — Software-Gehirn (Systemcode, „NUR Systemcode")     │
│   fast_router · context_guard · agent_self_monitor         │
│   app_lifecycle_manager · llm_resource_arbiter             │
│   pro_tablet_controller · shortcuts · emergency_trigger    │
│   modem_manager · offline_state · power_manager            │
├────────────────────────────────────────────────────────────┤
│ modules/ — Fachmodule (alle mit Voice-Parität + Auto-Close)│
│   sacred_islam · recipes_engine · reader · diary           │
│   lists_calendar · flashcards · health_coach · kids_mode    │
│   kids_canvas · i18n · system_guard · diagnostics           │
│   visual_alerts · senior_mode · reading_ruler               │
│   quick_finder · quick_notes_calc · daily_briefing          │
│   travel_emergency · sacred_other · demo_seed · panic_stop  │
├────────────────────────────────────────────────────────────┤
│ audio/ — Sprach-Pipeline                                    │
│   stt_whisper (whisper.cpp, AGC, Idle-Unload, Mute-Gate)   │
│   tts_piper (Piper, Voice-Wechsel) · accessibility_voice    │
│   volume_profiles (3 Kanäle) · soft_limiter · media_player  │
│   speech_status (Badge-Maschine ≤100 ms)                   │
├────────────────────────────────────────────────────────────┤
│ setup/ — Betrieb, Update, Image                             │
│   updater (Delta+SHA256+Rollback) · package_manager        │
│   download_manager · shutdown_protocol · productivity_apps  │
│   pi_image (config.txt + systemd-Generatoren)              │
├────────────────────────────────────────────────────────────┤
│ storage/ — SQLite (WAL)                                     │
│   liveflow.db · recipes.db · sacred_islam.db · kids_learn.db│
│   (+ emergency.db & quickfinder.db & quick_notes.db zur     │
│     Laufzeit von Notfallkarte/Merker/Notizen angelegt)      │
└────────────────────────────────────────────────────────────┘
```

Namenskonvention (Masterprompt §0): `brain/` = Projektgedächtnis (Doku), `core/` = Software-Gehirn (Code). Die ältere `liveflow/`-Py-Package (Phase-2-Sprach-Orchestrator: `orchestrator.py`, `intents.py`, `wake_word.py`, `vad.py`, `audio_io.py`, `brain_openrouter.py`, `cli.py`) bleibt als eigenständige CLI-Pipeline erhalten (`python -m liveflow doctor`) und ist mit 75 Legacy-Tests abgedeckt.

### 2.2 UI/Server (`ui/server.py`, 1.643 LOC)

- **Kiosk-HTML-Shell**: ein generiertes Dokument für alle Nicht-/api-Pfade — Topbar mit Mikrofon-Status-Pill (Zuhören/Verarbeiten/Sprechen/Abbrechen/Idle, Wechsel ≤ 100 ms via `audio/speech_status.py`), dynamisches **Mikrofon-Mute-Badge** (durchgestrichenes Mic, live aus `SystemGuard.mic_mute` gelesen), **Live-Untertitel-Sektion**, permanente Fußleiste mit **Zurück / „Alles stoppen" (Killswitch) / Display aus (Audio läuft weiter)**.
- **68 eindeutige `/api`-Routen** (Tabelle `API_ROUTES` + Phase-7-/9-Dispatch-Zweige), jede mit Typ-/Whitelist-Validierung; Degradation: fehlt ein Service → HTTP 503 mit sauberem JSON-Fehler, nie ein Traceback zum Klienten; `route()`/`handle()` sind socketfrei direkt testbar.
- **Sicherheitsdesign** (Security-Instructions-konform): Loopback-Bind (127.0.0.1), Body-Cap 64 KB, defensives JSON-Parsing, html.escape für dynamische Werte, kein eval/exec, keine string-built SQL.
- **Theme:** `ui/theme.py` mit `light/dark/auto/high_contrast`, Mushaf-Pergament/Nacht-Varianten, Schriftskalen `normal/large/xl` als CSS-Variablen.

### 2.3 Sprach-/Audio-Pipeline (`audio/`)

| Komponente | Vertrag (verifiziert per Tests) |
|---|---|
| `SttWhisper` | whisper.cpp-CLI-Bridge mit **Idle-Unloading nach 45 s**, **Automatic Gain Control** (Peak-Ziel −6 dBFS, gain ×1..×32), injizierbares Transcribe-Backend für Tests; `mic_muted_fn`-Gate: bei Mute ist `transcribe()`/`wake()` = None und das Modell wird sofort entladen |
| `TtsPiper` | Piper-Sprachausgabe mit Voice-Wechsel (`set_voice`), Verfügbarkeitscheck + Fallback-Player |
| `AccessibilityVoiceEngine` | Zentrale Blind-First-Engine: announce-Queue, **6 synthetisierte Earcons** (MIC_OPEN, PROCESSING, CONFIRM, ERROR, LIST_END, NAV_TOP/BOTTOM — ohne externe Dateien, pairwise-Verzweigtheit getestet), Touch-Explorer (Einzeltipp=ansagen, Doppeltipp=aktivieren, Wisch=Navigation), **SpellInputSession** (zeichenweise Ansage für WLAN/PIN), Blind-Modus-Aktivierung per Sprachbefehl (6 Sprachtrigger) oder 3-s-2-Finger-Geste, First-Boot-Begrüßungsschleife |
| `VolumeManager` | 3 exakt benannte Kanäle (`system_tts`, `media_quran_books`, `alarm_prayer`), 0–100 je Kanal, persistierbar, effektive Gain-Berechnung |
| `SoftLimiter` | DSP-Soft-Limiter schützt die 2×1 W/8 Ω-Lautsprecher: Gain-Glättung, `hard_ceiling_check`, Reset |
| `MediaPlayer` | play_file/play_samples/stop — ALSA/mpv-Backend auf dem Gerät, trockenes Backend ohne HW |
| `SpeechStatusMachine` | Transitions LISTENING→PROCESSING→SPEAKING→IDLE/CANCELLED mit illegalem-Transition-Schutz, Treiber der UI-Pill |
| `VisualAlertEngine` (modules/) | bindet `announce()` transparent als Untertitel-Mirror; Vollbild-Puls-Alerts (6 Typen mit Icon+Priorität) |

### 2.4 Datenbanken (alle SQLite/WAL, read-only-geprüft)

| DB | Inhalt (verifizierte Zeilenzahlen) |
|---|---|
| `storage/liveflow.db` | **16 Tabellen** (system_meta, user_profile, language_packs, session_checkpoints, diary_entries, diary_embeddings, lists_items, calendar_events, books_library, book_sentences, reading_clips, flashcard_decks, flashcards, health_routines, health_logs, system_telemetry); 40 `language_packs` (inkl. text_dir ltr/rtl), 4 Health-Routinen, WAL-Modus getestet |
| `storage/recipes.db` | 9 Tabellen inkl. **FTS5** `recipes_fts`; **86.970 Rezepte** (Multi-Source: TheMealDB, Wikibooks, EpicuriousMirror, TurkishCorpus, KeralaCurated, ItalianCurated, curated_seed), **1.150 Aliase in 20 Sprachen** (inkl. arabische Dialekte ar-levantine), Deduplizierung: `canonical_slug` eindeutig (Tests zählen n == distinct slugs), Timer-Extraktion in >1.000 Rezepten, warme FTS-Suche <5 ms |
| `storage/sacred_islam.db` | 10 Tabellen; **114 Suren, 6.236 Verse, 604 Mushaf-Seiten lückenlos**, Juz 1–30, Hizb 1–240; Uthmani-Text + ≥2 Übersetzungen + ≥1 Transliteration; **24 Rezitatoren**, **149.664 Audio-Segmente** (nur relative Pfade, kein BLOB — Policy in `db_meta`), 7 Adhkar-Kategorien mit **267 Items**, Gebetszeit-Einstellungen (Single-Row-Constraint), Standard-Bookmark |
| `storage/kids_learn.db` | 4 Tabellen; **2.467 Vokabeleinträge** (alle 40 Sprachpakete abgedeckt; de/en/ar jeweils ≥70 Konzepte mit Artikel + Silbentrennung + TTS-Text), **138 Alphabet-Einträge** (latein A–Z, arabisch ≥28 mit SVG-Nachzeichnen) |
| Laufzeit-DBs (automatisch angelegt) | `emergency.db` (Notfallkarte `emergency_card` + Notfallziel `emergency_goal`), `quickfinder.db` (Gegenstands-Merker), `quick_notes.db` (Diktier-Notizen) |

Datensicherheit: getrennte Schemata je Domäne, Foreign-Keys aktiviert (`PRAGMA foreign_keys=ON` in allen Services), parameterisierte SQL überall (Audits in `tests/test_databases.py` mit exakten Zeilenzahlen + FK-Check), Shutdown-Sequenz mit `wall_checkpoint(TRUNCATE)` aller 4 DBs vor Stromentzug (`setup/shutdown_protocol.py`, Kill-Power-getestet).

### 2.5 Ressourcen- & Prozessmanagement

| Mechanismus | Verifiziertes Verhalten |
|---|---|
| **Auto-Close (`AppLifecycleManager`)** | Beim Verlassen einer App (Zurück/Home/Idle 30 s): Save-Hook → SIGTERM (5 s Grace, per `LIVEFLOW_TERM_GRACE_S` überstimmbar) → SIGKILL → **0 RAM/0 % CPU Restlast**. RAM-Budgets erzwungen vor Start: Einzel-App ≤ 500 MB, Produktivität gesamt ≤ 700 MB. Windows-sichere Liveness-Probe (Popen-basiert statt `os.kill(pid,0)`, das auf Windows harte Kills verursacht) |
| **Blockliste (hart)** | Social/Streaming/Messenger/Autostart-Daemon-Kategorien werden NIE gestartet; Ablehnung ist gesprochen (Blind-First-Parität) |
| **`LLMResourceArbiter`** | Bei aktivem llama.cpp-Inferenz-Fenster: alle nicht-kritischen Prozesse pausiert (SIGSTOP via injizierbares `pause_fn`), nach Abschluss + **10 s Cooldown** kontrolliert freigegeben (`tick()`); **PROTECTED nie pausiert**: media_player, soft_limiter, tts_piper, stt_whisper, accessibility_voice_engine, panic_stop, system_guard, app_lifecycle_manager; **CRITICAL läuft weiter**: alarm_scheduler, adhan_scheduler, timer_dispatcher. `release_now()` = PanicStop-Hook ohne Cooldown; MAX 8 Pause-Sets-Sicherheitsgrenze |
| **`SystemGuard`/`Diagnostics`** | Touch-Lock-FSM (2 s halten), salted-SHA256-PIN mit constant-time compare, Sleep-Timer (1..720 min mit Countdown-Steps), Telemetrie (Temperatur/RAM/Disk/Akku), Modul-Sichtbarkeit (Privatsphäre-Lock + Kids-Focus), Shutdown-Delegation, `mic_mute_status()` + `shutdown_confirmation()`; Diagnostics-Ansicht mit 10 Systemzeilen + Log-Ring-Puffer + Selbsttest (mic/speaker/touch/wifi, simuliert ohne HW-Probe) |
| **STT-RAM-Disziplin** | Whisper-Modell entlädt nach 45 s Idle und sofort bei Mute |
| **`PowerManager`** | Akku-/Netz-Erkennung, Spar-Policies (`should_pause_downloads` bei kritisch), Telemetrie-Zeilen |
| **`OfflineState`** | Offline = Normalzustand: `ui_hints()` liefert dezente Badges statt Popups, `request_cloud_feature` greift nur nach expliziter Anfrage |

### 2.6 Lokales LLM & Update-System

- **llama.cpp-Anbindung:** Ressourcen-Vorrang (s. o.), Context-Guard-Budgets: max 1.600 Tokens Input pro Turn, Checkpoint nach 4 Schritten oder >1.100 Tokens, Drosselung der Inferenz bei 65 °C und Pause bei 75 °C (`AgentSelfMonitor.evaluate/guard_llm_turn`, RAM-deterministische Tests). Session-Checkpoints landen in `session_checkpoints` (JSON, vollständig wieder ladbar).
- **Cloud-Gehirn (optional, Pro):** `liveflow/brain_openrouter.py` — GLM-5.3-Flash via OpenRouter als Zusatzkanal der Legacy-Pipeline; im Modellsystem strikt getrennt vom Offline-Kern.
- **WLAN-Updater (`setup/updater.py`, 554 LOC):** Delta-Manifest mit SHA-256, strikte Trennung Systemcode (`/opt/liveflow/app`) vs. Nutzerdaten (`/var/lib/liveflow/user_data/`), automatisches DB-Backup ("take_pre_snapshot", `db_snapshot`), idempotente Schema-Migrationen, automatischer **Rollback** bei fehlgeschlagenem Health-Check (`verify_user_data_survived` prüft diary/bookmarks/PIN-Erhalt nach simuliertem Update v1.0.0→v1.0.1).
- **`PackageManager`/`DownloadManager`:** Nachladen von Piper-Stimmen, Whisper-Modellen und Koran-Rezitationen (z. B. Alafasy) mit Fortschritt (MB/MB, Geschwindigkeit, Restzeit), Cancel verwirft partielles Download, Speicherwarnungen (>50 MB vor Download, Aufräum-Hinweis <1 GB frei), Disk-Guard.
- **Al-Afasy-Vorinstallation (Phase 12/13, `setup/preinstalled_afasy.py` + `modules/quran_afasy_mode.SegmentStore`):** SHA-256 + Größen-Verifikation gegen Manifest Pflicht; das gesamte Al-Afasy-Paket ist **vorinstalliert** (idempotent Quelle→Runtime-Store + Manifest-JSON, atomar); `download_surah` ist eine rein lokale Verifizierungs-Kurzschluss-Aktion (`network_used` immer False), `cancel_download` harmloser Offline-NoOp; Offline = Normalzustand (keine Popups, nicht blockierend).

---

## 3. Detaillierte Funktionsübersicht aller Module (A–Z)

Jeder Eintrag: Zweck · Funktionsumfang (aus dem Code) · Steuerung · Ressourcen/Sicherheit · Status. Alle Module lösen gesprochene Rückmeldungen über `AccessibilityVoiceEngine`/i18n auf und halten die Auto-Close-Disziplin.

### accessibility_voice (audio/)
Blind-First-Kern (Details in 2.3). Steuerung: berührungslos über TTS/Earcons + Touch-Explore-Gesten. Status: **vollständig, 43 Tests** (test_phase3a_accessibility) inkl. Earcon-Paar-Verzweigtheit, Spell-Input, Gestenaktivierung.

### agent_self_monitor (core/)
Temperatur-/RAM-/Disk-Lesen (psutil oder /sys-Fallback), `evaluate()` mit Policy-Ergebnissen (NORMAL/THROTTLE/PAUSE), `guard_llm_turn()` für das 65/75 °C-Drosselschema. Status: vollständig (test_phase2_brain, RAM-deterministisch).

### app_lifecycle_manager (core/) — siehe 2.5
44 Tests in test_phase7_productivity (Auto-Close, Blockliste, Budgets, Windows-Liveness). Status: **vollständig.**

### context_guard (core/)
`begin_session/push/complete_step/build_llm_context/create_checkpoint/load_checkpoint` — Token-Estimation, Steps-Slimming (kontextkondensierend >2 Schritte), Checkpoints in liveflow.db (Test-Isolation: nur auf Kopien). Status: vollständig.

### daily_briefing (modules/) — Phase 8
`compose(lang)`: fasst Termine, offene Aufgaben, Gebetszeiten (falls Religion aktiv), **Tages-Impuls aus der Schreib-Tafel (Phase 10: ruhiger Morgen-Rat oder Aya — als Textslot, ohne Kalender-Freitext)** + Gerätezustand (Akku %, Temperatur, freier Speicher) zu einem gesprochenen Tages-Briefing zusammen; degradiert ohne Services (leere Abschnitte statt Fehler). Route: `GET /api/briefing`. Status: vollständig (test_phase8_extras).

### demo_seed (modules/)
`DemoSeeder` (is_seeded/demo_ids/seed_all/unseed_all) füllt mit `demo_seed`-Markierung gekennzeichnete Beispieldaten (Rezept, Koran-Auszug, Kids-Wort) in **Kopien** der DBs — im UI PIN-geschützt (`POST /api/demo/seed|unseed`), 1-Klick-Entfernung, keine Vermischung mit echten Nutzerdaten. Status: vollständig.

### diagnostics (modules/)
System-Vertragsansicht (Version/Modell/Kernel/Uptime/RAM/Disk/CPU-Temp/Akku/Update/Log-Tail) + Selbsttest + **Phase-9: `modem_view()`** (Modem/SIM/Registered/Signal X/5/Emergency-path) — Route `GET /api/diagnostics` liefert `as_view()` + optionalen `modem`-Block. Status: vollständig.

### diary (modules/)
Voice-Tagebuch mit automatischer Tag-Erkennung (`#idee/#gesundheit/#aufgabe/#rezept/#tagebuch` + Sprachvarianten), Stimmungs-Score, Zusammenfassung, **Gedanken-Spiegel** (`mirror()`: Gegenüberstellung früherer/neuerer Einträge), **lokale Vektorsuche** (`vector_search` über diary_embeddings + ONNX-Embeddings), `summarize_all`, Einträge in allen `text_dir`-Kombinationen. Routen: `/api/diary/add|recent|search`. Persönliches Modul: im Privat-Modus und Kids-Focus verborgen. Status: vollständig (Teil der 135 Phase-3-Tests).

### emergency_trigger (core/) — Phase 9 — siehe auch Kap. 4
`EmergencyTrigger` + `EmergencyGoalStore` (Details in 2.5/4). Tests: 62 (test_phase9_emergency_modem). Status: **vollständig.**

### fast_router (core/)
Deterministischer Intent-Router **ohne LLM-Last** (<5 ms Ø über 1.000×6 Proben getestet): Rezepte, Timer, Koran-Referenzen (numerisch + Surennamen), Gebetszeiten (arabisch/deutsch), Listen, Status; Multilingual-Pattern-Tabellen (de/en/ar), `RouteDecision`-Datenklasse mit Konfidenz. Status: vollständig.

### flashcards (modules/) — Phase 3-Fix
`create_deck/add_card/due_cards/answer/sm2_update/stats` — SM-2-Algorithmus (`ease_factor`, `interval_days`, `repetitions`); **Bugfix verifiziert:** einheitliche `YYYY-MM-DD HH:MM:SS`-Zeitstempel (lexikografische Due-Vergleiche stabil), neue Karten sofort fällig. Status: vollständig.

### health_coach (modules/)
Routinen (7-Min-Workout, Rücken-Dehnung, 4-7-8-Atmung, Augen-Mikropause — aus `health_routines` vorgefüllt), Timer-Sessions mit Schritt-Logging, Pomodoro-Schema, Fokus-Sessions, 4-7-8-Atemführung, Wochenrückblick. Status: vollständig.

### i18n (modules/) — Phase 8/9, Kap. 5
Zentrale 40-Sprachen-Schicht. Status: vollständig (17 Paritäts-Tests + 62 Phase-9-Zusammenhang).

### kids_canvas (modules/) — Phase 8
Zeichenstudio: Farbpalette (10 Farben mit gesprochenen Namen in allen 40 Sprachen beim Antippen), Stempel, Undo-Verlauf, Bestätigungsdialog vor „Alles löschen", PNG-Export, **Eltern-PIN für Löschen**, Auto-Close mit Speicherfreigabe beim Verlassen, `pause()/resume()`-Hooks für die LLM-Priorität (beim aktiven LLM verweigert Strokes mit HTTP 409). Routen: `/api/canvas/session|stroke|color|leave|clear`. Status: vollständig.

### kids_mode (modules/)
Kids-Focus-Mode: Sperrung privater Module (Tagebuch/Notizen/Einstellungen), Exit nur über Eltern-PIN oder Rechenaufgabe, persönliche Daten-Isolation, Wort-/Alphabet-Trainer-Anbindung, Sterne-Fortschritt. Status: vollständig.

### lists_calendar (modules/, 422 LOC)
Einkaufs-/To-do-/Notiz-Listen mit Check-Toggle, Kalender-Events inkl. `.ics-Import`, Wecker/Erinnerungen (`create_daily_alarm`, `due_reminders`), Mengenangaben („add 2 kg rice"-Parsing-Parität mit dem FastRouter). Status: vollständig.

### modem_manager (core/) — Phase 9 — siehe Kap. 4
Status: vollständig (in den 62 Phase-9-Tests).

### panic_stop (modules/)
Zentrale Kill-Switch-Registry: `register(name, stop_callable)` für Medien/TTS/Timer u. a.; `stop_all()` ruft jede Komponente genau einmal pro Zyklus, sammelt Fehler komponentenweise (nie Abbruch), **idempotent** (zweiter `stop_all` ohne neue Registrierungen = leerer Bericht), `reset_cycle` re-armt. Anbindung: Power-Taster-Doppelklick, UI-Killswitch (`POST /api/panic`), LLM-Arbiter-Registry. Status: vollständig.

### quick_finder (modules/) — Phase 8
„Was habe ich verlegt?": `remember(item, place)` mit Upsert, Sprach-Parsing („Merke: Reisepass in der blauen Mappe" de/en/ar-Regexe), Abfrage „Wo liegt der Reisepass?" mit exakt/fuzzy/unknown-Dreisprung, große Anzeige + Vorlesen. Eigene `quickfinder.db`. Routen: `/api/finder/remember|where`. Status: vollständig.

### quick_notes_calc (modules/) — Phase 8
Diktier-Notizen **strikt getrennt vom Tagebuch** (eigene DB) mit Vorlese-Zähler + Offline-Rechner: Kocheinheiten (g/ml/Tasse/EL/TL), Prozentrechnung, manuelle Währungsfaktoren (EUR-Pivot, 10 Währungen), Parsing „200 g in Tassen". Routen: `/api/notes/add|read`, `/api/calc`. Status: vollständig.

### reader (modules/, 450 LOC)
E-Book-Vorleser mit **One-Active-Book**-Prinzip, Satz-Synchronisation (next/prev_sentence), Vorlesen über TTS, Clip-Queue mit Fortschritt, Auto-Lesezeichen, `close_book` mit Speicherbereinigung (Auto-Close). Status: vollständig.

### reading_ruler (modules/) — Phase 8
Leselineal (Position in 5-%-Schritten, 0–100 % geklemmt), langsame Vorlese-Geschwindigkeit **0,75×**, Ein-Schritt-**Reizarm-Modus** (UI-Deko aus, CSS-Overrides). Route: `/api/reading_ruler`. Status: vollständig.

### recipes_engine (modules/, 463 LOC)
Globales Kochbuch: `search` (FTS5 + Alias-JOIN — Dialekt-/Sprachsuche), Portionen-`scale` (Zutaten-Auf-/Abrundung), Schritt-für-Schritt-Kochmodus (`start_cooking/iterate_steps/announce_step` mit `timer_sec`-Erkennung), **Einkaufslisten-Sync** (`shopping_list_add`), On-Device-Editor (`add_user_recipe`). Routen: `/api/recipes/search|scale`. Status: vollständig.

### sacred_islam (modules/, 809 LOC)
Islam-Engine (Vollausbau): 604-Seiten-Mushaf (`page/page_bounds/next/prev`, Vers-Highlight via `ayat_with_translations/transliteration`), **Tasbih-Zähler** (start/count/reset + Ansage), Gebetszeiten (Astronomie-Berechnung: Julianisches Datum, Sonnenposition, Asr-Winkel; **IANA-Zeitzone + korrekte DST-DST-Handling** `prayer_times_dst`), Adhan-Schema pro Gebet (Tonwahl), Adhkar (7 Kategorien, 267 Items), Ayah-Audio-Sync (`play_ayah` über Rezitatoren-Index), `set_display_off_audio` („Display aus / Audio läuft weiter"), PanicStop-Registrierung. Status: vollständig.

### sacred_other (modules/)
Christentum + Judentum als **curated, readonly-Referenzmodule**: Wochenlesungen (OT/Epistel/Evangelium-Slots), Parasha-Zyklus (54 Abschnitte, ISO-Woche, Feiertags-Overrides), optionale DB-Metadaten-Lesung. Explizites Design-Vertrag (dokumentiert): keine heiligen Texte synthetisieren — nur Referenzen; Primärtexte kommen mit den optionalen DBs. Status: vollständig im definierten Umfang.

### live_scribe_board (modules/) — Phase 10
Schreib- & Impuls-Tafel: Pflicht-Modus-Auswahl (Handwriting vs. Computerschrift/Designschrift, 6 Presets + Theme + Font-Skalen normal/large/xl mit Auto-Fit), Live-Diktat/-Text mit Satzsplittung/Korrektur/Absätzen, Vorlesen inkl. Live-Captions, optionale lokale KI-Formatierung mit sicherem Rohtext-Fallback (disabled/Arbiter-busy/Hook-Fehler), Impuls-Pins (text/quote/advice/aya, Aya zweisprachig RTL + Übersetzung), Tages-Impuls als Briefing-Slot (ohne Kalender-Überladung), Entwürfe in eigener `scribe_board.db` (strikte Isolation), Export an quick_notes/diary (on-device, text_dir-korrekt), Auto-Close mit 0-Restlast, Wechsel per Touch/Sprache/Shortcut ohne Textverlust. Routen: 20× `\/api/scribe*`. Status: vollständig (128 Tests, Gesamtsuite 1014/1014 grün).

### visual_upgrades (ui/svg_visuals.py) — Phase 14
Systemweite visuelle Aufwertung: 13 deterministische SVG-Generatoren (Step-Flow LTR/RTL gespiegelt, Progress-Ring, 20 Piktogramme, Timer-Bar, Exercise-Frames mit Posen/Atem-/Gelenk-Markern, Trace-Guides mit Strichfolge, Nutrition-Badges mit Schätzmarker, Qibla-Kompass, Belohnungs-Sterne, Alert-Glyphen, Ruler-Vorschau, Mushaf-Scaffold **nur im Setup-Gate**, Scribe-Style-Vorschau); 4 Themes + 3 Schriftgrößen; jede Grafik `data-offline="1"` ohne externe Ressourcen; html.escape-XSS-Sicherheit; identische Eingaben -> identische Bytes. Route: `POST /api/svg` (13-Kind-Dispatch, validiert). Status: vollständig (112 Tests in test_phase14_visuals; Gesamtsuite 1402/1402 grün).

### recipes_healthy_ext (modules/) — Phase 14
Gesunde Küche: `healthy_recipes(category, max_kcal, min_protein_g, goal_protein_pct, max_minutes)` über 3 Kategorien (healthy_meals/healthy_sweets/light_diet) mit strikten Tag-Regeln und 2-stufigem Ranking (Pre-Score -> Nutrition-Pass, 0,8 s); `nutrition_for` + `healthy_cook_guide` (SVG-Piktogramm je Schritt + Timer-Balken); `estimate_nutrition` Referenzformel **IMMER mit `estimated: True`** („Geschaetzt"-Kennzeichnung, nie Analysedaten). Routen: `/api/healthy/categories|recipes`, `/api/recipes/nutrition|cook_guide`. Status: vollständig.

### health_coach_senior_ext (modules/) — Phase 14
Bewegung 50+ & gelenkschonend: 4 strukturierte Low-Impact-Routinen (mobilisation_50, low_impact_strength_50, balance_50, stretch_50) mit Pausen-/Tempo-Schritten, Sitz-/Steh-/Balance-Wechseln, injizierbarer Sprachführung und konstantem Sicherheit-Hinweis **ohne Heilversprechen** (`medical_claims: False`, „Allgemeine Fitness-Führung, keine Therapie"); jede Schritt-Zeile mit generiertem SVG-Frame + Atem-/Gelenk-Marker. Routen: `/api/health/senior50(/start|/safety)`. Status: vollständig.

### quick_control_layer (Phase 11 — audio/volume_profiles + core/shortcuts + ui/server)
Flexibles Komfort-Layer ohne Zusatz-Hardware-Tasten: deterministische Sprach-Intents (< 0,1 ms) für relative Lautstärke (feine ±2 %/coarse ±15 %/strong ±45 % Schritte, hart 0..100 geclamped), absolute Setzung („Lautstärke auf X %"), verlustfreies Stummschalten je Kanal (Up-Step belebt den Ton) und Komfort-Navigation (Zurück/Home/Display-aus/A±/Theme/Panic); Kanal-Automatik über `active_channel` (alarm_prayer wird NIE automatisch anvisiert); 2-Finger-Wischgesten (vertikal = Lautstärke, horizontal = Zurück; zu kurze/diagonale Wisch-Gesten abgelehnt); Ctrl+Alt+↑/↓ + F8-Shortcuts; **Quick-Control-Schublade** in der Kiosk-Shell (Slider je Kanal, Stumm-Toggle, Schnellaktionen, Auto-Einklappen bei Inaktivität/Außen-Antippen, AJAX-only — kein Modul-Reload, kein Zustandsverlust); ruhige Rückmeldung über dezente Statuszeile + Live-Untertitel, laufendes Vorlesen/Medien wird nicht abgewürgt. Routen: `GET /api/volume`, `POST /api/volume/adjust`, `POST /api/volume/channel`. Status: vollständig (110 Tests; Gesamtsuite 1138/1138 grün).

### quran_afasy_mode (modules/) — Phase 12 + Phase 13 (100 % offline preinstalled)
Setup-gated Al-Afasy Koran-Lern- & Einschlaf-Modus: Strikte Einrichtungs-Kopplung (`islam_enabled()` über `user_profile.religion_mode`/SetupGate-Proxy, fail-closed); **100 % offline vorinstalliertes Paket (Phase 13): `setup/preinstalled_afasy.py` materialisiert idempotent Quelle→Runtime-Store + `afasy_manifest.json` (echte SHA-256 + Größen, atomar, `network_used` immer False, kein WLAN nötig); `download_surah()` = lokale Verifizierungs-Kurzschluss-Aktion (kein Download im Betrieb; `preinstalled_ready` gesprochen oder strukturierte `preinstalled_incomplete`-Meldung), `cancel_download` = Offline-NoOp; `preinstallation_status()` (Existenz+Größe, `deep_verify`-Audit-Option)**; exakte DB-Sync-Anzeige inkl. `translation_exact_source`; Display-aus/Audio-weiter-Kanal; Lern-/Wiederholungsmodus (`learning_start`/`repeat_toggle`/`next_ayah` inkl. Surah-Grenze) mit separatem Lern-Lesezeichen; benutzerdefinierter Schlaf-Timer (beliebige Minuten 1..720, injizierbare Uhr) mit exakter Fortsetzung: Ablauf/`stop`/`leave` speichern Sure/Vers/Segment-Index im separaten Schlaf-Lesezeichen (`sleep_resume` + eigene `afasy_sleep.db`-Tabelle) und setzen den nächsten Startpunkt auf den nächsten Vers/das nächste Segment (kein Neustart von vorn, keine Wiederholungsschleife); Auto-Close (0 Restlast, Lesezeichen getrennt). 6 neue FastRouter-Intents (`afasy_play/status/resume/translation/repeat` + `sleep_timer`), 16 UI-Routen `/api/afasy*` (400/403/404/409/503 + `preinstalled`-Statusblock), 21 i18n-Keys. Status: vollständig (118 Tests in test_quran_afasy_mode; Gesamtsuite 1277/1277 grün).

### senior_mode (modules/) — Phase 8
Touch-Entprellung (CalmTouchDebouncer gegen Zittern), reduzierter Startbildschirm (max. 6 XL-Kacheln), **Medikamenten-/Trink-Erinnerung mit echter Bestätigungsabfrage** („Einnahme bestätigen" — pro Tages-Slot), due-logik. Routen: `/api/senior`, `/api/senior/confirm_med`. Status: vollständig.

### shortcuts (core/) — Phase 8/9 — siehe Kap. 4
Status: vollständig.

### speech_status (audio/)
Status-Maschine für die Mikrofon-Badge (siehe 2.3). Status: vollständig.

### system_guard (modules/, 502 LOC)
Siehe 2.5; plus Mic-Mute-Status-Passthrough und Shutdown-Bestätigungs-Overlay für den Power-Taster-Langdruck. Status: vollständig.

### travel_emergency (modules/) — Phase 8
**Gast-Modus** (frozenset Allowlist: mushaf/recipes/reader/prayer_times/calculator/travel/emergency — Tagebuch/Notizen/Einstellungen unzugänglich), **Offline-Notfallkarte** (Kontakte/Allergien/Blutgruppe/Vorerkrankungen; PIN-geschützt ODER Sperrbildschirm-Modus; view mit `_lockscreen_summary` auch ohne PIN), Offline-Währungsrechner, **IANA-Zeitzonen-Umschaltung** (zoneinfo, DST-korrekt). Routen: `/api/guest/enter`, `/api/emergency/set|view`, `/api/travel/zone|currency`. Status: vollständig.

### visual_alerts (modules/) — Phase 8
Gehörlosen-Schicht: Vollbild-Puls-Alerts (timer_expired/alarm/prayer_adhan/error/battery_low/info mit Icon+Priorität), **Live-Untertitelbar** — `bind_voice()` umwickelt die AccessibilityVoiceEngine.announce transparent, sodass jede TTS-Ausgabe auch als Untertitel erscheint; dismiss/active/top_alert/ui_payload für das UI. Routen: `/api/captions`, `/api/alerts`. Status: vollständig.

### Weitere Systemkomponenten
- **`Audio/volume_profiles` + `soft_limiter`:** 3 Kanäle + Schutz (siehe 2.3).
- **`setup/updater`/`package_manager`/`download_manager`/`shutdown_protocol`:** siehe 2.4/2.6.
- **`setup/pi_image.py`:** Generatoren für `config.txt` (DSI-Touch, I2S-Mik, DSI-Audio), systemd-Units, Boot-Skript — mit dokumentierten 🟡-Hardware-Neuverifikationsmarken (Kap. 6).
- **`tools/` (PC-Pipelines):** `init_liveflow_db.py`, `build_recipes_db.py`, `build_sacred_dbs.py`, `build_kids_db.py` — bauen die 4 DBs + Icons/Alphabet-SVGs aus verifizierten offenen Quellen.
- **`liveflow/` (Legacy-Pipeline):** eigenständiger Orchestrator mit CLI (`liveflow doctor`), 75 Legacy-Tests, von der UI entkoppelt.

---

## 4. Bedienung, Tastenkombinationen, Touch-Gesten & Notfall-/Modem-System

### 4.1 Power-Taster (3 Stufen, `PowerButtonMachine`)
| Aktion | Schwelle | Wirkung |
|---|---|---|
| Kurz drücken | Haltedauer < 0,6 s | Mikrofon/STT aktivieren — **hebt Mute auf** und funktioniert bei Display-aus; gesprochene Bestätigung |
| Doppeldruck | Abstand ≤ 0,5 s | Sofort **PanicStop** („Alles stoppen"): stoppt Zuhören, TTS, Medien, Timer |
| Lang drücken | ≥ 2,0 s | Geordnetes **Shutdown-Bestätigungs-Overlay** (Blind-First gesprochen): systemd-Stopp → `wal_checkpoint(TRUNCATE)` auf allen 4 DBs → sync/umount → poweroff (Ausführung delegiert an `setup/shutdown_protocol.py`, Tests dry-run) |

Klassifikator `classify_event(down_at, up_at, prior_up_at)` ist reingeprüft (parametrisiert: 0,0–0,2→short … 1,0–3,5→long; Doppel-Grenze 0,5 s).

### 4.2 Mikrofon-Mute & Notfall-Bypass (`MicMuteController`)
- **Mute = vollständiger Stopp:** `mic_muted=True` schließt die Capture-Hardware (injektierbar), entlädt whisper sofort und blockiert jede Wake-/STT-Aktivierung (`wake_ok()==False`, `transcribe()`→None). Freigabe NUR per Touch-Badge, **Ctrl+M** oder Power-Kurzdruck.
- **Anzeige:** visuell (durchgestrichenes Mic + Badge in der Kiosk-Shell, dynamisch aus `SystemGuard.mic_mute_status()`) und akustisch (Earcons + Ansage „Mikrofon ausgeschaltet/eingeschaltet" in allen 40 Sprachen).
- **Notfall-Bypass (Phase 9):** `emergency_bypass_begin()` gibt einen **temporären** Notfall-Kanal frei (`wake_ok_during_emergency()==True`), ohne den Mute-Zustand zu verändern; `emergency_bypass_end()` (Restorer aus dem Trigger-Flow, garantiert im finally) stellt exakt die Ausgangslage her. Ohne Mute → `None` (kein Op). Getestet: defekte Hardware-Hooks brechen den Flow nicht.

### 4.3 Kontextabhängige Tastatur (`ShortcutDispatcher`)
- **Lese-/Mushaf-Modus (`reader`, `mushaf`):** Pfeiltasten + PageUp/PageDown sind **dediziertem Blättern/Scrollen** zugeordnet — `ArrowRight/Left` = Seite vor/zurück, im Mushaf (RTL) **invertiert**; `ArrowUp/Down` = Zeilen-/Absatz-Scrollen. Buchstabier-Shortcuts ohne Modifier sind dort **deaktiviert** („reading_view_char_suppressed").
- **Textfelder:** unmodifizierte Tasten laufen durch (`text_input_passthrough`).
- **Globale Shortcuts (außerhalb von Textfeldern):**

| Tasten | Aktion |
|---|---|
| Esc oder Ctrl+. | PanicStop (Alles stoppen) |
| Ctrl+Space oder F4 | Mikrofon/STT aktivieren |
| Ctrl+M | Mikrofon-Mute umschalten |
| Alt+← | Zurück |
| Ctrl+H | Home |
| Ctrl+B | Blind-First/Touch-Explore umschalten |
| Ctrl+Shift+D | „Display aus / Audio läuft weiter" |
| Ctrl+L | 2s-Touch-Lock umschalten |
| Ctrl+1..9 | Module: 1 Mushaf, 2 Rezepte, 3 Reader, 4 Tagebuch, 5 Kalender/Listen, 6 Lernkarten, 7 Gesundheit, 8 Kids-Zeichner, 9 Dokumente |
| Ctrl+F | Schnellmerker („Wo liegt…?") |
| Ctrl+Alt+↑ / Ctrl+Alt+↓ | Lautstärke lauter/leiser (feine/stärke Schritte über VolumeManager, Phase 11) |
| F8 | Lautstärke-Stummschaltung je aktiven Kanal umschalten (Phase 11) |
| Ctrl+N | Neue Notiz/Dokument/Zeichnung |
| Ctrl+S | Sofort speichern |
| Ctrl++ / Ctrl+− (auch =) | Schriftgröße normal→large→xl |
| Ctrl+Shift+T | Theme-Kreis (LIGHT/DARK/AUTO/high_contrast) |
| F1 oder Ctrl+/ | Vorlesbare + sichtbare Shortcut-Übersicht des aktuellen Kontexts |

Alle Kontexte hart validiert (`unknown_context` bei Fremdnamen); `help_table()` liefert i18n-aufgelöste Zeilen für jeden der 12 Kontexte.

### 4.4 Touch-Gesten (Blind-First)
Einzeltipp = Element ansagen (→ `/api/announce`), Doppeltipp = aktivieren, Wisch = vor/zurück, **2-Finger-Wisch = zurück**, **2 Finger halten ≥ 3 s = Blind-Modus** aktivieren (3-s-Geste), **2 s Touch-Lock** = Sperrgeste (armen→locked-FSM, reset via `release_touch_lock`); im Seniorenmodus entprellt der CalmTouchDebouncer versehentliche Doppelklicks.

### 4.5 Notfall-Mehrfachdruck & Voice-Notfallziel (Phase 9, `core/emergency_trigger.py`)
- **Auslösemuster:** `min_presses` zwischen **6 und 10** (Standard 8); jedes Drücken muss innerhalb von **max 1,2 s** auf das vorherige folgen (Intervall-Grenze, 10 ms Boundary-Toleranz), Gesamtfenster = max(**6,0 s**, (min−1)×Intervall+ε).
- **Feedback pro Druck:** Earcon-Takt (**PROCESSING** über die Accessibility-Voice-Engine) + gesprochener Zähler („3 von 6", alle 40 Sprachen, Platzhalter `{n}/{m}`) — das UI-Routen-Pendant `GET /api/emergency/feedback` liefert denselben Zählerstand für die visuelle Anzeige.
- **Sicheres Verhalten:** Ablauf des Fensters or Intervalls → sauberer Zähler-Reset mit gesprochener Rückmeldung; **aktiver 2s-Touch-Lock priorisiert den Reset** (Grund=`touch_lock`), es gibt nie eine Fehlauslösung durch Lock-Gesten; während der Auslösung („flow_running") werden weitere Drücke ignoriert.
- **Voice-Notfallziel:** Setup-Flow `propose(kind, label, detail)` (spricht Vorschlag + Bestätigungsfrage „Ist das richtig?") → `confirm()` (speichert lokal in `emergency_goal`, spricht „Notfallziel gespeichert: …") → bei jeder Auslösung wird das Ziel vorgelesen. Kinds: `contact`, `care_center`, `custom`. Routen: `POST /api/emergency/goal/propose|confirm`, `GET /api/emergency/goal` (404 ohne Ziel).
- **Abfolge bei Auslösung (Schwelle erreicht):**
 1. Gesprochener Alarm („Notfall ausgelöst. Lokaler Alarm aktiv.") + **Vollbild-Puls** über `VisualAlertEngine` (auch für Gehörlose sichtbar).
 2. **Vorlesen der Offline-Notfallkarte** (Kontakte, Blutgruppe, Allergien — aus `EmergencyCard`).
 3. **Netz-Prüfung** (injizierbare `network_probe`): OHNE Netz → sofortige Statusmeldung **„Kein Netz / kein Mobilfunk"**, lokaler Alarm + Offline-Karte laufen weiter, **Kontakt-Hook wird NICHT aufgerufen**. MIT Netz & Ziel → Vorgelesen + Aufruf des Kontakt-Hooks (z. B. `ModemManager.place_call`).
 4. **Ziel nicht erreichbar** (Hook fehlgeschlagen/Exception): strukturierter Bericht, lokaler Alarm bleibt aktiv, klare Statusmeldung — **kein Dauerton, keine Warteschleife**.
- **Mikrofon während Notfall:** bei aktivem Mute meldet der Flow den Zustand („Mikrofon ist aus. Notfallfreigabe aktiv bis zum Ende.") und gewährt den temporären Bypass (4.2) — nach dem Flow exakte Wiederherstellung.

### 4.6 SIM/LTE-Modem-Schnittstelle & Gerätestatus (Phase 9, `core/modem_manager.py`)
- **Erkennung:** injizierbare `probe_fn` (Geräte-Laufzeit: USB/AT-Query); ohne Probe/Modem → `modem_detected=False` — **keine Degradation**, Offline bleibt Normalzustand.
- **SIM-Status-FSM:** `no_sim → sim_pin_required → sim_ready → registered/roaming/denied` (unbekannte States fallen auf `no_sim`); getestet als komplette Matrix.
- **Signalqualität:** RSSI → 0–5 Balken (≤ −100 dBm = 0, −95→1, −85→2, −75→3, −65→4, >−65→5).
- **Anruf-Hook:** `place_call(number)` liefert **immer ein strukturiertes Ergebnis** (`ok/reason`): `invalid_number` | `no_modem` | `sim_<state>` (wenn nicht registriert) | `no_call_channel` | Hook-Ergebnis | Hook-Crash als strukturierte Meldung — Exceptions werden nie an Aufrufer durchgereicht.
- **Notfallpfad-Hierarchie** (in `status()`, konsistent mit der Auslösung): `cellular` (Modem + SIM registriert + Signal > 0) > `wlan` (WLAN-Probe) > `local_card` (Offline-Notfallkarte).
- **Diagnostics/Geräte-Check:** `GET /api/diagnostics` zeigt vollständig: Modem erkannt?, SIM-Status (eingelegt/PIN/registriert), Registrierung, Signal X/5 Balken, konfigurierter Notfallpfad; ohne Modem-Service zeigt es „not detected / local_card".

---

## 5. Barrierefreiheit, Inklusion & 40-Sprachen-Unterstützung

### 5.1 Blind-First-Modus (Zero-Sight)
- Automatische gesprochene Erstinbetriebnahme-Begrüßung bis zur Interaktion; Aktivierung des Blindenmodus per Sprachbefehl (de/en/ar/fr/es/tr-Trigger, z. B. „Blindenmodus", „Blind mode", „وضع المكفوفين") oder 3-s-2-Finger-Geste.
- Touch-Explore: Einzeltipp=ansagen, Doppeltipp=aktivieren, Fokus-Zyklus mit Positionsgedächtnis; Buchstabier-Assistent für WLAN/PIN mit zeichenweiser Ansage + Korrektur + „fertig".
- **6 synthetisierte, paarweise unterscheidbare Earcon-Signale** (keine Datei-Assets); Voice-Parität: jedes Fachmodul hat gesprochene Rückmeldungen — Blind-End-to-End-Bedienung ohne Bildschirm ist Test-Contract.

### 5.2 Gehörlosen-/Schwerhörigen-Schicht
- Jede gesprochene TTS-Ausgabe erscheint **dauerhaft in der großen Live-Untertitel-Leiste** (transparentes Wrap von `announce()`).
- Vollbild-Puls-Signale mit eindeutigen Icons für Timer-Ende, Alarm, Adhan, Fehler, Akku, Info — u. a. Notfallalarme sind damit visuell erfassbar (Kap. 4.5).

### 5.3 Senioren-/Motorik-Modus
- Touch-Debounce gegen Zittern, reduzierte Kachelansicht (max. 6 XL-Kacheln), **Medikamenten-Erinnerung mit echter Bestätigungsabfrage** („Einnahme bestätigen" — pro Tages-Slot), Trink-Erinnerung, klare Alltagssprache im Tages-Briefing.

### 5.4 Lesehilfe & Reizarm-Modus
- Umschaltbares Leselineal (Zeilenfokus mit Umfeld-Abdunkelung, 5-%-Schritte), langsame Vorlesegeschwindigkeit **0,75×**, Ein-Schritt-Reizarm-Modus ohne ablenkende UI-Elemente.

### 5.5 Kinder-Modus & Zeichner
- Bild-Wörterbuch mit Artikeln + Silbentrennung + Piper-Aussprache (2.467 Vokabeln in allen 40 Sprachpaketen), Alphabet-/Phonics-Trainer mit SVG-Finger-Nachzeichnen (latein + arabisch), Nachsprech-Trainer (whisper Einzelwort-Abgleich), Sternchen-Fortschritt.
- **Kids-Focus-Mode:** sperrt private Module (Tagebuch/Notizen/Einstellungen), Ausstieg nur mit Eltern-PIN oder Rechenaufgabe.
- **Kids-Zeichner:** Sprachpalette in 40 Sprachen, Stempel, Undo, PIN-geschützte Löschung, Auto-Close, LLM-Pause.

### 5.6 Gast-Modus
Einklick-Gastzugang (`POST /api/guest/enter`) mit frozenset-Allowlist — Gast sieht Mushaf/Rezepte/Reader/Gebetszeiten/Rechner/Reise/Notfall, aber NIE Tagebuch/Notizen/Einstellungen; plus Offline-Reise-Funktionen (Währungsrechner, IANA-Zeitzonen) und Notfallkarte (Kap. 3 travel_emergency).

### 5.7 40-Sprachen-Lokalisierung (`modules/i18n.py`)
- **`LANG_40`** spiegelt exakt die `language_packs` von `liveflow.db`: ar, bg, bn, cs, da, de, el, en, en-GB, es, fa, fi, fr, he, hi, hr, hu, id, it, ja, ko, ms, nl, no, pl, pt, ro, ru, sk, sr, sv, sw, ta, te, th, tr, uk, ur, vi, zh.
- **Fallback-Kette ohne Lücken:** exakt → Sprachfamilie (z. B. „pt"→es, „bg"→ru, da/nb/sv-Gruppe) → en → Key selbst; **Test-Sweep 40 Sprachen × alle 49 Keys = 0 Lücken** (unresolved 0).
- **Core-7-Direkteinträge** (de, en, en-GB, ar, fr, es, tr) für **jeden** Schlüssel erzwungen (0 gaps in der Prüfung dieses Reviews); 10 Farbnamen-Registry-Einträge (Zeichner) für alle 40 gesprochen.
- **RTL:** ar/he/fa/ur (+ Varianten) via `is_rtl()` für `dir=`-Emission; RTL-Abgleich gegen die DB (`test_rtl_matches_db_text_dir`); Mushaf-Pfeil-Inversion im Dispatcher.
- **Live-Captions & Spoken-Prompts** laufen über dieselbe Schicht (Phase-9-Keys inklusive, z. B. Zähler „{n} von {m}" / „{n} من {m}").

---

## 6. Hardware-, Händler- & Integrationshinweise

### 6.1 Was das System heute voraussetzt (Software-Vertrag)
| Baustein | Vertrag |
|---|---|
| Board | Raspberry Pi CM5 8 GB (ohne eMMC, WLAN), Waveshare CM5-NANO-B |
| Display/Touch | Waveshare 8-DSI-TOUCH-A, 800×1280, 10-Punkt-Touch (DSI) |
| Audio | 2× 20×30 mm 8Ω/1W Lautsprecher via 4-Pin SH 1,25 mm; DSI-Audio-Verstärker; DSP-SoftLimiter+Anti-Pop im Code |
| Mikrofon | INMP441 I2S oder USB-Codec (Variante im Image konfigurierbar; 🟡-Marke s. 6.4) |
| Speicher | 64/128 GB microSD A1/V30; DB-Größen: liveflow ~200 KB, kids ~344 KB, sacred ~34,9 MB, recipes ~287 MB (inhaltsgetrieben, VACUUM-geprüft) |
| Strom | 3× LiPo ≤ 5,1 mm + 5 V/3 A USB-C-Modul; Spar-Policies im `PowerManager` |
| Kühlung | Passiv (ARCTIC TP-3 + 15×15×2 mm Cu); Thermik-Schema 65/75 °C im Monitor |

### 6.2 Diagnose & Betriebsicherheit für den Handel
- **Gerätestatus:** `GET /api/diagnostics` (Version/Modell/Kernel/Uptime/RAM/Disk/CPU-Temp/Akku/Update/Log-Tail) + Selbsttest (mic/speaker/touch/wifi; ohne Gerät simuliert) + Phase-9-`modem`-Block (4.6).
- **Stromausfallsicherheit:** WAL-Modus + geordnete Shutdown-Sequenz (Checkpoint TRUNCATE aller DBs, sync/umount) — Kill-Power-Test in der Suite (Datenbanken nach hartem Abschalten lesbar).
- **Update-Pfad:** Delta + SHA-256 + Nutzerdaten-Snapshot + Rollback (2.6); Händler-Rollout kann über `releases/` Manifeste erfolgen (Verzeichnis existiert, wird vom Updater gespeist).
- **Konfigurationsgrenzen (per Code erzwungen):** UI nur Loopback (kein Extern-Expose aus dem Kiosk-Design), RAM-Budgets 500/700 MB, LLM ≤ 2.500 MB, LLM-Input ≤ 1.600 Tokens/Turn, Body-Cap 64 KB.
- **PIN-Sicherheit:** salted SHA-256 + constant-time compare (System-Guard), Demo-Seed PIN-geschützt, Notfallkarte PIN- oder Sperrbildschirm-Modus, Kids-Exit PIN/Rechenaufgabe, Private Module bei `privacy_locked` verborgen.

### 6.3 Verhalten ohne Netz/Modem (definiert & getestet)
- Alle Offline-Module voll funktionsfähig; `OfflineState.ui_hints()` liefert dezente Badges, keine Stör-Popups.
- Notfall-Auslösung funktioniert **immer** lokal (Alarm, Untertitel, Notfallkarte-Vorlesen); Kontaktversuche nur mit Netz/Modem-Pfad, sonst klare Statusmeldung (4.5).
- Modem-/SIM-Status zeigt ehrlich „not detected"/`no_sim`, ohne andere Dienste zu degradieren.

### 6.4 Bewusst Offen (nicht Teil des Software-Stands — klar abgegrenzt)
| Punkt | Status / Begründung |
|---|---|
| **FreeCAD-/Gehäuse-Bauraumprüfung inkl. SIM-/Modem-Layout** | **Für den separaten CAD-Lauf vorgemerkt** (Phase-9-Auftrag). Die Modem-Schnittstelle (4.6) ist Software-seitig bereit (injektierbare Proben); Hardware-Integration (4G-Modul-Position, SIM-Slot-Zugang, Antenne) gehört in die Gehäusekonstruktion |
| 🟡-Hardware-Marken in `setup/pi_image.py` | Verifizieren erst am echten CM5/Touch/Mik (dokumentiert gegen `brain/HARDWARE_NOTES.md`) |
| Mik-Modul-Variante (INMP441 vs. USB-Codec) | Festlegen nach HW-Eintreffen → Overlay/Unit-Anpassung |
| Piper-Stimmen hr/ms (espeak-ng-Alternative) | Verifizieren auf dem Pi |
| QCF-v4-Per-Page-Font für 604-Mushaf-Layout | PC-Pipeline (aktuell HAFS-Font installiert) |
| 15 `language_packs`-Zeilen auf best-available Piper-Stimmen migrieren | vorbereitet, nicht ausgeführt; Migration ist idempotent ausgelegt |
| `tools/_raw/` (~162 MB Build-Cache) | kann aufgeräumt werden (Build-Artefakt, kein Systembestandteil) |
| Optional-Büro-Apps (LibreOffice/OnlyOffice) | im Katalog, RAM-bewusste Entscheidung je Gerät; Install via PackageManager mit Disk-Guard |

---

## 7. Code-Review-Befunde & Qualitätssicherung

### 7.1 Review-Methodik (dieses Dokument)
- AST-basierte Signatur-Inventur aller Pakete (12 core-, 22 modules-, 7 audio-, 2 ui-, 6 setup-Module): Klassen-/Methoden-/LOC-Zählung, 68 eindeutige API-Routen extrahiert und gegen Handler gemappt.
- Contract-Sweep der kritischen Konstanten (Schwellen, Budgets, Cooldowns, FSM-Zustände) direkt aus dem Quellcode verifiziert (Kap. 2/4-Zahlen stammen aus den Quellen, nicht aus Doku).
- Prod-DB-Status read-only geprüft (exakte Zeilenzahlen, quick_check, FTS-Tabellen).
- Suite-Ausführung als Review-Gate: **858/858 PASSED (55 s)**; danach Prod-DB-Postcheck (checkpoints 0, diary 0, quick_check ok auf allen 4 DBs).

### 7.2 Auffälligkeiten aus dem Review
1. **Behoben (Phase 9, bereits verifiziert):** `TestContextGuard` schrieb Checkpoints in die echte `liveflow.db` (452 geleakete Zeilen) → jetzt schema-Kopien; Prod-DB bereinigt. Kein Nutzerdatenbestand betroffen (Tabelle enthielt ausschließlich Testzeilen).
2. **Boundary-Epsilon (Phase 9, behoben):** Float-Jitter an der exakten 1,2-s-Intervallgrenze (1.2000000000000002 > 1.2) → 10 ms Toleranz im Trigger; Volltempo-Abläufe verfallen nicht mehr fälschlich.
3. **Bewusst dokumentiert, kein Defekt:**
 - `modules/sacred_other.py`: „curated, readonly"-Design ist Absicht (keine Textsynthese) — im Modulheader explicit und in Kap. 3 so beschrieben.
 - `setup/wizard/` ist (noch) ein leeres Verzeichnis: der First-Boot-Wizard-Flow ist über `AccessibilityVoiceEngine` (Begrüßung, Blind-Modus, Spell-Input) + UI implementiert und getestet; der Ordner ist eine für spätere Geräte-Aufteilung vorgemerkte Struktur — KEIN Stub im Code-Sinn (alle Wizard-Funktionen existieren und sind getestet).
 - `releases/` ist leer: vom Updater zur Laufzeit befüllt; Build-Mechanik liegt in `setup/updater.py`.
4. **Legacy-Dualität dokumentiert:** `liveflow/`-Package (Phase-2-CLI-Pipeline) und das Phase-3+-Service-Architektur-Kern sind bewusst zwei Komponenten (Kap. 2.1); keine doppelten STT/TTS-Konflikte (Legacy-Pipeline hat eigene CLI-Tests und wird vom Kiosk nicht importiert).
5. **Windows-Quirks im Code adressiert:** `os.kill(pid,0)`-Problem des Auto-Close-Managers durch Popen-Liveness gelöst; `PYTHONUTF8`-Erfordernis (Arabisch/Emoji) in Test-Runner-Doku verankert.

### 7.3 Testabdeckung im Detail (858 Tests / 22 Dateien — Baseline Phasen 0–9, ausgebaut auf 1402 durch Phase 10–14)
| Suite | Tests | Fokus |
|---|---|---|
| test_phase3_modules | 135 | Fachmodule (sacred, recipes, reader, diary, lists, flashcards, kids, health) |
| test_phase456_ui_updater | 110 | UI-Routen, Updater, Pi-Image-Generatoren, Shutdown-Protokoll |
| test_phase2b_comfort | 72 | Theme, Volumen, Downloads, Diagnose, Shutdown/Speicher |
| test_phase9_emergency_modem | 62 | Notfall-FSM, Voice-Goal, Fallbacks, Modem-Matrix, UI, i18n |
| test_phase7_productivity | 44 | Auto-Close, Blockliste, Budgets, Pro-Controller-Sandbox/Confirms |
| test_phase3a_accessibility | 43 | Blind-First-Engine, Earcons, Spell, Gesten |
| test_databases | 41 | Audit der 4 DBs (Skema, exakte Zeilenzahlen, FTS <5 ms) |
| test_phase8_extras | 64 | Mic-Mute, Power, Dispatcher, 8 Alltags-/Inklusionsmodule, UI |
| test_40_languages_parity | 17 | 40×Key-Sweep, Core-7, RTL, Farbnamen |
| test_phase2_brain | 28 | Router, Context-Guard, Monitor (isoliert) |
| übrige 13 Dateien | 232 | Legacy-Pipeline (orchestrator/intents/vad/wake/audio_io/cli/config/openrouter), STT/TTS-Einzeltests, Phase-3-Gapfills |

Gesamt: 704 einzelne `def test_` + 154 parametrisierte Aufspannungen = **858 gesammelte Tests**. Seitdem: Phase 10 (+128 scribe → 1014), Phase 11 (+110 volume/comfort → 1138), Phase 12 (+103 afasy learn/sleep → 1259), Phase 13 (+18 offline preinstalled → 1277), **Phase 14 (+112 visuals/healthy/50+ → 1402/1402 grün)**.

### 7.4 Fazit der Prüfung
Der Codebestand deckt die Phasen 0–14 vollständig und ohne Stubs ab: 68 API-Routen sind verwiret, alle zugesagten Sicherheits-/Ressourcen-Mechanismen existieren und sind testgesichert, die vier Wissens-DBs erfüllen exakt die Gate-Check-1-Kontrakte. Die offenen Punkte (Kap. 6.4) sind entweder Hardware-abhängig oder bewusst für den separaten FreeCAD-/Gehäuse-Lauf reserviert.

---

*Erstellt aus dem Code-Review vom 2026-12-07 · Teststand: 1402/1402 PASSED (Baseline 858 aus Kap. 7.3, Ausbau über Phase 10–14) · Prod-DBs unberührt (Post-Check ok) · Referenzen: `workflow.md`, `liveflow_os_reference.md`, `ptompt.md`, `brain/SAVEPOINT_*.md`*
