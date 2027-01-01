# LiveFlow Flutter App – Architektur, Recherche & Betrieb

Stand: 2026-12-26 · Ziel: **Offline-First Flutter-App (Android-first)**, sauber gekapselt für Desktop/iOS.
Bestehender Python-Kern (`core/`, `modules/`, `ui/server.py`, `tests/`) bleibt **unverändert** und wird nicht durch den Flutter-Workspace ersetzt.

---

## 1. Repo-Trennung

| Bereich | Rolle | Wird vom Flutter-Build berührt? |
|---|---|---|
| `core/`, `modules/`, `audio/`, `setup/`, `ui/`, `tests/` | Bestehender Python-Kern + 1.482 Tests | **Nein** |
| `liveflow/` | Legacy-CLI-Pipeline | Nein |
| `app/` | Neuer Flutter-Workspace (`pubspec.yaml`, `lib/`, `test/`, `android/`) | Ja, ausschließlich hier |
| `tools/flutter/generate_assets.py` | Exportiert i18n/Intents/Registry/Manifest + Fixtures aus dem Python-Kern | Nur lesend auf Python-Seite |
| `docs/flutter_app_architecture.md`, `docs/pack_manifest_schema.json` | Diese Architektur + Manifest-Vertrag | Nein |
| `assets-v1` (GitHub Release) | 12 Assets / 6.433 MB: Modelle, DBs, Rohdaten, venv, Binaries | Nein (nur Download-Quelle) |

**Regel:** Keine Datei unter `app/` importiert Python-Code zur Laufzeit. Die App ist ein eigenständiges Dart/Flutter-Artefakt; der Python-Kern bleibt Referenz und Test-Suite. Die Python-Tests werden nach den Änderungen erneut ausgeführt (siehe §9).

**Ausnahme (2027-01-01, per Fouaad-GO zur Desktop-Erweiterung):** Der Windows-Desktop bekommt einen eigenständigen Python-Daemon in `desktop_daemon/` (Loopback-Protokoll, Session-Token). Er ist eine eigene Komponente — kein Teil von `app/`, kein Ausbau des Python-Kerns — und die App spricht mit ihm ausschließlich über das Protokoll, ohne Python-Code zu importieren. Vertrag, Sicherheitsmodell und Begründung: `docs/liveflow_desktop_daemon.md`; Modul-Inventar der Desktop-Mitnahme: `docs/desktop_module_matrix.md`.

---

## 2. Pflicht-Recherche (Dokumentation & Lizenzen)

### 2.1 SQLite: `sqflite` vs. `drift`, WAL und Read-Only-Content-DBs

**Geprüfte Quellen**
- sqflite (pub.dev): <https://pub.dev/packages/sqflite> – SQLite-Plugin für Flutter/Android/iOS; `openDatabase(path, version:, onCreate:, onUpgrade:, readOnly:, singleInstance:)`; `databaseFactory` ist austauschbar.
- sqflite_common_ffi: <https://pub.dev/packages/sqflite_common_ffi> – nutzt dieselbe `DatabaseFactory`-API mit `sqlite3` auf Desktop/Tests (Windows/Linux/macOS).
- Drift: <https://drift.simonbinder.eu/> – typsichere SQLite-ORM mit Codegenerierung, Migrationen und WAL-Unterstützung.
- SQLite WAL: <https://www.sqlite.org/wal.html> – WAL erlaubt parallele Leser + einen Schreiber; Checkpoint beim Schließen (`PRAGMA wal_checkpoint(TRUNCATE)`), `-wal`/`-shm`-Dateien müssen mitgedacht werden.
- SQLite `PRAGMA query_only`: <https://www.sqlite.org/pragma.html#pragma_query_only> – schreibgeschützte Verbindung auf DB-Ebene.

**Entscheidung:** `sqflite` + `sqflite_common_ffi` (Tests/Desktop) statt `drift`.
Begründung:
1. Die vier bestehenden DBs sind **rohe SQLite-Schemata** (FTS5, JSON-Spalten, Trigger-freie Tabellen). `sqflite` kann sie ohne Codegen und ohne Schema-Neuerfindung öffnen.
2. Getrennte **Read-Only-Content-DBs** (`recipes.db`, `sacred_islam.db`, `kids_learn.db`) und eine **beschreibbare Nutzer-DB** (`liveflow.db`) lassen sich mit `OpenDatabaseOptions(readOnly: true)` bzw. `readOnly: false` sauber trennen.
3. `drift` würde für dieselben Tabellen Codegenerierung, eigene Migrations-Tooling und zusätzliche Build-Schritte einführen; ein späterer Umstieg bleibt möglich, weil die Datenbank-Schicht hinter `AppDatabase`/`ContentRepository` gekapselt ist.

**Konkrete Regeln in der App**
- Nutzer-DB `liveflow.db`: `PRAGMA journal_mode=WAL`, `PRAGMA foreign_keys=ON`, `PRAGMA synchronous=NORMAL`; versionierte Migrationen (`schemaVersion = 2`, `onCreate`/`onUpgrade`); beim Schließen `PRAGMA wal_checkpoint(TRUNCATE)` und `close()`.
- Content-DBs: **niemals** beschreibbar öffnen; `readOnly: true` + `PRAGMA query_only=ON`; nur `SELECT`. Sie werden als Content-Packs installiert und bei Updates atomar ersetzt.
- Content-DBs werden mit `journal_mode=DELETE` ausgeliefert (kein `-wal`/`-shm` nötig), damit Read-Only-Öffnen auf Android/FFI zuverlässig funktioniert.
- Tests nutzen `sqflite_common_ffi` mit temporären Verzeichnissen; Android nutzt den Standard-`databaseFactory`.

### 2.2 Lifecycle: `AppLifecycleListener`, Android-Grenzen

**Geprüfte Quellen**
- Flutter `AppLifecycleListener`: <https://api.flutter.dev/flutter/widgets/AppLifecycleListener-class.html> – `onStateChange`, `onResume`, `onInactive`, `onHidden`, `onPause`, `onDetach`, `onExitRequested`; `AppLifecycleState` umfasst `detached`, `resumed`, `inactive`, `hidden`, `paused`.
- Flutter `WidgetsBindingObserver`: <https://api.flutter.dev/flutter/widgets/WidgetsBindingObserver-class.html> – klassischer `didChangeAppLifecycleState`-Hook.
- Android WorkManager: <https://developer.android.com/topic/libraries/architecture/workmanager> – persistente, deferrable Arbeit; „Long Running“ kann > 10 Minuten dauern (Foreground-Service nötig); „Expedited“ ist kurz; Hintergrundarbeit unterliegt Doze/App-Standby.
- Android Hintergrund-/Foreground-Grenzen: <https://developer.android.com/develop/background-work/background-tasks> – seit Android 8+ sind Hintergrunddienste stark eingeschränkt; langlebige Downloads brauchen Foreground-Service/Benachrichtigung oder WorkManager.

**Entscheidung:** `AppLifecycleListener` in `LiveFlowApp` + testbarer `LifecycleCoordinator`.
- `inactive`/`hidden`/`paused`: Session-Checkpoint in `session_checkpoints` schreiben, offene DB-Transaktionen abschließen, Download-/Runtime-Status persistieren.
- `detached` / `onExitRequested`: `shutdown()` – Runtime-Arbiter entlädt LLM/STT/TTS, Download-Worker werden gestoppt, Session wird gespeichert, `wal_checkpoint(TRUNCATE)`, DB schließen; `AppExitResponse.exit`.
- **Crash-Recovery:** Beim Start liest `SessionRepository.recover()` den letzten Checkpoint; unvollständige Downloads werden als `paused`/`interrupted` erkannt und können fortgesetzt oder aufgeräumt werden.
- **Android-Grenze:** Der Download-Manager läuft im App-Prozess (Vordergrund). Für echte Hintergrund-Downloads bei gesperrtem Bildschirm ist WorkManager/Foreground-Service ein späterer Ausbauschritt; die aktuelle App pausiert sauber und setzt beim nächsten Start per Range-Request fort. Das ist bewusst dokumentiert, kein verstecktes Versprechen.

### 2.3 Streaming-/Resume-Downloads, Staging, Atomic Replace, SHA-256

**Geprüfte Quellen**
- HTTP Semantics RFC 9110: <https://www.rfc-editor.org/rfc/rfc9110.html> – §14 Range Requests: `Range: bytes=start-`, `206 Partial Content`, `Content-Range`, `416 Range Not Satisfiable`; §13.1.2 `If-None-Match`/ETag → `304 Not Modified`.
- Dart `http` Paket: <https://pub.dev/packages/http> – `Client.send(Request)` liefert einen Byte-Stream; Header frei setzbar.
- Dart `crypto` Paket: <https://pub.dev/packages/crypto> – SHA-256 (`sha256.convert`/`AccumulatorSink`).
- `archive` Paket: <https://pub.dev/packages/archive> – tar/tar.gz/zip Dekodierung.
- NIST FIPS 180-4 (SHA-256): <https://csrc.nist.gov/pubs/fips/180-4/upd1/final>.

**Download-Algorithmus (`DownloadManager`)**
1. Zielpfad + `.part`-Tempdatei im gleichen Dateisystem (atomarer Rename möglich).
2. Existiert `.part` mit Größe > 0: `Range: bytes=<size>-` senden. `206` → anhängen; `200` → von vorn beginnen; `416` → wenn Größe erwartet, verifizieren, sonst neu.
3. Chunks streamen, Fortschritt melden, Pause/Cancel über `DownloadControl` prüfen; bei Pause bleibt `.part` erhalten, bei Cancel wird sie gelöscht.
4. Nach Abschluss: Größe prüfen, SHA-256 über die gesamte Datei berechnen. Mismatch → `.part` löschen, `ChecksumException`, nächste Mirror-URL versuchen.
5. Erst nach erfolgreicher Prüfung: atomarer `rename` auf Zielpfad.

**Pack-Algorithmus (`PackInstaller`)**
1. Alle Teile (z. B. `liveflow-models-llm.tar.part-aa` + `.part-ab`) einzeln mit Resume/SHA-256 laden.
2. Teile in Manifest-Reihenfolge zu einer Archivdatei zusammensetzen; Gesamt-SHA-256 optional prüfen.
3. Archiv in ein **Staging-Verzeichnis** entpacken; Pfad-Traversal (`..`, absolute Pfade) wird abgelehnt.
4. Jeden Member gegen `size_bytes` + `sha256` prüfen.
5. **Atomic Swap:** bestehende Ziele → Backup; Staging-Dateien → Ziel; bei Fehler Rollback aus Backup. Backup wird nach Erfolg gelöscht.
6. Erst danach `installed_packs` in `liveflow.db` aktualisieren.

### 2.4 Native Bridges: llama.cpp, whisper.cpp, Piper, RAM/Storage

**Geprüfte Quellen**
- Flutter Platform Channels: <https://docs.flutter.dev/platform-integration/platform-channels> – `MethodChannel`/`EventChannel` für Kotlin/Swift/C++.
- llama.cpp: <https://github.com/ggml-org/llama.cpp> – C/C++-Inferenz für GGUF; `llama-server` bietet OpenAI-kompatible HTTP-API; Android-Build über NDK/JNI möglich.
- whisper.cpp: <https://github.com/ggml-org/whisper.cpp> – C/C++-STT; Android-Beispiel unter `examples/whisper.android` (JNI/NDK).
- Piper: <https://github.com/OHF-Voice/piper1-gpl> – ONNX-TTS; auf Android entweder ONNX Runtime Mobile + native Wrapper oder OS-TTS-Fallback.
- Android `ActivityManager.MemoryInfo`: <https://developer.android.com/reference/android/app/ActivityManager.MemoryInfo> – `availMem`, `totalMem`, `threshold`, `lowMemory`.
- Android `StatFs`: <https://developer.android.com/reference/android/os/StatFs> – `getAvailableBytes()`, `getTotalBytes()`.
- Android `BatteryManager` / `PowerManager`: <https://developer.android.com/reference/android/os/BatteryManager>, <https://developer.android.com/reference/android/os/PowerManager> – Akkustand, Ladezustand, `getCurrentThermalStatus()` (API 29+).
- `flutter_tts`: <https://pub.dev/packages/flutter_tts> – OS-TTS-Fallback (Android/iOS/Desktop/Web).
- `speech_to_text`: <https://pub.dev/packages/speech_to_text> – OS-STT-Fallback (Android/iOS/Web), benötigt `RECORD_AUDIO`.

**Bridge-Design**
- `MethodChannel('com.fouaadai.liveflow/device')` → `getDeviceSpecs`: RAM (total/avail/lowMemory), Storage (frei/gesamt), Akku %, Ladezustand, Thermal-Status, Android-Version/Modell. Kotlin in `MainActivity.kt`; Dart-Fallback `FallbackDeviceProbe` für Tests/Desktop.
- `MethodChannel('com.fouaadai.liveflow/ai')` → `loadLlm/chat/unloadLlm`, `loadStt/transcribe/unloadStt`, `loadTts/synthesize/unloadTts`, `runtimeStatus`. Aktuell liefert der Kotlin-Stub `NATIVE_UNAVAILABLE`, solange keine `libliveflow_ai.so` (JNI-Wrapper um llama.cpp/whisper.cpp/Piper) in `jniLibs` liegt. Die App fällt dann auf OS-TTS/OS-STT zurück bzw. meldet „native Runtime nicht verfügbar“ – **nie** ein Fake-Erfolg.
- **Warum kein Loopback-Server als Standard?** Ein lokaler `llama-server`-Prozess ist auf Android ohne Foreground-Service/Portbindung fragil und verbraucht doppelt RAM. JNI/Native-Lib ist das Ziel; der Loopback-Weg bleibt als Desktop-Fallback dokumentiert.
- **OS-Fallbacks:** TTS über `flutter_tts` (wenn Plugin verfügbar), STT über `speech_to_text` (wenn Berechtigung/Plugin verfügbar). Beide werden hinter `TtsBackend`/`SttBackend` gekapselt, damit Tests deterministisch mit Fakes laufen.

### 2.5 Geräte-RAM & Modell-Kompatibilität

Formel in `ModelCompatibilityEngine`:

```
requiredRamMb(ctx) = fileSizeMb * 1.05          // Gewichte + GGUF-Ladeoverhead
                   + ctx * kvBytesPerToken      // KV-Cache
                   + runtimeOverheadMb          // llama.cpp/Backend
                   + osAudioBufferMb            // OS + Audio + Puffer
storageRequiredMb  = fileSizeMb * 1.25 + 256    // Download + Staging + Reserve
```

Ampel (so implementiert in `ModelCompatibilityEngine.evaluate`, ohne Multiplikatoren):
- **Grün / empfohlen:** eigener Fußabdruck (Gewichte + KV-Cache + Runtime) passt in den verfügbaren RAM, die OS-/Audio-Reserve bleibt unangetastet (`ramHeadroomMb >= 100`) **und** Speicher reicht.
- **Gelb / grenzwertig („tight"):** der eigene Fußabdruck passt, aber die Reserve wird angefressen (`ramHeadroomMb < 100`) — mit konkretem Vorschlag eines kleineren `n_ctx` aus den `ctxOptions` des Modells.
- **Rot / blockiert:** der eigene Fußabdruck übersteigt den verfügbaren RAM (`ram_too_large`) oder der Speicher reicht nicht (`storage_insufficient`); Blockade mit Empfehlung des größten passenden lokalen Modells. Es existiert **kein** Cloud-Pfad — weder automatisch noch per Opt-in (der frühere Fallback-Schalter wurde im Abschluss-Set entfernt, weil er einen nicht existierenden Weg versprach).

**Warum die Reserve weich ist (gelb statt rot):** Die `osAudioBufferMb`-Reserve ist kein Speicher, den das Modell selbst braucht — sie ist der Puffer, den Android und die Audio-Pipeline der App (Rezitation, TTS/STT) neben der Inferenz brauchen. Wer sie anfressen lässt, macht das Modell nicht unlauffähig, riskiert aber, dass Android die App unter Last zurückholt oder Audio stottert. Rot wäre dafür eine falsche Aussage; ehrlich ist „läuft, aber eng" (gelb) mit sichtbar negativem `ramHeadroomMb`. Rot ist nur der physikalische Fall: Der eigene Fußabdruck passt nicht in den RAM.

**Geräte-Profil-Warnungen (Phase 2, `deviceWarnings`):** Zusätzlich zur Ampel zeigt der Modelle-Screen ehrliche Erwartungen aus den **gemessenen** Gerätewerten (`DeviceProbe`, Android: ActivityManager/StatFs/PowerManager): Gesamt-RAM unter der empfohlenen Geräteklasse des Modells (für die 8B-Klasse: 12 GB), Thermal-Status ≥ „moderat" (Drosselung ist Erwartung, keine Messung) und das Android-Low-RAM-Flag. Die Werte lassen sich im Screen per Refresh-Button neu messen; verfügbarer RAM und freier Speicher ändern sich während der Nutzung. Die Modellzahlen selbst bleiben Planungswerte aus der Registry — der Screen sagt das ausdrücklich dazu.

Registry (erweiterbar in `app/assets/data/model_registry.json`):

| ID | Tier | Größe | ctx | Quant | SHA-256 | Quelle |
|---|---|---:|---:|---|---|---|
| `qwen3.5-0.8b-q4_k_m` | ultra_light | 507,9 MB | 2048 | Q4_K_M | `bd2587…c517` | unsloth/Qwen3.5-0.8B-GGUF (Apache-2.0) |
| `qwen3.5-2b-q4_k_m` | light | 1.221,5 MB | 2048 | Q4_K_M | `aaf42c…9223` | unsloth/Qwen3.5-2B-GGUF (Apache-2.0) |
| `gemma-4-e2b-q4_k_m` | balanced | 2.962,8 MB | 2048 | Q4_K_M | `740185…34b8` | LiveFlow `assets-v1` (Gemma Terms) |
| `qwen3.5-4b-q4_k_m` | large | 2.613,9 MB | 4096 | Q4_K_M | `00fe79…11a4` | unsloth/Qwen3.5-4B-GGUF (Apache-2.0) |

Die Qwen-Größen/Hashes wurden über die HuggingFace-API (`/api/models/<repo>/tree/main`, LFS-OID) verifiziert; Gemma-Hash aus der lokalen `assets-v1`-Datei. **Vor Store-Release erneut gegen die Manifest-/Release-Quelle prüfen.**

---

## 3. Bestandsaufnahme (Phase 1)

### 3.1 Datenbank-Schemata

**`liveflow.db` (beschreibbar, Nutzerdaten)** – 16 Tabellen im Python-Original:
`book_sentences`, `books_library`, `calendar_events`, `diary_embeddings`, `diary_entries`, `flashcard_decks`, `flashcards`, `health_logs`, `health_routines`, `language_packs`, `lists_items`, `reading_clips`, `session_checkpoints`, `system_meta`, `system_telemetry`, `user_profile`.
Die App ergänzt in Schema v2: `app_settings`, `installed_packs`, `download_tasks`, `scribe_notes`, `emergency_card`, `update_state`, `runtime_events`.

**`recipes.db` (read-only)** – 9 Tabellen: `db_meta`, `recipe_aliases`, `recipes`, `recipes_fts` (+ `_config`, `_content`, `_data`, `_docsize`, `_idx`). 86.970 Rezepte, FTS5.

**`sacred_islam.db` (read-only)** – 10 Tabellen: `adhkar_categories`, `adhkar_items`, `db_meta`, `prayer_settings`, `quran_audio_segments`, `quran_ayahs`, `quran_bookmarks`, `quran_translations`, `reciters`, `surahs`. 114 Suren, 6.236 Verse, 56.124 Übersetzungen, 149.664 Audio-Segmente, 267 Adhkar.

**`kids_learn.db` (read-only)** – 4 Tabellen: `db_meta`, `kids_alphabet`, `kids_progress`, `kids_vocabulary`. 2.467 Vokabeln, 138 Alphabet-Einträge.

### 3.2 FastRouter-Intents

38 Intents / 105 Patterns aus `core/fast_router.py` nach `app/assets/data/intents.json` exportiert:
`recipes_search`, `lists_add`, `timer_set`, `quran_open`, `adhkar_open`, `prayer_times`, `kids_open`, `system_status`, `book_read`, `health_routine`, `diary_add`, `flashcard_quiz`, `calendar_add`, `scribe_open`, `afasy_play`, `afasy_status`, `afasy_resume`, `afasy_translation`, `afasy_repeat`, `sleep_timer`, `healthy_meals`, `healthy_sweets`, `healthy_goal`, `senior50_routine`, `step_next`, `step_prev`, `exercise_pause`, `volume_up`, `volume_down`, `volume_mute`, `volume_unmute`, `volume_set`, `comfort_back`, `comfort_home`, `comfort_display_off`, `comfort_font`, `comfort_theme`, `panic_stop`.

Dart-Portierung: gleiche Prioritätenliste, gleiche Mindestkonfidenz 0.5, gleiche Score-Regel (`matched >= 2` → +0.05, max 0.98), Parameterextraktion für Timer, Sleep-Timer, Quran-Referenz, Listen, Gebet, Lautstärke, Rezepte, Kinder-Sprache. Nicht-ASCII-Patterns werden ohne `\b` gematcht (Dart/JS-`\b` ist ASCII-only), damit Arabisch funktioniert.

### 3.3 i18n

- 40 Sprachen (`LANG_40`), RTL: `ar`, `he`, `fa`, `ur`.
- 153 Python-Keys + ~330 App-Keys = **~480 Keys**; Fallback-Kette `exakt → Sprachfamilie → en → Key`.
- Export nach `app/assets/data/i18n.json`; direkte Übersetzungen für Kernsprachen (de/en/en-GB/ar/fr/es/tr), App-Keys zusätzlich Deutsch; alle übrigen Sprachen fallen garantiert auf Englisch zurück (nie leer).
- UI: `Directionality` anhand `isRtl`, Sprachwahl in Onboarding/Einstellungen, RTL-fähige Layouts.

### 3.4 `assets-v1` (12 Assets, 6.433 MB)

| Asset | Größe | Verwendung in der App |
|---|---:|---|
| `liveflow-models-llm.tar.part-aa` + `.part-ab` | 1.572.864.000 + 1.533.876.736 B | Pack `model.gemma-4-e2b` (2 Teile, tar) |
| `liveflow-models-piper.tar.part-aa` + `.part-ab` | 1.572.864.000 + 926.089.728 B | Pack `voice.piper` (2 Teile, tar, 76 Member) |
| `liveflow-models-whisper.tar` | 635.556.352 B | Pack `model.whisper` (tar, 2 Member) |
| `liveflow-storage.tar` | 322.873.856 B | Pack `db.content` (tar, 3 Content-DBs; `liveflow.db` wird **nicht** überschrieben) |
| `liveflow-tools-llama-bin.tar.gz` | 21.646.899 B | Nicht als Android-Pack (Windows-Binaries); Native-Build offen |
| `liveflow-tools-raw.tar.gz` | 99.323.535 B | Dev-Rohdaten, nicht App-Pack |
| `liveflow-venv-printable.tar.gz` | 54.789.779 B | Dev-Umgebung, nicht App-Pack |
| `liveflow-misc-dev-artifacts.tar.gz` | 5.563.143 B | Dev-Artefakte, nicht App-Pack |
| `liveflow-models-SHA256SUMS.txt`, `liveflow-SHA256SUMS.txt` | 8.667 / 1.073 B | Prüfsummen-Referenz |

Manifest: `app/assets/data/liveflow_manifest.json` (Schema: `docs/pack_manifest_schema.json`). Enthält die Pakete `db.content`, `model.gemma-4-e2b`, `model.whisper`, `voice.piper`, `pack.core` (gebündelt), `db.liveflow.schema` (Schema-Migration).

**Pack-Titel-Lokalisierung (2026-12-30, Manifest 2026.12.30.1):** Jedes Paket trägt additiv ein optionales `titles`-Objekt (Sprachcode → Anzeigetitel, Schema 1 — gleiches Additiv-Muster wie `lang`/`content_area`/`audio`; deshalb KEINE Schema-Anhebung: Bestandskonsumenten ignorieren das Feld, `schema_version` bleibt 1, der `db.liveflow.schema`-Deskriptor „7" ist die Nutzer-DB-Version und davon unberührt). `title` bleibt der kanonische englische Titel; `Pack.titleFor(lang)` löst auf: exakte Sprache → Basissprache → `en`-Eintrag → `title`. Alle 55 Pakete führen alle 40 Sprachen (per Test bewiesen, Lücken schlagen namentlich fehl). Sprachpaket-Titel sind komponiert (`<Bereichsform in der UI-Sprache> — <Endonym der Paketsprache>`), die sechs übersetzbaren Basispakete sind getafelt übersetzt, die zwei Modellpakete behalten ihren Eigennamen in allen Sprachen (dokumentierte Ausnahme). Datenquelle + Generator: `tools/langpacks/generate_pack_titles.py`. Die Remote-Manifest-Kopie in den Release-Assets wird erst beim nächsten Pack-Publish mitgezogen.

**Wichtig – privates Repo:** Die Release-URLs sind nur mit GitHub-Auth erreichbar. Die App unterstützt optional einen GitHub-Token (Einstellungen, nicht geloggt) als `Authorization: Bearer …`; alternativ Release öffentlich machen oder Manifest/Assets auf einen eigenen Mirror spiegeln. Der Standard-Manifest-URL ist konfigurierbar; ohne Token schlägt der Download im privaten Repo mit 404/401 fehl – das wird klar angezeigt.

---

## 4. App-Architektur

```
app/lib/
  main.dart / app.dart          Bootstrap, MaterialApp, Themes, Directionality, Lifecycle
  core/
    i18n/                       LiveFlowI18n (Asset-JSON, Fallback, RTL)
    theme/                      Light/Dark/Auto/High-Contrast + Font-Scale
    db/                         AppDatabase (WAL, Migrationen), ContentRepository (read-only)
    lifecycle/                  LifecycleCoordinator + AppLifecycleListener
    device/                     DeviceSpecs, MethodChannelDeviceProbe, Fallback
    models/                     ModelRegistry, ModelCompatibilityEngine
    download/                   DownloadControl, DownloadManager, PackManifest, PackInstaller
    update/                     UpdateEngine, UpdateService (ETag/304, Diff)
    runtime/                    ResourceArbiter, ModelLifecycleManager, FastRouter, AI/OS-Backends, VoicePipeline
    services/                   AppServices (Bootstrap, Settings, Session, Storage)
  features/                     Onboarding, Shell, Home, Models, Updates, Storage, Settings,
                                Recipes, Mushaf, Kids, Scribe, Emergency, Briefing, Voice-Sheet
```

### 4.1 Datenverzeichnis (App-Dokumente)

```
<app documents>/
  liveflow.db                  beschreibbar (WAL)
  databases/                   read-only Content-DBs (recipes.db, sacred_islam.db, kids_learn.db)
  models/llm/                  GGUF-Modelle
  models/whisper/              ggml-*.bin
  models/piper/<lang>/         ONNX-Stimmen
  .staging/                    temporäre Downloads/Entpackung (wird aufgeräumt)
  .backup/                     Atomic-Swap-Backups (nur während Installation)
```

### 4.2 On-Demand-Lifecycle (`ResourceArbiter`)

- Ressourcenarten: `llm`, `stt`, `tts`, `audio`.
- **Mutex:** `acquire()` läuft über eine Future-Kette; parallele Ladevorgänge werden serialisiert.
- **Nur eine aktive Ressource:** Vor dem Laden einer neuen Ressource wird die aktive Ressource entladen (`unload`), danach geladen. Ein Wechsel LLM→STT entlädt also zuerst das LLM.
- **Modulwechsel:** `ModelLifecycleManager.onModuleChanged(moduleId)` entlädt Ressourcen, die das Zielmodul nicht braucht (z. B. `recipes` → LLM bleibt, STT/TTS werden entladen; `mushaf` → TTS/Audio, LLM/STT entladen; `scribe` → STT+LLM).
- **App-Schließen:** `shutdown()` entlädt alles, stoppt Download-Worker, schreibt Session-Checkpoint, WAL-Checkpoint, DB close.

### 4.3 Update-Engine

- `UpdateService.fetchManifest(url, etag)` sendet `If-None-Match`; `304` → `notModified`; sonst JSON parsen + ETag speichern.
- `UpdateEngine.diff(remote, installed)` vergleicht pro Pack `version` (numerisch/lexikografisch) und `channel_versions`; Ergebnis: `UpdatePlan` mit `upToDate`, `available`, `sizeBytes`, `changelog`, `requires`, `ramOk`/`storageOk`.
- Getrennte Kanäle: `manifest`, `models`, `databases`, `packs`; Schema-Migrationen laufen über `AppDatabase` (nicht als Download).
- Installation: `PackInstaller.install(pack)` → transaktionales Staging, SHA-256, Atomic Swap, Rollback; danach `installed_packs`-Eintrag.

### 4.4 Kernmodule (E2E-Flows)

| Modul | Datenquelle | Offline-Verhalten |
|---|---|---|
| Start/Briefing | `liveflow.db` (`calendar_events`, `lists_items`, `user_profile`) | lokale Begrüßung, Termine/Aufgaben, Gebetszeiten-Hinweis; kein Cloud-Wetter |
| Rezepte | `recipes.db` (FTS5 + Details) | Suche/Detail offline; ohne DB Installationshinweis |
| Mushaf/Afasy | `sacred_islam.db` (Suren, Verse, Übersetzung, Audio-Segmente) | Lesen offline; Audio-Segmente werden als Pfad angezeigt (Player-Wiedergabe via OS/Media später) |
| Kinder | `kids_learn.db` (Vokabeln, Alphabet) | Lernkarten/Quiz lokal |
| Scribe | `liveflow.db` (`scribe_notes`) | Notizen lokal speichern/lesen/löschen |
| Notfall | `liveflow.db` (`emergency_card`) | Karte offline; Anruf/SMS via `url_launcher`-ähnlichem Intent (bewusst nicht als Plugin gebunden; UI zeigt Nummer + Copy) |
| Sprache | FastRouter + VoicePipeline | OS-STT/TTS-Fallback; LLM nur wenn Modell aktiv + RAM-kompatibel; sonst klare Meldung |

### 4.5 Barrierefreiheit, Backup, Senior-Start, Briefing (Change-Set 8)

- **Untertitel (`captionsEnabled`):** optionale Fläche `TtsUtteranceReporter`
  an den TTS-Backends; der Composite meldet Start/Ende genau einmal pro
  Äußerung, `AppServices` verdrahtet die Callbacks auf den
  `CaptionController` (Einstellungsgate in der Verdrahtung). Die
  `CaptionBar` hängt im `MaterialApp.builder` über dem Shell-Inhalt.
  Mushaf-Rezitation meldet über `showRecitationCaption` (eigene Quelle).
- **Blind-First (`blindMode`):** `BlindAnnouncer` (spricht nur bei
  aktivem Modus über den gemeinsamen TTS; `force` nur für die
  Selbstbestätigung des Schalters) + Darstellungseffekte in `app.dart`
  (Textskalierung ×1,2, vergrößerte Mindestziele im Theme). Keine
  Touch-Explore-/Earcon-Schicht (Kollision mit TalkBack).
- **Backup (`core/services/user_backup.dart`):** ZIP, `manifest.json`
  (Format-ID `liveflow-user-backup`, Format-Version 1, SHA-256 +
  Zeilenzahl je Tabelle) + `tables/<tabelle>.json`; Ausschlüsse sind
  im Code begründet und per Test gegen das Schema gewacht. Import:
  volle Validierung vor dem Schreiben, eine Transaktion, Merge
  (INSERT OR IGNORE) oder Replace (FK-sichere Reihenfolge).
- **Senior-Start (`seniorMode`):** `AppShell` rendert bei aktivem
  Modus `SeniorHomeScreen` als ersten Tab statt `HomeScreen`;
  Medikamenten-Bestätigung nutzt dieselbe `SeniorModeService`-
  Verdrahtung (KV + Health-Log + Debouncer) wie der Gesundheits-Screen.
- **Briefing:** reiner `BriefingComposer` (Daten rein, Zeilen raus,
  Resolver-Muster wie die Alert-Planner); der Screen sammelt Termine,
  Aufgabenzahl, Gebetszeiten, Medikamenten- und Timer-Zustand aus den
  bestehenden Diensten. Kein Wetter (offline nicht vorhanden).

---

## 5. Sicherheit, Datenschutz, Offline-Versprechen

- Kein Netzwerkzugriff beim Start; Manifest/Downloads nur auf explizite Nutzeraktion.
- Kein Cloud-LLM: Es gibt keinen Cloud-Fallback-Pfad in der App (der frühere Opt-in-Schalter wurde entfernt, weil dahinter kein Weg existierte); blockierte Modelle verweisen ausschließlich auf kleinere lokale Modelle.
- Downloads: HTTPS, SHA-256 vor Aktivierung, Größenprüfung, Pfad-Traversal-Schutz, Atomic Swap + Rollback.
- Kein Token-Logging; Token liegt im Android Keystore (`SecureTokenStore`, AES-Schlüssel im Keystore, nur IV + Ciphertext werden persistiert); ein Legacy-Token aus `app_settings` wird beim Start dorthin migriert (Runde 2, 2026-12-27: Doku an den Code-Stand angepasst).
- Content-DBs read-only; Nutzer-DB WAL + Checkpoint; Session-Checkpoints für Crash-Recovery.
- Keine Telemetrie, keine Analytics, keine Werbe-IDs.
- **Phase-4-Ausnahmen (Arbeitsauftrag 2026-12-29, alle Opt-in und ehrlich gekennzeichnet):** (a) Wetter-Widget im Briefing — standardmäßig AUS; wenn an, schlüsselfreie Open-Meteo-Abfrage nur für die Gebets-Koordinaten, Cache-first mit Altersangabe, offline ehrlich „nicht verfügbar" statt erfundener Werte. (b) Wechselkurs-Refresh im Rechner — nur auf ausdrücklichen Tipp, EZB-Tagesreferenzdatei, mit Datum + Quelle („ECB") gekennzeichnet; manuelle Kurse bleiben der Fallback; die UI sagt ausdrücklich, dass es keine Live-Handelskurse sind. (c) Qibla-Kompass — vollständig offline (Great-Circle + Gerätesensorik), Standortzugriff nur für Fix/Deklination; ohne Sensor/Standort ehrlicher statischer Richtwert bzw. Leerzustand, keine gefälschte Live-Nadel. Die Stadtsuche im Gebetsbereich ist ein **Offline**-GeoNames-Auszug (Asset, CC BY 4.0), kein Geocoding-Dienst.
- **Nutzer-DB Schema v7** (additiv zu v6): `finder_items.lang_code`, `reading_clips.chapter_title`, `book_chapters` (Kapitel-Titel aus dem Buchimport), `flashcards.card_kind` + `flashcard_daily_progress` (Audio-Karten + Tagesziele). Migrationen sind idempotent abgesichert (Spalten-/Tabellen-Guards), das Backup deckt die neuen Tabellen automatisch mit ab.

---

## 6. Lizenzen & Store-Hinweise (offen)

| Komponente | Lizenz / Status | To-do vor Release |
|---|---|---|
| Flutter/Dart, sqflite, crypto, http, archive, path_provider | BSD/MIT/Apache (pub.dev) | `LICENSE`-Liste generieren |
| llama.cpp | MIT | Native-Build-Lizenzdateien beilegen |
| whisper.cpp / Whisper-Modelle | MIT (Code), Modellgewichte: MIT/OpenAI | Modellkarten prüfen |
| Piper / Stimmen | Piper-Code MIT/GPL? (Projekt prüfen); **einzelne Stimmen haben unterschiedliche Lizenzen** (z. B. CC BY, non-commercial) | Jede der 38 Stimmen einzeln prüfen, Attribution in App |
| Gemma 4 E2B | Google Gemma Terms of Use | Nutzungsbedingungen, Prohibited Use Policy, Attribution |
| Qwen 3.5 GGUF | Apache-2.0 (laut HF-Metadaten) | Modellkarte + NOTICE |
| Rezepte (`recipes.db`) | Quellen in DB (`source_name`), teils CC BY-SA / TheMealDB / Wikibooks | Attribution, Share-Alike prüfen |
| Koran-Übersetzungen / Al-Afasy-Audio | Übersetzer-/Rechte-Inhaber unterschiedlich; Audio-Rechte separat | Schriftliche Freigabe/öffentliche Lizenz pro Rezitator/Übersetzung |
| KFGQPC-/Mushaf-Fonts | Lizenz prüfen | Font-Datei + Lizenz |
| App-Store | Digitale Inhalte/Abos nur über IAP; Kinder-/Religionsinhalte: Privacy-Policy, Data-Safety-Formular | Rechtliche Prüfung, Altersfreigabe |

**Store-Hinweis:** Keine Fernheilversprechen; Gesundheits-/Notfallfunktionen klar als „keine medizinische Beratung“ kennzeichnen. Notfall-SMS/Anruf benötigt Telefonie-Berechtigung und ist ohne Netz nicht möglich; die Karte bleibt offline lesbar.

---

## 7. Offene Punkte

Stand Runde 2, 2026-12-27 (Doku an den verifizierten Code-Stand angepasst;
erledigte Punkte sind als solche markiert statt gestrichen):

1. **Native Android-Binaries:** Die JNI-Anbindung ist vollständig implementiert
   (Module `:native_llama`/`:native_whisper`, dlopen-Fassade `liveflow_ai.cpp`,
   `NativeAi.kt` mit `NATIVE_UNAVAILABLE`-Fallback). Offen ist nur noch der
   eigentliche Build: Quellen per `tools/flutter/fetch_native_sources.ps1`
   (Pins llama.cpp `v1.2.0`, whisper.cpp `v1.9.6`) holen und Release-APK bauen
   (siehe `docs/flutter_native_ai.md`). OS-TTS/OS-STT funktionieren als Fallback,
   sofern Plugins/Berechtigungen vorhanden sind.
2. **Echte Geräte-Benchmarks:** RAM-Verbrauch, Latenz, Thermal, Akku, Soak-Tests auf realen Android-Geräten (4/6/8/12 GB) stehen aus; die Formel ist konservativ, aber nicht gemessen.
3. **Private-Repo-Downloads:** ✅ Token-Ablage ist erledigt (Android Keystore,
   `SecureTokenStore`, Legacy-Migration). Offen: für Produktion Mirror/
   öffentliches Release, damit Endnutzer kein Token brauchen.
4. **Hintergrund-Downloads:** ✅ Erledigt: Downloads laufen über einen
   Foreground-Service (`DownloadForegroundService` + `BackgroundDownloads`);
   WorkManager wird nicht eingesetzt.
5. **Audio-Player:** ✅ Erledigt: Mushaf-Audio läuft über den nativen
   `AudioPlayerController` (MethodChannel `com.fouaadai.liveflow/audio`).
   Offen sind nur die Al-Afasy-Audiodaten selbst (Archiv-Pack-Konzept:
   `docs/quran_audio_pack.md`).
6. **Lizenzen:** Übersicht in `docs/licenses_and_sources.md` (Runde 2);
   Piper-Stimmen, Koran-Audio/Übersetzungen, Rezeptquellen, Fonts und
   Gemma-Terms müssen vor Store-Einreichung geprüft werden.
7. **iOS/Desktop:** Architektur ist gekapselt, aber Plattformordner/Builds für iOS/macOS/Linux/Windows sind nicht angelegt; `sqflite_common_ffi` ist als Dev-Dependency vorhanden.
8. **Manifest-Hosting:** Standard-URL zeigt auf das private Repo; für Endnutzer muss ein öffentliches Manifest/Release oder ein Mirror konfiguriert werden.

---

## 8. Build- & Testbefehle

```powershell
# Flutter-App
cd app
flutter pub get
flutter analyze
flutter test
flutter build apk --debug

# Assets/Fixtures neu erzeugen (aus Repo-Root)
python tools/flutter/generate_assets.py

# Python-Kern unverändert prüfen (aus Repo-Root; eigener Temp-Ordner wegen Windows-Rechten)
$env:PYTHONUTF8='1'
python -m pytest -q -p no:cacheprovider -o addopts="" --basetemp="C:\Users\brain\AppData\Local\Temp\opencode\pytest-tmp"
```

PowerShell-Skripte (aus Repo-Root):

```powershell
./tools/flutter/test_all.ps1          # flutter analyze + flutter test + Python-pytest (1.482 Tests)
./tools/flutter/build_android.ps1     # APK bauen (debug/profile/release), Größe + SHA-256
./tools/flutter/release_android.ps1   # Tests + Release-APK + SHA256SUMS.txt in app/build/release-artifacts
```

Weitere Doku: [`app/README.md`](../app/README.md) (App-Übersicht, Funktionen, Tests,
Build, native Binaries), [`docs/flutter_release_checklist.md`](flutter_release_checklist.md)
(Release-Checkliste), [`CHANGELOG.md`](../CHANGELOG.md).

---

## 9. Quellen (Recherche)

- sqflite: <https://pub.dev/packages/sqflite>
- sqflite_common_ffi: <https://pub.dev/packages/sqflite_common_ffi>
- Drift: <https://drift.simonbinder.eu/>
- SQLite WAL: <https://www.sqlite.org/wal.html>
- SQLite PRAGMA: <https://www.sqlite.org/pragma.html>
- Flutter AppLifecycleListener: <https://api.flutter.dev/flutter/widgets/AppLifecycleListener-class.html>
- Flutter WidgetsBindingObserver: <https://api.flutter.dev/flutter/widgets/WidgetsBindingObserver-class.html>
- Android WorkManager: <https://developer.android.com/topic/libraries/architecture/workmanager>
- Android Background Tasks: <https://developer.android.com/develop/background-work/background-tasks>
- RFC 9110 (HTTP Semantics, Range/ETag): <https://www.rfc-editor.org/rfc/rfc9110.html>
- Dart http: <https://pub.dev/packages/http>
- Dart crypto: <https://pub.dev/packages/crypto>
- archive: <https://pub.dev/packages/archive>
- Flutter Platform Channels: <https://docs.flutter.dev/platform-integration/platform-channels>
- llama.cpp: <https://github.com/ggml-org/llama.cpp>
- whisper.cpp: <https://github.com/ggml-org/whisper.cpp>
- Piper: <https://github.com/OHF-Voice/piper1-gpl>
- Android ActivityManager.MemoryInfo: <https://developer.android.com/reference/android/app/ActivityManager.MemoryInfo>
- Android StatFs: <https://developer.android.com/reference/android/os/StatFs>
- Android BatteryManager: <https://developer.android.com/reference/android/os/BatteryManager>
- Android PowerManager: <https://developer.android.com/reference/android/os/PowerManager>
- flutter_tts: <https://pub.dev/packages/flutter_tts>
- speech_to_text: <https://pub.dev/packages/speech_to_text>
- HuggingFace Qwen3.5 GGUF: <https://huggingface.co/unsloth/Qwen3.5-0.8B-GGUF>, <https://huggingface.co/unsloth/Qwen3.5-2B-GGUF>, <https://huggingface.co/unsloth/Qwen3.5-4B-GGUF>
