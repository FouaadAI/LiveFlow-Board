# LiveFlow Flutter App – Release-Checkliste

Stand: 2026-12-26 · App-Version `1.0.0+1` · Zielplattform Android (minSdk 24, targetSdk 36)

Diese Checkliste gilt für jedes Release der Flutter-App (`app/`). Der Python-Kern
(`core/`, `modules/`, `ui/server.py`) wird davon nicht berührt und muss unverändert
grün bleiben (1.482 Tests).

## 1. Vor dem Build (Code & Assets)

- [ ] Arbeitsbaum ist sauber bzw. alle Änderungen sind bewusst committet (`git status`).
- [ ] Version in `app/pubspec.yaml` gesetzt (`version: X.Y.Z+N`, `N` monoton erhöhen).
- [ ] Generierte Assets/Fixtures sind aktuell und deterministisch:
      `python tools/flutter/generate_assets.py` → danach keine Diffs unter
      `app/assets/` oder `app/test/fixtures/`.
- [ ] `app/assets/data/liveflow_manifest.json`: `manifest_version`, Pack-Versionen,
      Größen, SHA-256 und `download_urls` zeigen auf das richtige Release/die richtige Quelle.
- [ ] `model_registry.json`: Größen/Hashes der Modelle gegen die Release-Quelle geprüft
      (Qwen über HuggingFace, Gemma aus dem Release-Asset).
- [ ] Neue i18n-Keys in `tools/flutter/generate_assets.py` (`APP_EN`/`APP_DE`) ergänzt und
      neu generiert (Fallback-Kette exakt → Familie → `en` → Key bleibt erhalten).
- [ ] `docs/pack_manifest_schema.json` passt zum Manifest-Schema (`schema_version: 1`).

## 2. Verifikation

- [ ] `./tools/flutter/test_all.ps1` erfolgreich:
      - `flutter analyze` → „No issues found!"
      - `flutter test` → alle Tests grün (aktuell 124)
      - `python -m pytest -q` → 1.482 passed (mit `--basetemp`)
- [ ] Bei Änderungen an `core/fast_router.py` oder `modules/i18n.py`: Paritätstests in
      `app/test/fast_router_test.dart` / `i18n_test.dart` prüfen (Python hat Vorrang).
- [ ] Android-Build baut sauber:
      - `./tools/flutter/build_android.ps1 -Mode debug`
      - `./tools/flutter/build_android.ps1 -Mode release -OutDir app/build/release-artifacts`

## 3. Signierung & Store-Paket

- [ ] Produktions-Keystore anlegen/verwahren (nicht ins Repo; `key.properties` und
      `*.jks` sind lokal) und in `app/android/app/build.gradle.kts` statt der
      Debug-Signierung eintragen. **Aktuell nutzt der Release-Build noch den Debug-Key
      (Flutter-Template) – so nicht store-tauglich.**
- [ ] `flutter build appbundle --release` für Google Play (AAB) bzw. `--split-per-abi`
      für kleinere APKs.
- [ ] `SHA256SUMS.txt` zum Build-Ordner mitliefern (wird von `build_android.ps1` erzeugt).
- [ ] `AndroidManifest.xml` prüfen: Berechtigungen (`INTERNET`, `ACCESS_NETWORK_STATE`,
      `RECORD_AUDIO`), Label `LiveFlow`, `<queries>` für TTS/Recognition.
- [ ] Proguard/R8-Regeln prüfen (Flutter-Defaults; Release-Build mit Shrinking testen).

## 4. Funktionstest auf echten Geräten

Getestet mit Fakes/FFI (Windows-Host), **nicht** auf Hardware. Vor Release auf realen
Geräten (4 / 6 / 8 / 12 GB RAM, Android 24–36) prüfen:

- [ ] Kaltstart ohne Netz: Onboarding (4 Schritte), Sprache/Theme/Blind-First, danach Shell.
- [ ] 40 Sprachen & RTL (`ar`, `he`, `fa`, `ur`): Navigation, Leselineal, Untertitel-Einstellungen.
- [ ] RAM-Anzeige (echter `DeviceProbe`-Wert via MethodChannel / Fallback) und Ampeln
      im Modell-Tab; Cloud-Fallback-Hinweis nur mit Opt-in.
- [ ] Download eines Packs vom Release: Fortschritt, Pause, Fortsetzen (Range), Abbruch
      (Cleanup), Mirror-Fallback, Checksum-Fehler → Rollback, Neustart mitten im Download.
- [ ] Update-Prüfung gegen Remote-Manifest: ETag/304, Changelog, Größe, Speicher-/RAM-Check,
      Kanäle `manifest` / `models` / `databases` / `packs`, „Alle installieren".
- [ ] Modulwechsel (Sprache ↔ Rezepte ↔ Mushaf ↔ Kinder ↔ Scribe): Unload des aktiven
      Modells/Services, keine parallelen Ladevorgänge, kein Speicherleck im Logcat.
- [ ] App schließen/wiederherstellen (Home-Button, Prozess-Kill): Session-Checkpoint,
      WAL-Checkpoint, kein Datenverlust; aktives Modell wird nicht ungefragt neu geladen.
- [ ] OS-TTS/OS-STT-Fallback inkl. Mikrofon-Berechtigung (`RECORD_AUDIO`).
- [ ] Speicher-Tab: Größen, Cache leeren, Pack löschen (inkl. Content-DB-Handles).
- [ ] Inhaltsmodule offline: Rezepte, Mushaf, Kinder, Scribe, Notfall, Briefing.

## 5. Native Binaries

Stand Runde 2, 2026-12-27: Die JNI-Anbindung ist implementiert (Module
`:native_llama`/`:native_whisper`, dlopen-Fassade `liveflow_ai.cpp`,
`NativeAi.kt`); es fehlen nur die gebauten Bibliotheken. Ablauf in
`docs/flutter_native_ai.md`.

- [ ] Quellen holen: `tools\flutter\fetch_native_sources.ps1` ausführen
      (llama.cpp `v1.2.0`, whisper.cpp `v1.9.6` → `app/android/third_party/`).
- [ ] Release-Build baut `libliveflow_llama.so` + `libliveflow_whisper.so`
      (arm64-v8a; NDK 28.2.13676358, CMake 3.22.1) über die Gradle-Module mit;
      kein manuelles Ablegen unter `jniLibs/` nötig.
- [ ] Auf Gerät prüfen: Bridge meldet nicht mehr `NATIVE_UNAVAILABLE`,
      LLM-Chat und Whisper-Transkription laufen lokal.
- [ ] Ohne die Bibliotheken meldet die Bridge `NATIVE_UNAVAILABLE`; die App bleibt
      funktionsfähig (FastRouter + OS-TTS/OS-STT), lokale LLM/STT sind dann nicht verfügbar.
- [ ] Lizenzen der Binaries (llama.cpp MIT, whisper.cpp MIT, Piper/Stimmen separat) beilegen.

## 6. Lizenzen, Datenschutz, Store-Hinweise

- [ ] Drittlizenzen sammeln (`LICENSE`-Liste der Pub-Pakete + Modelle + Datenquellen);
      Details in `docs/flutter_app_architecture.md`, Abschnitt 6.
- [ ] Piper-Stimmen (38), Koran-Übersetzungen/Audio, Rezeptquellen, Mushaf-Fonts,
      Gemma Terms of Use einzeln geprüft und attributed.
- [ ] Datenschutzerklärung + Data-Safety-Formular (keine Telemetrie, keine Analytics,
      keine Werbe-IDs, kein Cloud-LLM ohne Opt-in).
- [ ] Medizinischer/Notfall-Hinweis („keine medizinische Beratung", Notruf nur mit Netz).
- [ ] Keine Fernheilversprechen; Kinder-/Religionsinhalte store-konform kennzeichnen.

## 7. Hosting & Zugänge

- [ ] Manifest-/Asset-Hosting für Endnutzer klären: Das Repo `FouaadAI/LiveFlow-Board`
      ist **privat**. Endnutzer brauchen entweder ein öffentliches Release/einen Mirror
      oder die App liefert mit Token (Settings → GitHub-Token) aus – für Produktion ist
      ein öffentliches Manifest/Release bzw. ein eigener Mirror empfohlen.
- [ ] Standard-Manifest-URL (`manifestUrl` in den Settings) zeigt auf das richtige Release.
- [x] GitHub-Token liegt im Android Keystore (`SecureTokenStore`; Legacy-Token aus
      `app_settings` wird migriert) – erledigt, Stand Runde 2, 2026-12-27.
      Für Produktion trotzdem Mirror ohne Token erwägen.

## 8. Veröffentlichung & Nachbereitung

- [ ] Git-Tag setzen (z. B. `flutter-app-v1.0.0`) und pushen.
- [ ] Release-Notes aus `CHANGELOG.md` übernehmen.
- [ ] APK/AAB + `SHA256SUMS.txt` als Release-Asset anhängen (oder im Store hochladen).
- [ ] `CHANGELOG.md` fortschreiben (neuer Abschnitt „Unreleased").
- [ ] Smoke-Test der veröffentlichten Artefakte (Installation auf frischem Gerät,
      Onboarding, Update-Check).
