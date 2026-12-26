# LiveFlow – Offline-First Flutter-App (Android)

Private, offline-first KI-Begleiter-App für Android (Flutter 3.41.8 / Dart 3.11.5,
Paket `liveflow`, Application-ID `com.fouaadai.liveflow`). Die App startet sofort
ohne Netz; die großen Inhalte (Modelle, Datenbanken, Stimmen) werden **nicht** in die
APK gebacken, sondern manifestgesteuert aus dem GitHub-Release `assets-v1`
nachgeladen. Der Python-Kern des Repos (`core/`, `modules/`, `ui/server.py`) bleibt
unangetastet.

- Architektur, Recherche, Lizenzen, offene Punkte: [`../docs/flutter_app_architecture.md`](../docs/flutter_app_architecture.md)
- Manifest-Schema: [`../docs/pack_manifest_schema.json`](../docs/pack_manifest_schema.json)
- Release-Checkliste: [`../docs/flutter_release_checklist.md`](../docs/flutter_release_checklist.md)
- Changelog: [`../CHANGELOG.md`](../CHANGELOG.md)

## Schnellstart

```powershell
cd app
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
```

Toolchain (verifiziert): Flutter 3.41.8, Dart 3.11.5, Android SDK 37, Build-Tools 37,
NDK 28.2.13676358, OpenJDK 21; Android `minSdk 24`, `targetSdk 36`, `compileSdk` aus
Flutter-Default. Die Paketversionen in `pubspec.yaml` sind exakt gepinnt (neuere
`sqflite`-/`path_provider`-/`speech_to_text`-Versionen verlangen Dart 3.12+).

Skripte (aus dem Repo-Root, PowerShell 7+):

```powershell
./tools/flutter/test_all.ps1          # flutter analyze + flutter test + Python-pytest (1.482 Tests)
./tools/flutter/build_android.ps1     # Debug-APK + Größe/SHA-256
./tools/flutter/release_android.ps1   # Tests + Release-APK nach app/build/release-artifacts + SHA256SUMS.txt
```

Assets und Fixtures werden deterministisch aus dem Python-Kern erzeugt:

```powershell
python tools/flutter/generate_assets.py
```

Der Generator erzeugt `assets/data/{i18n,intents,model_registry,liveflow_manifest}.json`
sowie die Test-Fixtures unter `test/fixtures/`. App-Texte (en/de) werden in
`tools/flutter/generate_assets.py` (`APP_EN`/`APP_DE`) gepflegt.

## Funktionen

| Bereich | Umsetzung |
|---|---|
| Onboarding | 4 Schritte (Sprache, Design/Schriftgröße, Blind-First, Abschluss), vollständig offline |
| i18n | 40 Sprachen, 586 Keys, RTL (`ar`, `he`, `fa`, `ur`), Fallback exakt → Familie → `en` → Key |
| Themes | Hell, Dunkel, Auto, High-Contrast; Schriftgrößen normal/groß/XL; Leselineal; Untertitel |
| Start | Begrüßung, Geräte-Status (RAM/Speicher/Akku/Thermal), aktives Modell, Modul-Kacheln, Sprachassistent |
| Modelle | Registry (Qwen3.5 0.8B/2B/4B, Gemma 4 E2B), RAM-Ampel, Fallback-Vorschlag, Download/Aktivierung |
| Updates | Remote-Manifest mit ETag/304, Diff pro Kanal, Changelog, Größe, Kompatibilität, Installieren/Pause/Abbruch |
| Speicher | Installierte Packs, Cache leeren, Packs löschen, Belegung |
| Einstellungen | Sprache, Theme, Schriftgröße, Blind-First, Untertitel, Leselineal, Cloud-Opt-in, Manifest-URL, GitHub-Token |
| Module | Rezepte, Mushaf/Afasy, Kinder, Scribe, Notfall, Briefing – offline aus lokalen DBs |
| Sprache | FastRouter (38 Intents/105 Patterns, Python-Parität) + OS-TTS/OS-STT-Fallback, LLM nur wenn aktiv |

## Architektur (Kurzüberblick)

```
lib/
  main.dart / app.dart     Bootstrap, AppScope, MaterialApp, Themes, Directionality, Lifecycle
  core/
    i18n/                  LiveFlowI18n (Asset-JSON, Fallback, RTL)
    theme/                 AppTheme (Light/Dark/High-Contrast)
    settings/              AppSettings, SettingsController, Db-/Memory-Store
    db/                    AppDatabase (WAL, Migrationen), ContentRepository (read-only)
    lifecycle/             LifecycleCoordinator + AppLifecycleListener
    device/                DeviceProbe (MethodChannel + Fallback)
    models/                ModelRegistry, ModelCompatibilityEngine
    download/              DownloadControl/Manager, PackManifest, PackInstaller, TarExtractor
    update/                UpdateService (ETag/304), UpdateEngine (Diff/Plan)
    runtime/               ResourceArbiter, ModelLifecycleManager, FastRouter, NativeAiBridge,
                           TtsBackend/SttBackend, VoicePipeline
    services/              AppServices (Composition Root, Bootstrap, Install/Delete, Shutdown)
  features/                onboarding, shell, home, models, updates, storage, settings,
                           recipes, mushaf, kids, scribe, emergency, briefing, voice
```

### Datenverzeichnis

`getApplicationDocumentsDirectory()/liveflow`:

```
liveflow.db                  beschreibbare Nutzer-DB (SQLite, WAL, Schema v2)
databases/                   read-only Content-DBs: recipes.db, sacred_islam.db, kids_learn.db
models/llm/                  GGUF-Modelle
models/whisper/              ggml-*.bin
models/piper/<lang>/         ONNX-Stimmen
.staging/                    temporäre Downloads/Entpackung (wird aufgeräumt)
.backup/                     Atomic-Swap-Backups (nur während Installation)
```

### RAM-Check & Modell-Kompatibilität

`ModelCompatibilityEngine` (`lib/core/models/model_compatibility.dart`) rechnet konservativ:

```
benötigter RAM = file_size_mb · 1,05            (Gewichte + 5 % Overhead)
               + ctx · kv_bytes_per_token        (KV-Cache)
               + runtime_overhead_mb             (Runtime)
               + os_audio_buffer_mb              (OS/Audio-Puffer)
benötigter Speicher = file_size_mb · 1,25 + 256 MB
```

Ergebnis pro Modell: **grün** (frei ≥ benötigt), **gelb** (frei ≥ `min_free_ram_mb`,
aber unter der Formel – „knapp"), **rot** (zu groß). Bei Rot/Gelb schlägt die Engine das
größte passende kleinere Modell vor (`fallbackModelId`). Der Cloud-/Hub-Hinweis erscheint
nur, wenn `cloudFallbackOptIn` in den Einstellungen aktiv ist – es wird nie automatisch
eine Cloud aufgerufen. Die Aufschlüsselung ist im Modell-Tab aufklappbar.

### On-Demand-Lifecycle

- `ResourceArbiter` (`lib/core/runtime/resource_arbiter.dart`): Future-Mutex; vor dem
  Laden einer Ressource (`llm`, `stt`, `tts`, `audio`) wird die aktive Ressource entladen.
  Nur eine Ressource ist gleichzeitig geladen.
- `ModelLifecycleManager.onModuleChanged(moduleId)` entlädt alles, was das Zielmodul
  nicht braucht (z. B. `mushaf` → TTS/Audio, `scribe` → STT+LLM, `recipes` → LLM).
- `LifecycleCoordinator` reagiert auf `AppLifecycleListener` (`pause`/`detach`/`exit`):
  Session-Checkpoint, Worker stoppen, `ResourceArbiter.releaseAll()`, WAL-Checkpoint
  (`PRAGMA wal_checkpoint(TRUNCATE)`), DB schließen; Event `lifecycle.pause` bzw.
  `lifecycle.shutdown` landet in `app_events`.

### Download- & Update-Flow (GitHub)

1. **Prüfen:** `UpdateService.fetchManifest(url, etag)` sendet `If-None-Match`; `304` →
   „unverändert", sonst Manifest parsen, ETag + `remote_manifest` in `update_state`
   cachen. `UpdateEngine.diff()` vergleicht pro Pack `version` und `channel_versions`
   (Kanäle `manifest`, `models`, `databases`, `packs`) und prüft RAM/Speicher.
2. **Installieren:** `PackInstaller.install(pack)` lädt alle Archive/Dateien in
   `.staging/…` (Mehrteiler werden zusammengesetzt), extrahiert gestreamt (Tar mit
   SHA-256 on the fly, ZIP über `archive`), prüft Größe, `SHA256SUMS`/`sha256` und
   tauscht atomar gegen das Ziel (Backup in `.backup/`); bei jedem Fehler Rollback und
   Staging-Cleanup. Danach Eintrag in `installed_packs`/`update_state`.
3. **Resume/Pause/Abbruch:** HTTP `Range: bytes=N-` + `.part`-Datei; Pause behält die
   `.part`-Datei, Abbruch löscht sie; pro URL werden Mirror der Reihe nach versucht.
4. **Repo privat:** `FouaadAI/LiveFlow-Board` ist privat. Release-URLs brauchen einen
   GitHub-Token (Einstellungen → GitHub-Token), der als `Authorization: Bearer …`
   mitgeschickt wird. Ohne Token gibt es 401/404 und eine klare Fehlermeldung; für
   Endnutzer ist ein öffentliches Release/ein Mirror empfohlen.
5. **Content-DBs:** `databases/*.db` werden read-only geöffnet (`query_only=ON`); die
   Nutzer-DB `liveflow.db` wird nie durch ein Content-Pack ersetzt, sondern nur per
   App-Migration aktualisiert.

### Native Bridges

`android/app/src/main/kotlin/com/fouaadai/liveflow/MainActivity.kt`:

- `com.fouaadai.liveflow/device` – `getDeviceSpecs` liefert RAM/Speicher/Akku/Thermal
  für `DeviceProbe`.
- `com.fouaadai.liveflow/ai` – Stub: `runtimeStatus` liefert `available=false`,
  `reason=NATIVE_UNAVAILABLE`; alle anderen Methoden werfen `NATIVE_UNAVAILABLE`.
  Die JNI-Bibliothek `libliveflow_ai.so` (llama.cpp, whisper.cpp, Piper) ist der
  bewusst offene Punkt. OS-TTS (`flutter_tts`) und OS-STT (`speech_to_text`) sind
  als Fallback eingebunden.

Manifest-Berechtigungen: `INTERNET`, `ACCESS_NETWORK_STATE`, `RECORD_AUDIO`; `<queries>`
für `TTS_SERVICE` und `RecognitionService`.

## Tests

```powershell
cd app
flutter test
flutter test test/widget_test.dart
flutter test test/app_services_test.dart test/pack_installer_test.dart
```

Aktuell: **124 Tests** in 14 Dateien, `flutter analyze` ohne Befunde. Hinweise:

- Datenbank-/Download-Tests nutzen `sqflite_common_ffi` und einen echten lokalen
  HTTP-Server (`test/test_helpers.dart` → `LocalFileServer` mit Range/206-Unterstützung).
- `test/app_services_test.dart` setzt `HttpOverrides.global = null`, weil das
  Flutter-Test-Binding sonst jeden echten HTTP-Request mit 400 beantwortet.
- Widget-Tests vermeiden `pumpAndSettle` (Spinner im `IndexedStack` würde nie
  settlen) und nutzen `pumpFrames`/`settleReal` mit `tester.runAsync`.
- Python-Regression (aus dem Repo-Root, eigener Temp-Ordner wegen Windows-Rechten):

  ```powershell
  $env:PYTHONUTF8='1'
  python -m pytest -q -p no:cacheprovider -o addopts="" --basetemp="C:\Users\brain\AppData\Local\Temp\opencode\pytest-tmp"
  ```

  Erwartet: **1.482 passed**.

## Build & Release

```powershell
# Debug-APK (mit Debug-Key, wie Flutter-Template)
./tools/flutter/build_android.ps1

# Release-APK(s) inkl. SHA256SUMS.txt unter app/build/release-artifacts/
./tools/flutter/release_android.ps1 -Version 1.0.0 -BuildNumber 1
./tools/flutter/release_android.ps1 -SplitPerAbi

# Alles inkl. Assets-Neuerzeugung und Tests
./tools/flutter/release_android.ps1 -GenerateAssets
```

- `flutter build apk --debug` wurde auf dem Host verifiziert
  (`build/app/outputs/flutter-apk/app-debug.apk`).
- Release-Builds nutzen im Flutter-Template noch `signingConfigs.debug` – vor einer
  Store-Einreichung muss ein Produktions-Keystore in
  `android/app/build.gradle.kts` hinterlegt werden (nicht ins Repo committen).
- `android/gradle.properties` setzt `kotlin.incremental=false`, weil Pub-Cache (`C:`)
  und Projekt (`D:`) auf unterschiedlichen Laufwerken liegen und Kotlins inkrementelle
  Caches sonst mit „different roots" fehlschlagen.
- Build-Artefakte unter `build/` sind per `.gitignore` ausgeschlossen.

## Native Binaries bauen (offen)

1. llama.cpp (`llama-server`/`llama-library`), whisper.cpp und Piper für
   `arm64-v8a` (optional `armeabi-v7a`, `x86_64`) mit dem NDK 28.2 bauen.
2. Als `jniLibs/<abi>/libliveflow_ai.so` (oder getrennte `.so`s) ablegen und in
   `MainActivity.kt` an den Kanal `com.fouaadai.liveflow/ai` anbinden:
   `runtimeStatus`, `loadLlm`, `chat`, `unloadLlm`, `loadStt`, `transcribe`,
   `unloadStt`, `loadTts`, `synthesize`, `unloadTts` (Signaturen siehe
   `lib/core/runtime/native_ai_bridge.dart`).
3. Lizenzen (llama.cpp MIT, whisper.cpp MIT, Piper/Stimmen separat) beilegen.

## Offene Punkte

Siehe [`../docs/flutter_app_architecture.md`](../docs/flutter_app_architecture.md),
Abschnitt 7, und [`../docs/flutter_release_checklist.md`](../docs/flutter_release_checklist.md).
Kurz: native Binaries, echte Geräte-Benchmarks, Produktions-Keystore,
Lizenzprüfung von Stimmen/Übersetzungen/Rezepten/Fonts, öffentliches Manifest-Hosting,
Hintergrund-Downloads, Mushaf-Audio-Player, iOS/Desktop-Builds.
