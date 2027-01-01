# Desktop-Modul-Matrix — LiveFlow Board auf Windows

Stand: 2027-01-01 (Desktop-Erweiterung Phase 1) · Grundlage: Inventar
des App-Codes (`app/lib/features/`, `app/lib/core/`), Fouaads GO vom
2027-01-01: **Der volle Bestand geht auf Windows mit — kein „Desktop
light", kein Modul wird still gestrichen.**

## Status-Legende

| Status | Bedeutung |
|---|---|
| **Übernommen** | Reiner Dart-Code / gleicher Codepfad — läuft auf Windows ohne Änderung |
| **Übernommen \*** | Plugin mit Windows-Implementierung — Laufzeitbeweis ist ein Laptop-Schritt (Phase-1-Bericht) |
| **Ersatz benannt** | Android-nativ gebunden; der Desktop-Ersatz ist benannt (mit Phase), bis dahin ehrlich ohne diese Teilfunktion |
| **Ehrlich degradiert** | Funktion läuft auf Windows eingeschränkt — sichtbar so benannt, kein Fake |

## Feature-Bereiche (Screens & Dienste)

| Bereich | Inhalt (Code) | Windows | Plattformbindung / Ersatz |
|---|---|---|---|
| Shell & Navigation | `features/shell`, `features/home` | Übernommen | — |
| Onboarding | `features/onboarding` (inkl. Sprachpack-Schritt) | Übernommen | Pack-Downloads laufen über denselben Dart-Pfad |
| Mushaf (Quran) | `features/mushaf`, Content-DBs, Lesezeichen, Sleep-Timer | Übernommen | — |
| Quran-Audio | `QuranAudioService`, `MushafAudioController`, Audio-Segment-Cache | **Ersatz benannt** | Wiedergabe-Backend ist Android-nativ (`core/audio/`); Ersatz: Media-Foundation-Backend im Windows-Runner (eigene Phase). Bis dahin unter Windows keine Wiedergabe — ehrlich so ausgewiesen |
| Adhkar | `features/adhkar` (267 Einträge, Zähler, Vorlesen) | Übernommen | Vorlesen hängt am TTS-Pfad (s. Sprache) |
| Gebet & Qibla | `features/prayer`, `PrayerService`, `Qibla`-Berechnung | Übernommen | Kompass-Sensor (`CompassPort`, Android `TYPE_ROTATION_VECTOR`) existiert auf dem Laptop nicht → ehrlicher statischer Peilwert aus gespeicherten Koordinaten (dafür gebauter Zustand), **keine** animierte Fake-Nadel |
| Briefing & Kalender | `features/briefing` (Briefing, Listen/Ereignisse), `BriefingComposer` | Übernommen | Optionales Wetter bleibt nutzeraktiviert wie auf Android |
| Scheduler & Erinnerungen | `ReminderScheduler`, `NotificationScheduler` (Gebet, Medikamente, Kalender, Timer) | **Ehrlich degradiert \*** | Planungslogik ist Dart; die Zustellung (`flutter_local_notifications`) hat eine Windows-Implementierung, aber kein AlarmManager-Äquivalent: Exakte Hintergrund-Alarme sind nicht gleichwertig. Solange die App im Tray läuft, feuern Erinnerungen in der App |
| Gesundheit | `features/health`, `HealthService` (Medikamente, Bestätigungs-Flow) | Übernommen | Erinnerungen s. Scheduler |
| Kids | `features/kids` (Bereich, Malen, Galerie, Eltern-PIN) | Übernommen | Alphabet-Vorlesen hängt am TTS-Pfad |
| Tagebuch / Notizen | `features/diary`, `DiaryService` | Übernommen | Diktat hängt am STT-Pfad |
| Scribe | `features/scribe` (Notizen, Pins, Werkzeuge) | Übernommen | Diktat hängt am STT-Pfad |
| Finder | `features/finder`, `QuickFinder` (eigener Store, Schema v6/v7) | Übernommen | — |
| Lernkarten | `features/flashcards`, `FlashcardService` | Übernommen | Audio-Karten hängen am Audio-Pfad |
| Notfall | `features/emergency`, `EmergencyInfo` | **Ehrlich degradiert** | `PhoneDialer` ist ein Android-Intent (`ACTION_DIAL`); Windows kann nicht wählen → Nummern werden angezeigt. Kein Fake-Wählversuch |
| Rezepte | `features/recipes`, Content-DB, Einkaufslisten-Ableitung | Übernommen | Sprachpacks wie auf Android (eigene Pack-IDs) |
| Reader | `features/reader`, `ReaderService`, EPUB/TXT/MD-Import | Übernommen \* | Datei-Import per `file_picker` (Windows-Implementierung vorhanden) |
| Chat | `features/chat`, `ChatEngine`, Verlauf in der User-DB | **Ersatz benannt** | Erzeugung läuft über die `NativeAiBridge` (llama.cpp per Android-JNI). Ersatz nach D2: llama.cpp im Windows-Runner hinter derselben Bridge-Schnittstelle (eigene Phase). Bis dahin unter Windows ehrlich kein lokales Modell |
| Sprache (Voice) | `features/voice`, `FastRouter`, `IntentExecutor`, `VoicePipeline` | Teilweise übernommen | Routing/Executor sind Dart (übernommen). **STT:** Whisper ist Android-JNI → Ersatz whisper.cpp im Runner (eigene Phase); Geräte-STT (`speech_to_text`) Windows-Unterstützung ist pluginabhängig \*. **TTS:** Piper ist Android-JNI → Ersatz benannt (Piper im Runner, eigene Phase); Geräte-TTS (`flutter_tts`) hat eine Windows-Implementierung \* |
| Modelle | `features/models`, `ModelRegistry`, `ModelLifecycleManager`, `ResourceArbiter` | Übernommen | Verwaltung/Downloads sind Dart; die native Ausführung hängt an der Bridge (s. Chat). Der Arbiter bleibt die alleinige Compute-Instanz (D2) und wird um Daemon-Ressourcen erweitert (Phase 4) |
| Einstellungen | `features/settings`, `SettingsController`, `AppSettings` | Übernommen | s. Token-Store unten |
| Token-Store | `SecureTokenStore` (GitHub-Token) | **Ehrlich degradiert** | Android-Keystore existiert nicht; die Klasse fällt per eigener Doku auf Memory-only zurück → Token wird unter Windows nicht persistiert. Ersatz benannt: DPAPI-/Credential-Manager-Store (spätere Phase) |
| Speicher | `features/storage` (Pack-Integrität, Belegung) | Übernommen | `path_provider` unterstützt Windows |
| Updates | `features/updates`, `UpdateService`/`UpdateEngine` | Übernommen | Gleicher Manifest-/Download-Pfad |
| Senior-Start | `features/senior`, `SeniorModeService` | Übernommen | Medikamenten-Bestätigung wie auf Android |
| Schnellnotizen & Rechner | `features/quick_notes_calc` | Übernommen | Währungsraten nur per explizitem Abruf wie auf Android |
| Gemeinsame Widgets | `features/common` (Timer-Status, Coverage-Badges) | Übernommen | — |
| Geräte-Probe | `DeviceProbe` (MethodChannel, Android) | **Ersatz benannt** | Keine Android-Spezifikationen unter Windows; die Kompatibilitäts-Engine arbeitet bis zum Ersatz mit konservativen Defaults. Ersatz: Desktop-Probe (Daemon-`system_info` ab Phase 3 / Runner-Werte) |
| PanicStop | `PanicStop`-Registry (TTS/STT/Media + neu: `daemon`) | Übernommen | Daemon-Komponente wird auf Windows registriert (D4) |
| **Desktop (NEU)** | `features/desktop`, `core/daemon`, `windows/`-Runner, `desktop_daemon/` | Neu in Phase 1 | Tray, Close-to-Tray, globaler Hotkey, Single-Instance-Mutex, Daemon-Lebenszyklus — Vertrag in `docs/liveflow_desktop_daemon.md` |

## Domain-Grenzen (Events & Queues)

Jede Domain trägt ihr Tag in der Event-Hülle
(`desktop_daemon/contracts/event_envelope.schema.json`) und bekommt
eigene Grenzen/Warteschlangen, damit ein Fehler in einer Domain keine
andere mitreißt. Der zentrale `ResourceArbiter` der App steuert die
Compute-Slots und die Degradations-Stufen 0–3.

| Domain-Tag | Zugeordnete Bereiche |
|---|---|
| `quran` | Mushaf, Adhkar, Quran-Audio |
| `health` | Gesundheit, Medikamenten-Erinnerungen |
| `kids` | Kids-Bereich |
| `notes` | Tagebuch, Scribe, Schnellnotizen, Reader |
| `calendar` | Briefing-Ereignisse, Scheduler |
| `live_show` | Senior-Start, Briefing, Home (die Show-Oberflächen; kein eigenes Feature-Verzeichnis) |
| `vision` | Daemon-Lanes A/B/C (Phase 2/4) |
| `tools` | Daemon-Tool-Registry (Phase 3) |
| `system` | Daemon-/Supervisor-Lebenszyklus selbst |

Bereiche ohne eigenes Tag (Rezepte, Chat, Finder, Lernkarten) lösen in
v1 keine Daemon-Events aus; das Tag-Set ist der Vertrag für
Daemon-Events, keine zweite Modul-Taxonomie.

## Zusammenfassung der offenen Desktop-Punkte

1. **Native KI unter Windows** (LLM/STT/Piper/Audio-Wiedergabe) braucht
   den Runner-seitigen Engine-Bau — eigene Phase(n), in dieser Matrix
   überall als „Ersatz benannt" markiert, nirgends vorgetäuscht.
2. **Exakte Hintergrund-Alarme** sind unter Windows nicht gleichwertig
   zu Android; Tray-residente In-App-Erinnerungen sind der ehrliche
   Stand, bis ein späterer Schritt mehr beweist.
3. **Token-Persistenz** unter Windows erst mit dem DPAPI-Store.
4. Alle mit \* markierten Plugins werden beim ersten Laptop-Lauf der
   Windows-App verifiziert; was dort nicht trägt, wandert in dieser
   Matrix auf „Ersatz benannt" statt still zu brechen.
