# Changelog

Alle nennenswerten Änderungen an LiveFlow Board / LiveFlow OS.
Format orientiert an [Keep a Changelog](https://keepachangelog.com/de/1.1.0/),
Versionierung nach [SemVer](https://semver.org/lang/de/).

## [Unreleased]

Windows-Desktop-Erweiterung Phase 2: Lane A (Kamera) + Lane B (Bildschirm/ROI) – 2027-01-01:

- **Lane A im Daemon:** Kamera-Capture (OpenCV) in einen
  Drop-oldest-Ringpuffer (nur RAM), YOLO-n/s-ONNX-Inferenz hinter
  einem Adapter (OpenVINO bevorzugt, ONNX-Runtime-Fallback;
  Modell = Download-Asset, nicht im Repo), IoU-Tracker mit stabilen
  Track-IDs, Richtung (`left|center|right` mit Hysterese) +
  Distanzband (`near|mid|far`), 5-s-Cooldown pro Track,
  `camera.detection`-Events (Domain `vision`) über den neuen
  WebSocket-Kanal `/v1/events`. Kamera **Default aus** (D4): Start
  nur per explizitem App-Befehl, permanenter Indikator in
  Status/Tray/Panel, Frames werden **nie** auf Disk geschrieben
  (per Test bewiesen), Metadaten-Historie nur per Opt-in-Flag.
- **Lane B im Daemon:** On-demand-Bildschirm/ROI-Capture (mss),
  SHA-256-Raster-Cache (SQLite, LRU 500/TTL 30 Tage, speichert nur
  Ergebnisse), OCR-first mit RapidOCR-ONNX als Default-Adapter
  (Windows-OCR ehrlich als nicht erreichbar gemeldet), VLM nur als
  deaktivierter Stub mit hartem Timeout (D5). Einzel-Worker mit
  Latest-wins-`busy`-Antwort statt Warteschlangen-Stau.
- **Ehrliche Degradation:** Der Daemon-Kern bleibt stdlib-only;
  die Vision-Pakete sind ein exakt gepinntes optionales Extra und
  werden lazy importiert — ohne sie startet der Daemon und meldet
  die Lanes als `unavailable` mit Grund.
- **App-Seite:** `DaemonClient` um Lane-Methoden +
  WebSocket-Events erweitert; `DaemonSupervisor.panicStop()`
  schneidet die Lanes per `/v1/panic` **vor** dem Daemon-Shutdown
  (in `AppServices.panicStopAll` verdrahtet); Vision-Panel in den
  Einstellungen (nur Windows), Tray zeigt den Kamera-Zustand inkl.
  „Kamera stoppen". Neue Verträge in `desktop_daemon/contracts/`
  (camera.detection, Lane-Zustände, Screen-Query), beidseitig
  getestet. Benchmark-Harness `desktop_daemon/tools/bench_lanes.py`
  für die Laptop-Messung (FPS/OCR/Cache/RAM).

Windows-Desktop-Erweiterung Phase 1: Desktop-Gerüst + Daemon-Skelett – 2027-01-01:

- **Windows-Runner für `app/`** (neue Plattform, Android unverändert):
  Single-Instance-Mutex im Runner, System-Tray mit Daemon-Status und
  Kontextmenü (Öffnen, PanicStop, Beenden), ein globaler Hotkey
  (Ctrl+Alt+L), Close-to-Tray. Pakete exakt gepinnt (`tray_manager`
  0.5.3, `window_manager` 0.5.2, `hotkey_manager` 0.2.3);
  `sqflite_common_ffi` ist jetzt Laufzeit-Abhängigkeit (DB unter
  Windows per FFI-Factory).
- **`desktop_daemon/` (neue, eigenständige Komponente):** Python-Daemon
  nur mit Standardbibliothek — Bind `127.0.0.1:0` (ephemer),
  Session-Token-Auth (256 Bit, nur per Umgebung), `/v1/health`,
  `/v1/status`, `/v1/shutdown`, Laufzeit-Datei `daemon.json` (ohne
  Token). pytest-Suite inkl. Auth-, Loopback-, Lifecycle- (kein
  verwaister Prozess) und Schema-Contract-Tests.
- **App-seitige Daemon-Anbindung:** `core/daemon/` mit `DaemonClient`,
  `DaemonSupervisor` (Spawn, Heartbeat 2 s, Neustart max. 3× mit
  Backoff 1/4/16 s, Orphan-Behandlung, sauberer Shutdown),
  Domain-getaggter Event-Hülle (`quran`, `health`, `kids`, `notes`,
  `calendar`, `live_show`, `vision`, `tools`, `system`); Daemon als
  PanicStop-Komponente verdrahtet (D4). Kanonische JSON-Schemas in
  `desktop_daemon/contracts/`, von beiden Seiten getestet.
- **Doku:** Protokoll-Vertrag + dokumentierte Architektur-Ausnahme in
  `docs/liveflow_desktop_daemon.md`; vollständige Modul-Matrix der
  Desktop-Mitnahme (kein „Desktop light") in
  `docs/desktop_module_matrix.md`. Windows-Build-Beweis ist ein
  Laptop-Schritt; die CI bleibt Android (analyze/test/APK).

Pack-Titel-Lokalisierung – 2026-12-30 (Manifest 2026.12.30.1):

- **Alle 55 Pack-Titel in allen 40 App-Sprachen:** Additives
  `titles`-Objekt pro Pack im Manifest (Schema 1, kein Schema-Bump —
  gleiches Muster wie `lang`/`content_area`/`audio`); `title` bleibt
  der kanonische englische Titel. Neue Auflösung `Pack.titleFor(lang)`
  (exakt → Basissprache → Englisch → Kanon) an allen Anzeige-Stellen
  verdrahtet (Update-Karten, Speicher-Liste, Download-Benachrichti-
  gungen). Sprachpaket-Titel komponiert aus Bereichsform + Endonym,
  Basispakete übersetzt, Modellpakete behalten ihren Eigennamen
  (dokumentierte Ausnahme). Generator + Datenherkunft:
  `tools/langpacks/generate_pack_titles.py`; Abdeckung/Reinheit per
  Test bewiesen (Lücken und die 42 dokumentierten Adhkar-Gleichheiten
  schlagen namentlich fehl). Remote-Manifest-Kopie folgt beim
  nächsten Pack-Publish.

Phase 4 (Vollausbau): Modul-Tiefe & Alltags-Komfort – 2026-12-30:

- **Qibla-Kompass (neu):** Echter Kompass im Gebetsbereich —
  Offline-Great-Circle-Berechnung (Kaaba 21,4225° N, 39,8262° O,
  Golden-Values-getestet), Live-Nadel über `TYPE_ROTATION_VECTOR`
  hinter gekapseltem `CompassPort`, `GeomagneticField`-Deklination
  bei vorhandenem Fix (sonst ehrlicher Magnetisch-Nord-Hinweis),
  Kalibrier-/Störanzeige (Acht-Bewegung), Standort-Alter-Anzeige.
  Ohne Sensor/Standort: statischer Richtwert mit ausdrücklichem
  Hinweis in Text UND TTS (App-Sprache) oder ehrlicher Leerzustand
  mit CTA — keine gefälschte Live-Nadel.
- **Gebetsort:** Offline-Stadtsuche (GeoNames-Auszug, 34.322 Städte,
  CC BY 4.0) statt nur roher Koordinaten; manuelle Eingabe bleibt.
- **Wetter-Widget:** Optional + abschaltbar (Standard: aus),
  Open-Meteo schlüsselfrei, Cache mit Alterskennzeichnung, offline
  ehrlich „nicht verfügbar". Briefing-Zeile nur bei aktivem Schalter.
- **Wechselkurse:** Optionaler EZB-Referenz-Refresh auf Tipp, mit
  Datum + Quellenstempel; UI sagt ausdrücklich „keine
  Live-Handelskurse"; manuelle Kurse bleiben Fallback.
- **Schema v7:** Finder-Sprach-Tags, Reader-Kapitel-Titel
  (`book_chapters` + `reading_clips.chapter_title`), Lernkarten
  Audio-Karten (`card_kind`) + Tagesfortschritt.
- **Lernkarten:** Audio-Karten (Front verborgen, Anhören → Aufdecken
  + Vorlesen der Rückseite) und Tagesziele mit Fortschrittsanzeige.
- **QuickFinder:** Tippfehler-Toleranz (Damerau-Levenshtein-Stufe,
  unterhalb echter Worttreffer gerankt) + Sprach-Tags an Einträgen
  und Schnellnotizen (Anzeige-Chips, keine Filterung).
- **Kids:** Eigene Eltern-PIN-Verwaltung (Ändern/Entfernen nur mit
  aktueller PIN, Fehlversuch-Drossel 5× → 30 s) und geglättete,
  geschwindigkeitsabhängige Strichdicke in der Zeichenfläche.
- **Listen:** Einkaufsliste nach Supermarkt-Kategorien gruppiert
  (Lauf-Reihenfolge, ohne Kategorie zuletzt); Kategorie im
  Bearbeiten-Dialog setzbar.
- **Reader:** Kapitel-Titel werden seit v7 persistiert und an Clips
  aus Kapiteln mitgeführt; „Kapitel als Clip speichern".
- **Vereinheitlicht:** `health_logs`-Typ `medication` läuft jetzt
  durch den HealthService (vorher Direkt-Inserts um den Service
  herum); `finished`-Vertrag der Schritt-Sessions vereinheitlicht
  (Kochmodus meldete nie „fertig" → Sprach-„Weiter" lief am letzten
  Schritt endlos); `scribe_pins.sort_order` an den Python-Kern
  angeglichen (neueste Pins oben, manuelle Reihenfolge stabil).
- **Evaluationen (dokumentiert, nicht gebaut):** Embedding-Pack
  (e5-small) und PDF-Weg (API-35-PdfRenderer/OCR) in
  `docs/phase4_evaluations.md` — beide mit ehrlichen Blockern und
  Bauplan für eigene Change-Sets.
- **Rezept-Pipeline:** Copy-through-Wächter (Quelle == Ziel →
  Quarantäne) + Unit-Audit-Werkzeug im Shard-Lauf abgesichert
  (13 Tests); kein Massenlauf, keine Engine-Änderung.
- i18n: 1.282 Schlüssel × 40 Sprachen (73 neue Phase-4-Schlüssel).

Phase 3 (Vollausbau): Daten-Lücken & gestufte Inhalts-Packs – 2026-12-29:

- **Adhkar fa/ru gebaut:** Hisn-API für alle 40 App-Codes + 80
  Alternativcodes erneut geprüft (weiterhin nur ar/en). Neue
  lizenzsaubere Quelle MuslimData (Apache-2.0) → `adhkar.fa` +
  `adhkar.ru` (je 237/267 Items; neuer Adapter
  `tools/langpacks/build_adhkar_lang_muslimdata.py`). Andere
  Datensätze (u. a. quran-api-toon, 18 Sprachen) wegen fehlender
  Lizenz/Herkunft nicht verwendet. Archive im Staging;
  Release-Upload + Manifest-Eintrag ausstehend (vorbereitet:
  `tools/langpacks/pack_entries_phase3_adhkar.json`).
- **Quran uk gebaut, pl ehrlich offen:** `quran.uk` aus QuranEnc
  (Jakubowytsch, v1.0.2, ausdrückliche Republication-Lizenz;
  6.236/6.236, wortgetreu; neues Werkzeug
  `tools/langpacks/build_quran_quranenc.py`). Polnisch bleibt offen:
  keine Weiterverbreitungs-Freigabe für Bielawski (Tanzil nur
  nicht-kommerziell ohne Redistribution; QuranEnc ohne pl).
  Archiv im Staging; Upload + Manifest-Eintrag ausstehend
  (vorbereitet: `tools/langpacks/pack_entries_phase3_quran.json`).
- **Rezept-Pipeline gebaut + Beweis-Shards:** Vollständige
  Stufe-1/2-Werkzeugkette in `tools/langpacks/recipes/`
  (Korpus-Normalisierung/Dedup: 86.970 Rezepte, 822.645
  einzigartige Segmente; Platzhalter-Schutz für Mengen/Einheiten;
  Shard-Läufe à 2.500 mit State/Resume/Quarantäne;
  Pack-Assemblierung; Stichproben-Report). Beweis-Shards DE + AR
  mit Argos Translate (offline, kostenlos): DE fertig (Quarantäne
  0,17 %), AR mit schwerem Engine-Vorbehalt (Platzhalter-Zerstörung,
  36,1 % Copy-through) — Argos als AR-Massen-Engine ungeeignet;
  kein Segment mit falscher Zahl in beiden Sprachen. Kein Pack
  gebaut (ein Shard ist kein Pack); Massen-Generierung wartet auf
  den Routen-Entscheid.
- **App-Code unverändert:** Die neuen Packs folgen dem bestehenden
  Stufe-0-Pack-Vertrag (Parser/Routing/Installer); verifiziert mit
  dem echten Dart-Parser gegen ein temporär gemergtes Manifest
  (55 Packs, fehlerfrei).

Phase 2 (Vollausbau): Shell, Modelle & Pack-Disziplin – 2026-12-29:

- **Modelle-Screen mit echtem Geräte-Profil-Check:** Die Gerätekarte
  zeigt jetzt alle gemessenen Werte des `DeviceProbe`-Ports
  (Gesamt-/verfügbarer RAM, freier + gesamter Speicher, Thermal-Status
  lokalisiert, Akku + Ladezustand, OS-Version) mit Refresh-Button
  (`AppServices.refreshDevice`) und einem Ehrlichkeits-Hinweis, was
  gemessen ist und was Planungswert der Registry bleibt. Neue
  Geräte-Warnungen pro Modell (`ModelCompatibilityEngine.deviceWarnings`,
  ändern die Ampel nicht): Gesamt-RAM unter der empfohlenen
  Geräteklasse (8B: 12 GB), Thermal-Status ≥ moderat (Drosselung als
  Erwartung formuliert), Android-Low-RAM-Flag.
- **Weiche RAM-Reserve dokumentiert:** Code-Kommentar in
  `model_compatibility.dart` + `docs/flutter_app_architecture.md` §2.5
  (dort auch die veraltete Ampel-Formel und der entfernte
  `cloudFallbackOptIn` an den Code-Stand angeglichen): Gelb statt Rot,
  weil die Reserve OS + Audio-Pipeline schützt, nicht das Modell.
- **Tests von der Produktiv-Registry entkoppelt:**
  `model_compatibility_test.dart` läuft gegen Fixture-Registries;
  eine separate Contract-Gruppe prüft nur registry-unabhängige
  Invarianten der echten Datei (gültige Planungswerte, eindeutige IDs,
  8B-Klasse in `optional_models` mit ≥ 12 GB, Flaggschiff grün auf
  seiner eigenen Empfehlungsklasse). `app_services_test` pinnt keine
  Modellzahl mehr.
- **Mushaf-Audio-LRU-Cache:** Neuer `AudioSegmentCache` — Mirror-/
  Einzel-Downloads sind Cache mit Größenlimit (Einstellung
  `audioCacheLimitMb`, Standard 500 MiB ≈ 60 % der kompletten
  Alafasy-Rezitation; Stufen 100/250/500/1024/2048 MiB oder
  unbegrenzt, in Einstellungen → Quran-Audio wählbar). Downloads und
  Wiedergabe stempeln Zugriffszeiten; bei Überschreitung fliegen die
  am längsten nicht genutzten Segmente. Dateien installierter
  Archiv-Packs sind Pack-Eigentum (Mitgliederliste) und werden nie
  evictet. Storage-Screen zeigt den Audio-Cache getrennt, ohne
  Doppelzählung (`StorageUsage.audioCacheMb`).
- **Generisches Rezitator-Pack-Modell:** `Pack.isAudioDescriptorPack`
  / `isAudioArchivePack` / `audioReciterSlug` / `audioReciterId` +
  `PackManifest.audioDescriptorPackForReciter` /
  `audioArchivePackForReciter` — Alafasy ist der erste Fall der
  generischen `quran.audio.<slug>`- + `.archive`-Form statt
  Sonderweg. Hash-Manifeste sind pro Rezitator aufgelöst (deklarierter
  Pfad gewinnt; Alafasy behält den Legacy-Pfad
  `quran/afasy_manifest.json` als ausgelieferten Vertrag; andere
  Rezitatoren `quran/<id>_manifest.json`), `removePackFiles` löscht
  nur Baum + Manifest des entfernten Rezitators. Schema-Doku
  (`docs/pack_manifest_schema.json`) führt das `audio`-Feld jetzt
  additiv mit (`$defs/AudioPackSpec`). **Keine neuen Rezitator-Daten:**
  Es existieren weiterhin nur die Alafasy-Segmente/-Lizenzlage; was
  ein weiterer Rezitator an Daten, Hash-Manifest und Lizenzklärung
  braucht, steht in `docs/quran_audio_pack.md`.
- **Storage-Disziplin regression-gesichert:** Phase-2-Tests pinnen
  PackIntegrityChecker (ok/mismatch/missing), die
  `deletePack`-Verweigerung bei installiertem `requires`-Abhängigen
  und die Pack-/Cache-Trennung der Storage-Buchhaltung gegen den
  neuen Baum.
- i18n: 21 neue Keys × 40 Sprachen (1.209 gesamt).

Phase 1 (Vollausbau): Stimmen, Alphabet & Sprach-UX – 2026-12-29:

- **Engine-Auswahl pro Sprache:** In den Einstellungen (neue Karte
  „Stimme je Sprache") wählt der Nutzer pro Sprache die Geräte-Stimme
  oder die Piper-Offline-Stimme; die Wahl ist persistiert
  (`tts_engine_overrides`) und wirkt live auf den gemeinsamen
  Composite-TTS-Dienst (Standard bleibt: Offline-Stimme zuerst, wo
  sie dienen kann; der ehrliche Geräte-Fallback und die
  Zuletzt-gesprochen-Anzeige bleiben unverändert).
- **ja/zh ehrlich gepinnt:** Japanisch und Chinesisch werden VOR
  Probe, Laden und Phonemizer-Gate auf die Geräte-Stimme gepinnt —
  ihre Pack-Stimmen scheitern am nicht gebündelten
  Aussprache-Wörterbuch (g2pW/OpenJTalk, ~107 MB); die Liste sagt das
  offen. hr/ms zeigen ebenso offen „keine Offline-Stimme im Pack".
- **Kids-Alphabet spricht den Buchstaben-Namen:** `_practiceLetter`
  nutzt jetzt `sound_value` aus `kids_learn.db` (ar `alif/ba/tha`,
  de `a/be/tse`) statt der rohen Glyphe; nur ein leerer Lautwert
  fällt auf die Glyphe zurück. Der Kids-Screen bezeichnet die
  gewählte Sprache jetzt ausdrücklich als **Lernsprache** (Titel der
  Auswahl + Badge an der Übungsfläche) — keine Verwechslung mehr mit
  der UI-Sprache.
- **Abdeckungs-Badges:** Sprachauswahl (Einstellungen) und
  Onboarding-Sprachschritt zeigen pro Sprache offen ihre echte
  Abdeckung als Badges (UI / Quran / Adhkar / Kids / Rezepte),
  abgeleitet aus denselben Quellen, die die App nutzt (i18n-Bundle +
  Inhalts-Datenbanken inkl. installierter Sprach-Packs; neue
  Coverage-Probes im ContentRepository — Transliterationen und leere
  Texte zählen nicht als Übersetzung, kein Englisch-Fallback).
- **Sherpa-ONNX nur evaluiert** (Bericht
  `liveflow-phase1-stimmen-alphabet.md`): als alternative
  Offline-Engine für ja/zh/hr/ms machbar (Apache-2.0-Runtime,
  Kokoro-/VITS-Modelle), aber NICHT eingebaut — eigener nativer
  Stack, eigener Change-Set, falls ostasiatische Offline-Stimmen
  Priorität bekommen.
- i18n: 13 neue Keys × 40 Sprachen (1.175 → 1.188), Parität grün.

Abschluss-Set: Funde des finalen Screen-Audits behoben (A1–A14) – 2026-12-29:

- **A1 Leselineal nach Spezifikation:** Position in 5-%-Schritten
  einstellbar (Slider in den Einstellungen), Umgebung abdunkeln
  (Dim-Schalter), neutrales Band + ruhige Farben + langsamere Stimme
  im neuen Reizarmen Modus (Low-Stimulus). Verdrahtung korrigiert:
  Lineal jetzt auf den Lese-Screens (Reader-Leseansicht + Clip-Ansicht
  ergänzt, Adhkar ergänzt), von den Nicht-Lese-Screens entfernt
  (Emergency, Health, Kids); pausiert überall bei Wiedergabe/Vorlesen
  (Mushaf-Verhalten verallgemeinert). Standardposition 40 % (auf dem
  5-%-Raster).
- **A2 Cloud-Fallback vollständig entfernt:** Der Opt-in-Schalter,
  alle Hinweis-Texte (Modell-Karten, VoiceSheet) und die i18n-Keys
  sind gestrichen — es gibt keinen Cloud-Pfad und keiner wird mehr
  behauptet (Fouaad-Regel 2026-12-29: keine Drittanbieter-APIs). Die
  Offline-Notiz sagt jetzt ehrlich: Alles läuft lokal, keine
  Cloud-Dienste. Kompatibilitäts-Engine und Voice-Pipeline kennen
  keinen Cloud-Hinweis mehr; blockierte Modelle schlagen nur kleinere
  lokale Modelle vor.
- **A3 Scribe `display_dim` echt verdrahtet:** Pin-Karten lesen den
  Wert jetzt (abgedunkelte Fläche + Text auf 55 % Deckkraft, Schalter
  im Kartenmenü wirkt sichtbar). Das irreführende „Modus“-Etikett am
  Sprach-Button heißt jetzt ehrlich „Diktieren“; die Modus-Auswahl
  (Handschrift / Computer) ist als Segment-Auswahl im Editor
  zugänglich, wird auf jeder Pin-Karte angezeigt, und ein diktierter
  Schreib-Trigger des Kerns schaltet den Modus wie vorgesehen um.
- **A4 Models:** „Deaktivieren“ auf der aktiven Modell-Karte;
  nicht installierte Pack-Modelle führen per „Über Updates
  installieren“ in den echten Pack-/Update-Fluss.
- **A5 Health:** Medikamente bearbeiten (Name + Stunde, Dialog) und
  löschen (mit Bestätigung); Erinnerungen werden danach sofort neu
  geplant.
- **A6 Briefing/Listen:** Termine bearbeiten (Editor mit Vorbelegung)
  und löschen; neue Listen-Ansicht mit Typ-Filter (Aufgaben/Einkauf),
  Mengen-Anzeige (Voice- und Rezept-Mengen sind jetzt sichtbar) sowie
  Bearbeiten/Löschen pro Eintrag.
- **A7 Emergency:** Anruf-Button am Notfallkontakt öffnet die
  System-Wählhilfe mit vorbelegter Nummer (`ACTION_DIAL`, keine
  CALL_PHONE-Berechtigung, kein eigener Dialer); ehrliche Meldung,
  wenn keine Wählhilfe verfügbar ist.
- **A8 Diary:** Diktat-Button im Editor (gemeinsamer STT wie Scribe);
  die Suche heißt ehrlich „Ähnlichkeit“ statt „semantisch“ — mit
  Erklärung, dass lokal Wort-/Wortteil-Ähnlichkeit berechnet wird
  (kein KI-Modell).
- **A9 Kids:** Canvas-Galerie (gespeicherte Zeichnungen als Raster
  ansehen, groß öffnen, löschen) und Elternsperre (PIN-Gate nach dem
  Muster der Gäste-Sperre: gesalzenes SHA-256, Zurück wird bei
  aktiver Sperre abgefangen, Verlassen nur per PIN).
- **A10 Reader:** Bücher löschen (Bibliotheks-Eintrag, mit
  Bestätigung; Sätze gehen per Cascade mit, Clips bleiben).
- **A11 Onboarding:** Neuer Pack-Schritt (Schritt 4 von 5) nach dem
  Stufe-0-Design §3.3: erklärte Sprach-Pack-Vorschläge vorbelegt,
  „Nur meine Sprache“-Kürzung, Gesamtgröße, Installation nur per
  ausdrücklichem Button, Fehler ehrlich angezeigt, Weitergehen ohne
  Installation jederzeit möglich.
- **A12 Storage:** Integritätsprüfung installierter Packs in der App
  (SHA-256 + Größe jeder Manifest-Datei gegen den Ist-Zustand,
  Ergebnis pro Pack: OK / fehlgeschlagen / Datei fehlt / nicht
  prüfbar).
- **A13 Manifest:** `db.liveflow.schema`-Deskriptor auf den realen
  Stand korrigiert (Version 6, Changelog der additiven Migrationen
  v1–v6); Manifest-Version 2026.12.29.
- **A14 Politur:** Roh-Zeitstempel in Diary (Liste + Detail), Health
  (Verlauf) und Reader-Clips durch lokalisierte Datumsanzeige ersetzt;
  Timer-Status und Mushaf-Positionsanzeige über das Stufe-0-
  Zahlenformat (lokalisierte Ziffern) gezogen.
- Tests: 756/756 grün (neue Suites für Lineal-Rendering, Settings-
  Bündel, Medikamenten-Edit, Kalender-/Listen-CRUD, Buch-Löschen,
  Kids-Sperre inkl. Widget-Flow, Dialer-Kanal, Pack-Integrität,
  Datums-/Timer-Formate; Cloud-Ära-Tests auf die ehrliche
  Verhaltensweise umgeschrieben).

Change-Set 9: QuickFinder + Schnell-Notizen & Offline-Rechner (die letzten zwei Kern-Module, Phase 8) – 2026-12-29:

- **QuickFinder (neu):** „Merk dir, wo etwas ist" + „Wo ist …?" als
  eigener Screen mit Home-Kachel. Eintragen und Abfragen per Satz
  (Tippen oder Diktat über den gemeinsamen STT-Dienst) oder über die
  Felder Gegenstand/Ort; die Satz-Muster des Kerns (de/en/ar) parsen
  Merken- und Wo-Fragen, das Ergebnis ist drei-wertig (exakt /
  unscharf / unbekannt — unscharfe Treffer werden als solche markiert),
  gefundene Antworten werden über den gemeinsamen TTS-Dienst
  vorgelesen. `remember` ist ein Upsert (eine Zeile pro Gegenstand);
  Liste mit Bearbeiten/Löschen. Eigene Tabelle `finder_items` in der
  User-DB (Schema v6; der Kern führt dafür seine eigene
  `quickfinder.db`).
- **Schnell-Notizen (neu):** eigener Screen mit Home-Kachel —
  Diktat-Notizen strikt getrennt vom Tagebuch und vom Scribe-Board
  (eigene Tabelle `quick_notes`, Schema v6), mit dem Vorlese-Zähler
  des Kerns (jedes Vorlesen zählt +1 und wird an der Notiz gezeigt).
  Platzierung als eigenes Modul, weil der Kern die Schnellnotizen
  bewusst als eigenen Datenbestand führt.
- **Offline-Rechner (neu):** ein Eingabefeld für Grundrechenarten
  (mit Klammern und Dezimalkomma), Koch-Einheiten (g/kg/mg, ml/l,
  Tasse/EL/TL — „200 g in Tassen"), Prozent („20 % von 80") und
  Währungen über MANUELL pflegbare Faktoren mit EUR-Pivot (die 10
  Währungen des Kerns: EUR, USD, GBP, CHF, TRY, AED, SAR, EGP, JPY,
  CNY). Die Faktoren sind Nutzerdaten (in den Einstellungen des
  Rechners pflegbar, mit Setz-Datum gespeichert, Teil des
  Nutzerdaten-Backups) — die UI sagt ehrlich „manuelle Kurse, keine
  Live-Kurse"; Startwerte sind als Standardwerte gekennzeichnet.
  Zahlenausgabe im Stufe-0-Zahlenformat der App-Sprache.
- **Gast-Allowlist bereinigt (Audit-Befund ⑮):** `travel` entfernt
  (kein Kern-Modul, kein App-Gegenstück — toter Eintrag);
  `calculator` zeigt jetzt auf den echten Rechner (gast-sichtbar wie
  im Kern vorgesehen). Ein Test sichert ab, dass jeder
  Allowlist-Eintrag zu einem existierenden Modul auflöst. Finder und
  Schnell-Notizen sind persönliche Module und bleiben Gästen
  verborgen.
- **Voice-Andockung geprüft:** Der FastRouter des Kerns kennt keine
  Finder-/Rechner-Intents (die 38 Intents sind unverändert; die
  Executor-Coverage bleibt 28 ausgeführt / 10 ehrlich nicht
  verfügbar). Das Finder-Sprachparsing ist Modul-Sache des Kerns und
  läuft deshalb im Finder-Screen selbst — keine erfundenen Intents.
- **i18n:** 41 neue Keys × 40 Sprachen (1.089 → 1.130), Paritäts-Test
  grün. Das Finder-Satzparsing bleibt kern-treu de/en/ar.
- **Schema v6** (additiv, Migration v5 → v6 ohne Datenberührung):
  `finder_items` (mit UNIQUE-Index auf dem normalisierten
  `item_key` — das macht `remember` zum Upsert) und `quick_notes`
  (mit `read_count`). Beide Tabellen sind automatisch Teil des
  Nutzerdaten-Backups (dynamische Tabellen-Erfassung aus CS8).

Change-Set 8: Ehrlichkeit & Start (tote Schalter belebt, Daten-Backup, Senior-Start, echtes Morgen-Briefing) – 2026-12-29:

- **Blind-First-Modus wirkt jetzt:** Der bisher nur gespeicherte
  Schalter `blindMode` hat echtes Verhalten entlang der Kern-Semantik
  (Blind-First / `AccessibilityVoiceEngine`): zentrale Aktionen werden
  über den gemeinsamen TTS-Dienst zusätzlich gesprochen bestätigt
  (Modulöffnungen auf dem Start-Screen, Medikamenten-Bestätigung im
  Senior-Start, der Schalter selbst beim Ein-/Ausschalten), und die
  Darstellung wird vergrößert (Textskalierung ×1,2 zusätzlich,
  Mindest-Berührungsziele 56–64 px). Neuer `BlindAnnouncer` im
  Kompositions-Root; Ankündigungen sind best-effort und nie
  funktionsblockierend. Die vollständige Touch-Explore-/Earcon-Schicht
  des Kerns wird bewusst NICHT nachgebaut (sie würde mit TalkBack /
  dem Framework kollidieren) — ehrliche Teilmenge, per Widget-Test
  bewiesen (Skalierung, Zielgrößen, gesprochene Titel; ohne den Modus
  bleibt alles stumm).
- **Untertitel wirken jetzt:** `captionsEnabled` zeigt während jeder
  Sprachausgabe (Reader/Mushaf/Adhkar/Voice — alles läuft über den
  einen TTS-Dienst) den aktuell gesprochenen Text als sichtbare
  Untertitel-Zeile am unteren Bildschirmrand (Kern-Semantik:
  `VisualAlertEngine.bind_voice`). Technisch als optionale
  Reporter-Fläche (`TtsUtteranceReporter`) an den Backends — der
  Composite meldet genau einmal pro Äußerung, das Piper-Backend
  meldet als inneres Backend bewusst nicht selbst. Rezitation im
  Mushaf läuft über dieselbe Zeile (eigene Quelle, arabischer
  Ayah-Text, folgt der Wiedergabe). Beim Einschalten in den
  Einstellungen zeigt die Zeile einmal ihre eigene Beschriftung als
  Sichtprobe.
- **Nutzerdaten-Backup (Export + Import):** Eine Datei (ZIP mit
  versioniertem `manifest.json` — Format-ID `liveflow-user-backup`,
  Format-Version 1, App-Schema-Version, pro Tabelle Zeilenzahl +
  SHA-256 — und einem JSON-Dokument pro Tabelle; BLOBs base64).
  Exportiert wird der gesamte Nutzerdaten-Bestand (Tagebuch inkl.
  Embeddings, Listen, Lesezeichen, Chat-Verlauf, Einstellungen,
  Fortschritte u. a.); dokumentiert ausgenommen sind nur
  Installations-/Download-Zustand, Laufzeit-Logs/Telemetrie und
  abgeleitete Seed-Daten (Packs/Modelle sind erneut ladbar) — ein
  Test wacht darüber, dass JEDE Schema-Tabelle exportiert oder
  ausdrücklich ausgenommen ist. Import validiert vollständig VOR
  jedem Schreiben (Archivform, Manifest, Formatversion — neuere
  wird abgelehnt —, Prüfsummen und Zeilenzahlen) und schreibt in
  EINER Transaktion. Zusammenführen (Standard: INSERT OR IGNORE,
  Bestehendes gewinnt, exakte Zählung im Ergebnis) oder Ersetzen
  (nur nach zweiter, ausdrücklicher Bestätigung; FK-sichere
  Reihenfolge). Unbekannte Tabellen aus älteren Backups werden
  übersprungen und berichtet, nie erfunden. 100 % offline; Export
  über den System-Speichern-Dialog, Import über den Dateiwähler.
  Roundtrip-Test: Export → frische DB → Import → Dokumente
  identisch (inkl. BLOB).
- **Senior-Start-Screen:** Neue Einstellung `seniorMode`: Ist sie
  aktiv, startet die App auf einem ruhigen Senior-Start (große
  Medikamenten-Karte mit der ECHTEN Bestätigungsstrecke — derselbe
  Dienst, dieselbe Health-Log-Verdrahtung, derselbe
  CalmTouch-Debouncer wie im Gesundheits-Screen — plus XL-Kacheln
  für Notfall, Tagesroutine und Gebetszeiten mit nächstem Gebet).
  Ohne Senior-Modus bleibt der bisherige Start unverändert; die
  Bottom-Navigation bleibt in beiden Fällen gleich, die
  Einstellungen zum Ausschalten also erreichbar. Im Gast-Modus
  bleiben Medikamenten-Karte und Routine-Kachel verborgen
  (persönliche Daten), Notfall und Gebetszeiten bleiben. Per Test
  bewiesen, dass der Start vom Schalter abhängt.
- **Echtes Morgen-Briefing:** Der Briefing-Screen stellt den Tag aus
  lokalen Daten zusammen (reiner `BriefingComposer`, Vorlagen in der
  App-Sprache): nächstes Gebet (gleiche Regel wie der Gebets-Screen,
  inkl. Fajr morgen), heutige Kalender-Termine, exakte Zahl offener
  Aufgaben, fällige bzw. bestätigte Medikamente, laufende Timer —
  als Karten-Zeilen und per Button vorgelesen (gesprochener Text =
  exakt die zusammengestellten Zeilen). Abschnitte ohne Daten werden
  übersprungen statt erfunden. Die bisherige statische Wetter-Zeile
  ist entfernt: Offline gibt es keine Wetterquelle, und die Zeile
  tat so, als gäbe es eine. Abweichung vom Kern-Briefing
  dokumentiert: Scribe-Tagesimpuls und Gerätezustand sind nicht Teil
  dieses Sets (Gerätezustand steht bereits auf dem Start-Screen).
- **i18n:** 36 neue Keys × 40 Sprachen (u. a. `backup.*`,
  `briefing.*`-Zeilenvorlagen, `a11y.blind_on/off`,
  `settings.senior_mode`, `senior.next_medication/med_confirmed`),
  Paritäts-Test grün.

Change-Set 7: Inhalte II (Rezept-Kategorien + Einkaufsliste, Reader-Dateiimport) – 2026-12-29:

- **Rezept-Filter nach Küche und Kategorie:** Der Rezepte-Screen filtert
  jetzt zusätzlich zur Sprache (Stufe 0) nach `cuisine` und `category`.
  Datenlage am echten Bestand gemessen (86.970 Rezepte): `cuisine` ist
  zu 100 % gefüllt (39 Werte — international/turkish/italian u. a.) und
  ist die primäre Dimension; ihre Labels laufen über i18n-Keys
  (`recipes.cuisine_<slug>`, alle 39 Werte × 40 Sprachen). `category`
  ist nur zu 17,8 % gefüllt (324 quellsprachliche Folksonomie-Werte,
  v. a. italienischer und türkischer Korpus; englischer Korpus 0,8 %) —
  die Werte werden ehrlich als gespeicherte Datenwerte gezeigt, nicht
  übersetzt. Filter wirken auf JEDEM Suchpfad identisch (Blättern,
  FTS5, LIKE-Fallback, Alias-Treffer), Trefferzahl (`countRecipes`) und
  Paginierung folgen denselben Filtern — Suche und Zählung können
  nicht auseinanderlaufen. Facetten-Listen (`listRecipeCuisines` /
  `listRecipeCategories`) liefern Werte mit Trefferzahlen, sprach- und
  küchenabhängig eingeschränkt.
- **Rezept → Einkaufsliste:** Im Rezept-Detail übernimmt ein Button
  alle Zutaten mit den Mengen der gewählten Portionszahl (Skalierung
  des Detail-Sheets) in die eine Einkaufsliste der App — dasselbe
  `lists_items`-Modell (`list_type='shopping'`), das auch der
  Voice-Intent `lists_add` und der Briefing-Screen nutzen (neuer
  Dienst `recipe_shopping.dart`). Gleiche Zutat (titelgleich,
  groß-/kleinschreibungsunabhängig) mit gleicher Einheit wird
  zusammengeführt (Mengen addiert, nie still überschrieben);
  einheitenlose Duplikate zählen als zusammengeführt ohne
  Mengenänderung; nicht summierbare Fälle (andere Einheit, erledigte
  Zeile) werden als neue Position übernommen — nichts geht verloren.
  Bestätigung nennt die Zahl der übernommenen Positionen (plus
  Zusammenführungen). `AppDatabase.addTask` schreibt jetzt die
  übergebene Sprachkennung statt hartkodiert `'en'`.
- **Reader-Dateiimport:** Neuer Import im Reader-Screen über
  `file_picker` (8.3.7, MIT, reiner Plattform-Picker ohne
  Netzfunktion): **TXT** (UTF-8, BOM-tolerant), **Markdown** (ATX-
  Überschriften-Marker entfernt) und **EPUB** (echtes Parsing in
  reinem Dart: ZIP via `archive`, Container/OPF via `xml` 7.0.1,
  Spine-Reihenfolge, Kapitel aus den XHTML-Dokumenten mit eigener
  Textkonvertierung inkl. Entity-Dekodierung; Metadaten
  Titel/Autor/Sprache aus dem Dublin Core). Importierte Bücher sind
  normale Bibliotheks-Bücher: Satz-Split, Positionspersistenz,
  Vorlesen und Clips funktionieren unverändert. Nicht persistiert
  werden Kapitel-Titel (die Satz-Tabelle hat keine Titel-Spalte; nur
  der Kapitel-Split wird gespeichert).
- **PDF ehrlich korrigiert:** `ReaderService.bookFormats` versprach
  bisher `pdf`, ohne dass je ein Extraktionsweg existierte. Es gibt
  keinen sauberen offline-fähigen Open-Source-Weg in reinem Dart;
  der einzige realistische Kandidat (`syncfusion_flutter_pdf`,
  kommerziell, Community License ausstehend) ist als
  Betreiber-Entscheidung in `docs/licenses_and_sources.md` vermerkt.
  `bookFormats` ist auf `['txt', 'epub', 'md']` korrigiert.
- **i18n:** 50 neue Keys × 40 Sprachen (gesamt 1.053 Keys), darunter
  die 39 Küchen-Labels und alle Filter-/Import-Texte; Paritäts-Test
  grün. Küchen-Adjektive sind nicht muttersprachlich korrekturgelesen.

CI-Fix zu Change-Set 6 – 2026-12-29:

- **Veraltete Test-Erwartung korrigiert:** Der Fresh-Open-Test in
  `db_migration_v3_test.dart` erwartete für den Seed-Wert
  `system_meta.schema_version` noch `'4'`; seit dem Schema-Bump auf
  v5 (CS6) schreibt der Seed dynamisch die aktuelle Version (`'5'`).
  Die Assertions zu `AppDatabase.schemaVersion`/`getVersion()` waren
  auf 5 nachgezogen worden, die Seed-Assertion nicht — CI-Lauf #27
  fiel mit genau diesem einen Test (666 bestanden, 1 fehlgeschlagen).
  Erwartung auf `'5'` korrigiert; keine Assertion abgeschwächt oder
  entfernt, kein Produktions-Code geändert. Volle Suite lokal
  667/667 grün, `flutter analyze` ohne Befunde.

Change-Set 6: Inhalte I (Adhkar-Screen, Quran-Lesezeichen, Mushaf-Ergänzungen) – 2026-12-29:

- **Adhkar-Screen (neu):** Die 267 Adhkar der heiligen Inhaltsdatenbank
  haben jetzt einen eigenen Screen (Home-Kachel, gast-sichtbar wie der
  Mushaf — gleicher Nur-Lese-Inhalt aus demselben Pack, keine
  Nutzerdaten): Kategorien aus der DB (Titel ar/de/en aus
  `titles_json`, Fallback ehrlich auf den arabischen Quelltitel, kein
  Englisch-Schritt), arabischer Text, Transliteration wo die Daten eine
  tragen, Übersetzung über das Stufe-0-Sprach-Routing (installiertes
  `adhkar.<lang>`-Pack → Basis-DB). Wo keine Übersetzung in der
  App-Sprache existiert, zeigt das Item ehrlich nur Arabisch plus
  Hinweis — KEIN stiller Englisch-Ersatz. Wiederholungszähler per Tipp
  auf die Karte mit Ziel aus den Daten (`repeat_count`), Fortschritt
  pro Item, Zähler sind Session-Zustand (ein Dhikr-Durchgang ist eine
  Aktivität des Moments; persistiert werden nur die Lesezeichen).
  Vorlesen pro Dhikr über den gemeinsamen Sprachdienst, auf Arabisch.
  `listAdhkar` lädt jetzt kategoriengeordnet und ohne Anzeige-Cap
  (Limit parametrisierbar, null = Gesamtbestand).
- **Voice-Intent angedockt:** `adhkar_open` öffnet den echten Screen
  (ausgeführt 27 → 28, ehrlich zurückgestellt 11 → 10).
- **Quran-Lesezeichen:** Pro Aya setz-/entfernbar (Lesezeichen-Icon an
  der Aya-Karte), Lesezeichen-Liste über die Mushaf-AppBar mit Sprung
  zur Aya (lädt Listenseiten nach und scrollt zur Karte) und Entfernen
  direkt in der Liste. Persistenz in der neuen User-DB-Tabelle
  `quran_bookmarks` (Schema v5, rein additive Migration; Spalten wie
  im Python-Kern — mit einer dokumentierten Abweichung: `page_number`
  ist nullable, weil die App über Sure/Aya navigiert und eine
  gespeicherte 0 erfunden wäre). Die heiligen Inhalts-DBs bleiben
  schreibgeschützt.
- **Mushaf Sleep-Timer sichtbar:** Im Player eine eigene
  Sleep-Timer-Zeile (5/10/15/30 Min. + Aus, Restzeit-Anzeige,
  Abbrechen) über denselben `TimerService` wie der Voice-Handler aus
  Change-Set 5 — Ablauf stoppt die Rezitation über denselben
  Mechanismus, kein zweiter Timer.
- **Mushaf-Transliteration:** Optional pro Aya unter dem arabischen
  Text einblendbar (persistierter Schalter `show_transliteration` in
  der Suren-Karte) — aber nur angeboten, wenn für die gewählte Sprache
  Transliterations-Daten existieren (im Bestand en/ru/tr); sonst kein
  leerer Schalter. Die Abfrage kennt bewusst keinen Englisch-Ersatz:
  Transliteration ist sprachspezifisch.
- **i18n:** 12 neue Keys × 40 Sprachen (991 → 1.003), Paritäts-Test
  grün. Tests: 676/676 grün, flutter analyze 0.

Change-Set 5: Scheduler (Gebets-Alarme, Erinnerungen, Timer) – 2026-12-29:

- **Neuer Scheduler-Kern:** `NotificationBackend`-Port (Produktion:
  `flutter_local_notifications` 18.0.1 + `timezone` + `flutter_timezone`,
  AlarmManager-Zustellung, komplett on-device) und `ReminderScheduler`
  als Planungs-Zustand darüber — persistiert im Update-State-KV
  (`scheduler.alerts_v1`), stellt den Plan nach Neustart wieder her
  und leitet abgeleitete Pläne (Gebet/Medikamente/Kalender) bei jedem
  App-Start und nach jeder relevanten Änderung neu ab
  (`AppServices.refreshScheduledAlerts()`). Android-Seite:
  `SCHEDULE_EXACT_ALARM` deklariert (Special-Access, kein
  Installations-Gate) und Core-Library-Desugaring aktiviert, das die
  Plugin-Zeitplanung zur Laufzeit braucht.
- **Exakt-Alarm-Ehrlichkeit:** Erlaubt der Nutzer exakte Alarme nicht,
  werden Alarme inexakt geplant (sie kommen an, ggf. wenige Minuten
  später) — der Datensatz führt `exact` als Zustellfakt, und der
  Gebets-Screen zeigt den Zustand samt Button in die System-Einstellung.
  Keine stillen Nicht-Zustellungen, kein „Alarm gesetzt", wenn das
  System ihn nicht exakt plant. Boot-/Zeitzonen-Verhalten: Die
  Plugin-Receiver planen persistierte Notifications nach Reboot neu;
  der App-Plan wird bei jedem Start gegen die aktuelle Zeitzone neu
  registriert.
- **Gebets-Alarme feuern jetzt wirklich:** Aus `adhanSchedule`-Zeiten
  + `prayer_settings` (eine gemeinsame Auflösung User > Content-DB >
  Defaults in `AppServices.resolvePrayerSettings()`) werden pro Gebet
  echte Notifications für heute + morgen geplant; Typ `silent` kommt
  als stille Notification. Der Gebets-Screen zeigt die Zahl der real
  geplanten Alarme, einen Glocke-Indikator pro Gebet und die
  Berechtigungs-Hinweise. **Adhan-Auswahl als echte Liste statt
  Freitext-ID** (`AdhanCatalog`: Makkah/Madinah + aktuell gespeicherter
  Wert); ehrlich dabei: Es existiert **kein Adhan-Audio** in App oder
  Packs — geliefert wird mit dem Benachrichtigungston, der Screen sagt
  das ausdrücklich, die Auswahl bleibt als Präferenz gespeichert.
- **Senior-Erinnerungen:** Medikamenten-Erinnerungen werden als
  geplante Notifications zugestellt (7-Tage-Fenster, pro Medikament
  und Tag zur eingestellten Stunde), nicht mehr nur beim Öffnen von
  Health. Bestätigte Medikamente werden für heute sofort herausgeplant
  (Replan nach Add/Confirm verdrahtet).
- **Kalender:** Der Termin-Editor hat jetzt echte Datums-/Zeit-Picker
  (statt still „jetzt + 1 h") und eine optionale Erinnerung
  (keine / zum Termin / 15 Min. / 1 Std. / 1 Tag vorher) über denselben
  Scheduler; `calendar_events.reminder_minutes` wird jetzt geschrieben
  (die Spalte existierte, der Schreibpfad nicht). Die Voice-Quick-Add-
  Konvention (+1 h) bleibt unverändert.
- **Voice-Intents angedockt:** `timer_set` und `sleep_timer` sind
  echte Handler (ausgeführt 25 → 27, ehrlich zurückgestellt 13 → 11).
  Der Countdown ist ein OS-geplanter Alarm (feuert auch bei
  geschlossener App) mit Notification bei Ablauf; der Sleep-Timer
  stoppt nach der Dauer die laufende Wiedergabe (Rezitation/TTS) —
  als In-Prozess-Effekt, weil Wiedergabe nur mit dem Prozess existiert;
  sein Endzeitpunkt wird persistiert und nach Neustart ehrlich
  aufgeräumt. Ohne Dauer fragen beide zurück statt zu raten
  (`voice.timer_no_duration` / `voice.sleep_timer_no_duration`).
  Laufende Timer sind auf Home und im Voice-Sheet sichtbar und
  stoppbar (`TimerStatus`).
- **i18n:** 30 neue Keys × 40 Sprachen (961 → 991, Parität grün).
- **Tests:** Neuer `scheduler_test.dart` (Scheduler-Zustand inkl.
  Inexakt-Ehrlichkeit und Persistenz/Restore, Gebets-/Medikamenten-/
  Kalender-Ableitungen gegen Fixture-Settings, Timer-Service) und
  `briefing_event_editor_test.dart` (Picker vorhanden, gewählte
  Erinnerung wird persistiert und wirklich geplant); Executor-Tests
  auf 27/11-Coverage und echte Timer-Ausführung (Fake-Actions,
  Pipeline und echter AppServices-Stack mit Fake-Backend) umgestellt.
  Volle Suite grün, `flutter analyze` ohne Befund.

Mushaf: Übersetzung der Aya vorlesen (Button) – 2026-12-28:

- **Neuer Anhören-Button am Übersetzungsblock jeder Aya-Karte**
  (Icon „Übersetzen", während des Sprechens Stopp). Er erscheint nur,
  wenn die Karte eine Übersetzung hat — kein toter Button. Antippen
  liest die Übersetzung genau dieser Aya vor, erneutes Antippen stoppt.
- **Gesprochen wird immer in der tatsächlichen Sprache des angezeigten
  Texts:** Der Button nutzt `TranslationResult.actualLang` aus
  `getTranslation` — ein englischer Fallback-Text wird englisch
  gesprochen, nie mit der Stimme der App-Sprache über fremden Text.
  Die Fallback-Notiz auf der Karte nennt vorab dieselbe Sprache.
  Sprech-State dafür verallgemeinert (`_SpeakTarget {arabic,
  translation}` + eine `_toggleSpeak`-Methode); das arabische Vorlesen
  bleibt unverändert. Alles läuft über den gemeinsamen `services.tts`
  (Piper-Offline-Stimme bzw. Geräte-Stimme wie überall in der App).
- **Audio-Fokus im Mushaf (neu):** Startet ein Vorlesen per Button,
  pausiert die laufende Rezitation (Position und Follow-Stand bleiben
  erhalten, Fortsetzen ist ein Tipp); startet die Rezitation, stoppt
  eine laufende TTS-Äußerung. `PanicStop` deckte beide Pfade bereits
  ab und bleibt unverändert wirksam.
- **i18n:** 1 neuer Key `mushaf.listen_translation` in allen
  40 Sprachen (960 → 961, Parität grün).
- **Tests:** Neuer `mushaf_translation_speak_test.dart` (Button nur an
  Karten mit Übersetzung; `speak` mit Übersetzungstext + `actualLang`;
  Toggle-Stopp; Fallback-Fall App-Sprache Persisch/Text nur Englisch →
  Notiz sichtbar und `speak(lang: 'en')`; Audio-Exklusion in beide
  Richtungen). Volle Suite 628/628 grün, `flutter analyze` ohne Befund.
- **Ehrlich abgegrenzt:** Vorgelesen wird per TTS-Synthese des
  angezeigten Texts — es gibt kein aufgenommenes Übersetzungs-Audio
  in irgendeinem Pack. Sprachen ohne Piper-Stimme (hr, ms) sprechen
  über die Geräte-Stimme.

Stufe-0-Sprach-Packs veröffentlicht (Manifest-Eintragung) – 2026-12-28:

- **44 Sprach-Packs jetzt im echten Manifest:** Die Familien-Releases
  `lang-quran-v1` (8 Quran-Übersetzungs-Packs), `lang-adhkar-v1`
  (Adhkar en) und `lang-kids-v1` (35 Kids-Vokabel-Packs) sind live;
  die vorbereiteten Einträge wurden mit
  `tools/langpacks/apply_pack_entries.py` ins Pack-Manifest
  übernommen — `manifest_version` 2026.12.28.4, databases-Kanal
  1.1.0, 52 Packs gesamt (44 davon Sprach-Packs mit `lang` +
  `content_area`, `requires: [db.content]`). Die Packs sind damit in
  der App sichtbar und installierbar.
- **Verifikation:** Alle 52 Manifest-Einträge parsen mit dem echten
  Dart-Parser fehlerfrei (IDs, Schema, Release-URLs und Zielpfade
  `databases/lang/<id>.db` je Sprach-Pack assertiert).
  Installations-Smoke-Test gegen die veröffentlichte Quelle:
  `quran.fa` von der Live-Release-URL geladen (SHA-256 und Größe
  stimmen mit dem Manifest überein), über den echten `PackInstaller`
  installiert, und `ContentRepository` routet die Übersetzung von
  2:255 auf den Pack-Text (Ansarian, `actualLang=fa`, kein
  Fallback) — der Pack gewinnt gegen die Basis-Datenbank.
  `flutter analyze` ohne Befund, volle Test-Suite grün.
- Fortschritts-Tabelle (`docs/language_content_progress.md`): alle
  44 Packs von „Pack verpackt" auf „veröffentlicht" gesetzt.

Sprach-Pack-Architektur + Stufe 0 (Sprachinhalte) – 2026-12-28:

- **Pack-Architektur für Sprachinhalte:** Das Manifest kennt jetzt
  additiv die Felder `lang` und `content_area` (Dart-Parser +
  `docs/pack_manifest_schema.json`); Pack-IDs folgen dem Schema
  `recipes.<lang>` / `quran.<lang>` / `adhkar.<lang>` / `kids.<lang>`.
  `ContentRepository` öffnet Sprach-DBs aus `databases/lang/` mit der
  Routing-Regel Sprach-DB → Basis mit Sprach-Filter → ehrlicher
  Leerzustand (kein stiller Englisch-Ersatz). Der `PackInstaller`
  kann jetzt auch `tar.gz`/`tgz` (Streaming-Gunzip, kein Voll-RAM-Load),
  und `deletePack` verweigert das Löschen eines Packs, das ein
  installiertes Pack per `requires` braucht. Die Systemsprache wird
  einmalig erfasst (`PlatformDispatcher`) und als Eingabe für den
  Smart-Vorschlag gespeichert.
- **Smart-Vorschlag + Pack-Auswahl:** Neuer deterministischer
  `LanguagePackSuggester` (eigene Sprache + max. 2 begründete
  Begleiter: Systemsprache, Referenz Englisch, Arabisch nur für
  Quran/Adhkar; Bulk „Alle 40" nur mit Speicherwarnung > 1 GiB oder
  > 25 % freiem Speicher). Der Updates-Screen zeigt Sprach-Pakete
  gruppiert nach Bereich mit Checkbox-Auswahl und Vorschlags-Chips;
  der Storage-Screen gruppiert sie ebenfalls und erklärt blockierte
  Löschungen. Batch-Installation läuft sequentiell und sammelt
  Fehler pro Pack, statt abzubrechen.
- **Stufe-0-Code-Fixes:** (a) Zentrales `lib/core/i18n/number_format.dart`
  ohne `intl`-Abhängigkeit — eigene Ziffernsätze (ar, fa, ur, bn, ta,
  te, th), Dezimal-/Gruppentrenner je Sprache; verdrahtet in
  Rezept-Skalierung, Rezept-Listen/Details, Gebetszeiten und
  Kids-Anzeigen. (b) Rezept-Sprachfilter `langCode` in
  `searchRecipes`/`countRecipes`/`getRecipe` (FTS + LIKE + Leer-Pfad,
  Python-Parität `lang_code = ?`) + sichtbarer Umschalter „Nur meine
  Sprache / Alle" + Alias-Lookup über `recipe_aliases` (1.150 Aliase
  inkl. arabischer Dialekte waren bisher ungenutzt). (c)
  `kind='translation'`-Filter in `getTranslation` (mit Fähigkeits-
  Probe für ältere Packs ohne die Spalte) + ehrliche
  Fallback-Kennzeichnung per `TranslationResult` — Mushaf zeigt an,
  in welcher Sprache die Übersetzung tatsächlich vorliegt.
  (d) Kids: hartcodierte `_candidateLangs` gestrichen;
  `availableKidsLanguages()` liest die Sprachen per
  `SELECT DISTINCT lang_code` aus Basis- + Pack-DBs (vorher waren
  32 DB-Sprachen unerreichbar).
- **Stufe-0-Daten-Werkzeuge (`tools/langpacks/`):** Quran-Builder
  beschafft offene Editionen von alquran.cloud (keine Erzeugung):
  gebaut für id, ur, fa, bn, hi, it, nl, zh (je 6.236 Ayahs,
  integritätsgeprüft, im Staging). **uk/pl ehrlich offen:** die API
  fällt bei diesen Editionen still auf den arabischen Originaltext
  zurück — das Werkzeug erkennt und verweigert das. Adhkar-Builder
  aus der Hisn-al-Muslim-Quelle: en gebaut (260/267 = 97,4 %
  sicher zugeordnet, Rest ehrlich leer); die Quelle liefert sonst
  nur Arabisch. Kids-Builder vervollständigt 35 Sprachen auf
  73/73 Konzepte (kuratierte Tabelle). Alle Sprach-DBs liegen im
  Staging (`~/workspace/liveflow-lang-staging/`), noch nicht im
  Manifest — Vorlage in `tools/langpacks/README.md`, Quellen/
  Lizenzen in `docs/licenses_and_sources.md`, Fortschritt in
  `docs/language_content_progress.md`.
- **i18n:** 19 neue UI-Keys × 40 Sprachen (941 → 960, Paritäts-Test
  grün). **Tests:** Analyze 0 Fehler, Suite 625/625 grün (570 + 55
  neu: Manifest-Parser, Smart-Vorschlag-Regeln, Zahlen-Formate,
  Sprach-Filter gegen Fixture-DBs, tar.gz-Install, Lösch-Schutz).
  Zusätzlich ein Test-Robustheits-Fix ohne jede Assertion-Änderung:
  `mushaf_follow_test.dart` wartet beim ersten Seitenaufbau jetzt
  bedingungsbasiert statt mit festem Zeitbudget (dasselbe
  Rennmuster wie der CS1-Onboarding-Fix — unter Last auf langsamen
  Runnern war das Budget erschöpft, bevor Lade-Kette und
  Audio-Status fertig waren).

Sprach-Packs verpackt + Veröffentlichung vorbereitet – 2026-12-28:

- **Alle 44 Stufe-0-Sprach-DBs sind als Pack-Archive gebaut und
  verifiziert:** je ein `tar.gz` mit genau einem Member
  (`<pack-id>.db`, Ziel `databases/lang/<pack-id>.db`) — Quran
  id/ur/fa/bn/hi/it/nl/zh (Archive 0,41–0,65 MB), Adhkar en
  (25.482 B), Kids für 35 Sprachen (je ~3,4–3,8 KB). Verifikation je
  Pack: Member-SHA-256 = DB-SHA-256 aus dem Bau-Report,
  `integrity_check` ok, Zeilenzählungen (Quran 6.236, Kids 73,
  Adhkar 260 + 7 Kategorie-Titel).
- **Manifest-Einträge vorbereitet, noch nicht eingetragen:** 44
  Einträge in `tools/langpacks/pack_entries.json` (IDs
  `quran.<lang>`/`adhkar.en`/`kids.<lang>`, `lang` + `content_area`,
  `requires: [db.content]`, URLs auf die Familien-Releases
  `lang-quran-v1`/`lang-adhkar-v1`/`lang-kids-v1`) — validiert gegen
  den echten Dart-Parser (vorbereitetes Manifest mit 52 Packs parst
  fehlerfrei) und per Installations-Smoke-Test mit echten Archiven
  (quran.fa + kids.bg installieren und routen korrekt).
  `tools/langpacks/apply_pack_entries.py` übernimmt die Einträge ins
  echte Manifest (manifest_version 2026.12.28.4, databases-Kanal
  1.1.0) — **erst nach dem tatsächlichen Release-Upload**, damit die
  App keine Packs mit ins Leere laufenden Downloads anzeigt.
- **Upload steht noch aus (ehrlich):** Auf der Bau-VM gibt es keine
  funktionierende Route für Release-Asset-Uploads (GitHub-Connector
  ohne Release-Schreibfunktionen, `gh` nicht authentifiziert). Die
  drei Familien-Releases + 44 Assets werden per GitHub-Web-UI
  angelegt/hochgeladen; exakte Asset-Liste mit Größen/Hashes im
  Bericht `liveflow-sprachpacks-veroeffentlichung.md` und in
  `tools/langpacks/README.md`. Fortschritts-Tabelle führt die Packs
  bis dahin als „Pack verpackt".

Piper-Daten als ein Archiv (Change-Set 4c, Abschluss von 4b) – 2026-12-28:

- **Die espeak-ng-Daten reisen jetzt als ein einziges ZIP-Asset:**
  Die 365 Datendateien (18,4 MB) ließen sich einzeln nicht über den
  Upload-Pfad des Projekts übertragen (Binär-Grenze des Connectors);
  sie sind jetzt als `espeak-ng-data.zip` (9.245.814 Bytes, SHA-256
  `4ef68130…c8218a`, Einträge = relative Pfade des Datenbaums) im
  Assets-Verzeichnis von `:native_piper` gebündelt und werden per
  Web-UI als eine Datei hochgeladen. Der Datenbaum selbst liegt nicht
  mehr zusätzlich im Assets-Verzeichnis — die APK enthält die Daten
  genau einmal.
- **`PiperData.kt` extrahiert das Archiv:** Beim ersten TTS-Laden wird
  das ZIP einmalig nach `filesDir/espeak-ng-data` entpackt — atomar
  über ein Temp-Verzeichnis mit Rename, mit Zip-Slip-Schutz und einem
  Stempel (Eintragszahl + Gesamtgröße), gegen den der extrahierte Baum
  bei jedem Start geprüft wird; ein halb extrahierter Baum wird neu
  entpackt. Fehler führen weiterhin ehrlich zu
  `ESPEAK_DATA_UNAVAILABLE` und zur Geräte-Stimme.
- **`build_espeak_data.sh` erzeugt jetzt direkt das ZIP** (gleiche
  Pins, gleicher Optionssatz; der Pack-Schritt reproduziert das
  ausgelieferte Archiv byte-identisch). Lokal nachgewiesen:
  ZIP-Integrität (365/365 CRCs gegen den Quellbaum), Extraktion =
  Quellbaum, echte deutsche Synthese über den Host-Shim mit Daten aus
  dem ZIP (4,84 s, RMS 2007 — nicht still), Dart-Suite 570/570 und
  Analyze sauber. Der Android-Compile-Nachweis der Kotlin-Änderung
  folgt mit dem CI-Build dieses Commits; der Web-UI-Upload des ZIP
  selbst ist der verbleibende manuelle Schritt.

CI-Fix Piper-Engine (zu Change-Set 4b) – 2026-12-28:

- **Android-Build #18 repariert:** Der NDK-Build von `:native_piper`
  brach beim Kompilieren von `piper.cpp` ab. Ursache: espeak-ng
  exportiert sein C-Compat-Verzeichnis (`src/include/compat` — u. a.
  ein `wctype.h`, das `tolower`/`toupper` und die `isw*`-Klassifizierer
  per Makro auf `ucd_*`-Funktionen umbiegt) über die
  PUBLIC-Schnittstelle seines `espeak-include`-Targets an jeden
  Konsumenten. Unter libc++ (Android) zieht eine
  Standard-Header-Kette `<wctype.h>` in die C++-Übersetzungseinheit,
  und die Makros vergiften `std::tolower`; der Host-Build blieb nur
  grün, weil libstdc++ in diesen Übersetzungseinheiten kein
  `<wctype.h>` einzieht. Fix auf Modulebene in der `CMakeLists.txt`
  von `:native_piper`: Das Compat-Verzeichnis wird aus der
  exportierten Schnittstelle genommen (mit hartem Configure-Guard,
  falls es je wieder auftaucht) und stattdessen nur dem
  `espeak-ng`-Target selbst privat gegeben — seine eigenen C-Quellen
  behalten exakt dieselbe Header-Auflösung (ucd-Klassifizierung wie
  von upstream vorgesehen), Konsumenten sehen nur noch die
  öffentlichen Header. Keine espeak-ng-Quelle angefasst. Lokal
  nachgewiesen: Probe-Übersetzungseinheit mit/ohne Compat-Verzeichnis
  (Fehler an/aus, Makro aus `compat/wctype.h` als Auslöser), frischer
  Host-Build des Moduls grün inkl. echter deutscher Synthese über den
  ausgelieferten Shim und die Modul-Assets, Include-Flags beider
  Seiten geprüft (Konsument ohne, espeak-ng mit Compat-Verzeichnis),
  Dart-Suite 570/570 und Analyze sauber.

Piper-Engine-Modul (Audit Change-Set 4b) – 2026-12-28:

- **Die Piper-Engine ist jetzt wirklich an Bord:** Neues natives Modul
  `:native_piper`, das `libliveflow_piper.so` mit den von der Facade
  erwarteten `lf_piper_*`-Symbolen baut — damit endet das ehrliche
  Probe-Veto aus Change-Set 4 und mit installiertem Stimmen-Pack
  spricht Piper (die Einstellungen zeigen dann „Mit der
  Piper-Offline-Stimme gesprochen"). Gebündelt sind libpiper aus
  piper1-gpl v1.9.2, espeak-ng (Commit-Pin, statisch, nur
  Phonemisierung) und die vorgefertigte ONNX Runtime 1.22.0
  (offizielles Maven-AAR, Hash-geprüft geholt). Alle Pins stehen in
  `docs/flutter_native_ai.md`; das Fetch-Skript holt alle drei.
- **espeak-ng-Daten als Modul-Assets:** Das Stimmen-Pack enthält keine
  Phonemisierungs-Daten; ohne sie gibt es keine Sprache. Die
  `espeak-ng-data` (19 MB, aus denselben gepinnten Quellen auf einem
  Host generiert — ein Cross-Build kann sie nicht erzeugen,
  `tools/flutter/build_espeak_data.sh`) liegen als Assets im Modul,
  werden beim ersten TTS-Laden einmal in den App-Speicher extrahiert
  und per `ESPEAK_DATA_PATH` an die Engine übergeben. Fehlen sie, lädt
  die Stimme ehrlich nicht und die Geräte-Stimme spricht.
- **Ehrlicher Umfang:** Nur Stimmen mit `phoneme_type: espeak`
  sprechen über Piper. Die Pinyin-Stimme (zh) und die japanische
  Stimme brauchen Phonemisierungs-Daten (g2pW- bzw. OpenJTalk-
  Wörterbuch, ~107 MB), die upstream als Nachlade-Downloads angelegt
  sind und hier nicht gebündelt werden — diese Stimmen werden beim
  Laden ehrlich abgelehnt, die Geräte-Stimme übernimmt (gekennzeichnet
  wie gehabt).
- **Lizenz-Lage dokumentiert:** piper1-gpl und espeak-ng stehen unter
  GPL-3.0 (nicht MIT wie das alte rhasspy/piper); ONNX Runtime unter
  MIT. Die GPLv3-Pflichten für eine öffentliche Verbreitung sind in
  `docs/licenses_and_sources.md` als zu klärender Punkt festgehalten.
- **Vorab auf einem Host verifiziert:** Das auszuliefernde Modul wurde
  vor dem ersten CI-Build vollständig für Linux gebaut und hat mit
  echten Stimmen (Deutsch `de_DE-thorsten-medium`, Arabisch
  `ar_JO-kareem-medium`) echte, nicht-stille WAVs synthetisiert —
  inklusive Tempo-Pfad (`length_scale`) und der ehrlichen Fehlerpfade
  (fehlende Daten, falscher Phonemisierungs-Typ, Synthese vor dem
  Laden). Der Android-CI-Build bleibt der Compile-Nachweis für den
  NDK-Cross-Build und die Gradle-Verpackung.

Piper-Sprachausgabe (Audit Change-Set 4, Befund 20) – 2026-12-28:

- **Piper ist jetzt durchgehend verdrahtet:** Neuer
  `CompositeTtsBackend` als der eine gemeinsame Sprachdienst der App —
  Piper zuerst, OS-TTS (`flutter_tts`) als ehrlicher Fallback. Alle
  Vorlese-Pfade (Kids, Reader, Diary, Senior, Emergency, Recipes,
  Mushaf, Voice-Antworten) laufen darüber; der PanicStop stoppt auch
  Piper (eigener Player-Kanal, Segment-Stopp zwischen den Sätzen).
  Bisher wurde `NativeTtsResource` nirgends genutzt und das
  installierte 2,33-GB-Stimmen-Pack erzeugte keinen einzigen Laut.
- **Stimmen aus dem Pack, Sprache = App-Sprache:** Der
  `PiperVoiceLocator` wählt die Stimme aus dem installierten Pack nach
  einer dokumentierten Zuordnung (exakter Sprach-Tag vor Basis-Sprache,
  z. B. `en-GB` mit eigener Stimme vor `en`). 38 der 40 App-Sprachen
  haben eine Pack-Stimme; Kroatisch und Malaiisch haben keine — dort
  spricht ehrlich die Geräte-Stimme (im Python-Entwurf bereits als
  bekannte Lücke vermerkt). Eine Stimme ohne ihre `.onnx.json`-Konfig
  zählt nicht als installiert.
- **Tempo:** Der zentrale Sprechgeschwindigkeits-Faktor wirkt auf
  Piper über `length_scale = 1/Faktor` — derselbe Regler, dieselbe
  Wirkung wie bei der Geräte-Stimme.
- **Segmentierung:** Lange Texte werden mit dem satzweisen Splitter
  des Readers (Python-Parität: Abkürzungs- und Dezimal-Schutz)
  zerlegt, satzweise synthetisiert und in Reihenfolge abgespielt;
  Segment-Dateien werden danach gelöscht.
- **Native Kette geschlossen:** Bridge-Vertrag `TtsSynthesizer` mit
  `lengthScale`-Übergabe, echte Kotlin-Handler für
  `loadTts`/`synthesize`/`unloadTts` (Synthese auf einem
  Hintergrund-Thread), eigener Wiedergabe-Kanal
  `com.fouaadai.liveflow/tts_audio` mit zweitem MediaPlayer (keine
  vermischten Completion-Events mit dem Mushaf-Player) und
  JNI-Facade, die eine optionale `libliveflow_piper.so`
  (`lf_piper_*`-Symbole) lädt und `piper` im Runtime-Status nur dann
  meldet, wenn die Engine-Bibliothek wirklich an Bord ist.
- **Ehrliche Grenze:** Die Engine-Bibliothek selbst (ONNX-Runtime +
  espeak-ng-Phonemisierung) ist in diesem Build noch nicht gebündelt —
  das Pack enthält nur die Stimmen-Modelle. Bis ein natives
  Piper-Modul landet, meldet die Probe ehrlich „nicht verfügbar", die
  Geräte-Stimme spricht, und nirgends wird Piper behauptet. Die
  komplette Verdrahtung ist per Fake-Native-TTS Ende-zu-Ende getestet
  (Stimmenwahl inkl. Arabisch, Tempo-Umrechnung, Segmentierung,
  Stopp, Fallback, Engine-Kennzeichnung).
- **Sichtbarkeit:** Die Einstellungen zeigen unter dem
  Tempo-Regler, welche Stimme zuletzt gesprochen hat
  („Mit der Piper-Offline-Stimme gesprochen" / „Mit der
  Geräte-Stimme gesprochen", neue Texte in allen 40 Sprachen).

Whisper-Spracherkennung (Audit Change-Set 3, Befund 19) – 2026-12-28:

- **Whisper ist jetzt echt verdrahtet:** Das installierte Whisper-Pack
  (ggml-small, sonst ggml-base) wird über die native Bridge genutzt —
  `NativeSttResource` wird instanziiert, durch den Resource-Arbiter
  geladen und transkribiert aufgezeichnete WAV-Dateien. Bisher rief
  kein Dart-Pfad die gebaute Engine je auf; die Erkennung hing allein
  am OS-Recognizer.
- **Eigener Aufnahme-Pfad:** Neuer nativer Recorder (AudioRecord,
  16 kHz mono PCM16-WAV) mit Stille-Auto-Stopp (2,5 s nach Sprache),
  8-s-Kein-Sprache-Timeout und 30-s-Maximum; dazu die
  RECORD_AUDIO-Permission über denselben Kanal (Prüfen + Anfragen).
- **Ein gemeinsamer STT-Dienst:** Voice-Sheet, Scribe-Diktat und
  Chat-Eingabe laufen über denselben `CompositeSttBackend` —
  Whisper zuerst, OS-Recognizer als ehrlicher Fallback (Pack fehlt,
  native Engine fällt aus oder Whisper trägt die Sprache nicht).
  Permission-Verweigerung und Stille von Whisper sind echte Antworten
  und werden nicht doppelt erfragt.
- **Sprache = App-Sprache:** Die Erkennung wird auf die gewählte
  App-Sprache festgelegt (z. B. `en-GB` → `en`), nie auf die
  Systemsprache. Alle 40 App-Sprachen werden von den Whisper-Modellen
  getragen; für nicht getragene Sprachen gibt es eine ehrliche Ansage
  statt stiller Fremderkennung (neuer Fehlergrund
  `SttFailure.languageUnsupported`, eigene Texte in allen 40 Sprachen).
- **Ehrliche Zustände:** Das Voice-Sheet zeigt Lade-, Aufnahme- und
  Transkriptions-Phase (neuer Activity-Strom) und kennzeichnet im
  Ergebnis, ob das Offline-Modell oder der Geräte-Dienst erkannt hat.
  Ohne Pack wird nirgends behauptet, Whisper liefe.
- **Python-Parität:** AGC wie im `SttWhisper`-Vertrag (Peak-Ziel
  −6 dBFS, Gain ×1..×32, nur Verstärkung) und Idle-Unload des Modells
  nach 45 s über den Arbiter.

Modell-Chat (Audit Change-Set 2, Befund 2) – 2026-12-28:

- **Echter Chat-Screen statt Einzelfragen:** Neuer Screen „Chat"
  (Home-Kachel, im Gast-Modus gesperrt) mit Nachrichtenverlauf,
  Texteingabe (Spracheingabe per Mikrofon füllt das Eingabefeld,
  Senden bleibt bewusst), Senden/Abbrechen und ehrlichem Zustand
  „kein Modell aktiv" mit Weg zum Modelle-Screen.
- **Gesprächs-Engine mit Kontext:** Der Verlauf geht als Transkript an
  das Modell; das Kontext-Fenster des aktiven Modells wird respektiert
  — bei Überlauf fallen die ältesten Nachrichten als ganze Turns weg
  (Fenster beginnt immer mit einer Nutzer-Nachricht), hart gekürzt wird
  nur die Prompt-Kopie einer einzelnen überlangen Nachricht.
- **Token-Deckel ersetzt:** Die hart codierten 256 Token pro Antwort
  sind weg. Das Antwort-Budget wird aus dem echten Kontext-Fenster des
  geladenen Modells abgeleitet (64 Token Template-Reserve, mind. 512
  Token Eingabe bleibt frei, Antwort max. 1024; Eingabe zusätzlich auf
  die 1600-Token-Marke des Python-Context-Guards begrenzt) — 2048er
  Fenster: 1024 Antwort / 960 Eingabe; 1024er: 448 / 512.
- **Streaming:** Die Antwort wächst Token für Token in ihrer Blase
  (neuer nativer Stream-Pfad C → JNI → Kotlin EventChannel → Dart;
  ältere native Builds fallen ehrlich auf den blockierenden Pfad
  zurück). Abbrechen stoppt die Generierung; die Teilantwort bleibt
  als „Gestoppt" markiert erhalten. Halluzinierte Folge-Turns im
  Transkript-Format werden abgeschnitten.
- **Persistenz:** Der Verlauf liegt in der Nutzer-DB (Schema v4,
  Tabelle `chat_messages`) — er übersteht Screen-Wechsel und
  App-Neustarts; „Neues Gespräch" löscht ihn nach Rückfrage.
- **Neue Strings:** 9 `chat.*`-Schlüssel in allen 40 Sprachen
  (i18n-Parity-Test grün).
- **Tests:** 27 neue Tests (Chat-Engine, DB-Migration v4, Native-Bridge,
  Chat-Widgets); Suite 489/489, Analyze 0.

CI-Fix (Change-Set 1) – 2026-12-28:

- **Onboarding-Widget-Test umgebungsunabhängig:** Der Test wartete nach dem
  Sprachwechsel auf Deutsch mit einem festen Zeitbudget auf den Rebuild.
  `SettingsController.update` meldet Listener aber erst nach der
  DB-Persistierung — auf dem langsameren Windows-CI-Runner war das Budget
  um, bevor „Willkommen bei LiveFlow" erschien (alle anderen Assertions,
  inkl. `lang == 'de'`, waren bereits grün). Der Test wartet jetzt
  bedingungsbasiert (`settleUntil`), bis der deutsche Titel bzw. die Shell
  sichtbar ist; Prüf-Aussagen unverändert. Suite 462/462, Analyze 0.

Voice-Executor (Audit Change-Set 1, Befund 1) – 2026-12-28:

- **FastRouter-Intents werden jetzt ausgeführt:** Hinter der VoicePipeline
  sitzt eine Executor-Schicht (`IntentExecutor`, Registry/Dispatch). 25 der
  38 Intents tun wirklich etwas: Listen-, Kalender- und Tagebuch-Einträge
  werden geschrieben, die Rezeptsuche zählt den gesamten Bestand und öffnet
  die Treffer, Sure/Aya öffnen im Mushaf, Afasy-Wiedergabe/-Fortsetzen/
  -Wiederholen/Status laufen über den echten Player, Gebetszeiten werden
  echt berechnet, die Senior-Routine startet, Flashcards-Stand und
  Systemstatus werden echt beantwortet, Vorlesen startet, Schriftgröße und
  Theme wechseln, Zurück/Home navigieren, der Panik-Stopp (TTS/STT/Media)
  läuft, und Schritt-Befehle steuern offene Sessions (Gesundheit: weiter;
  Kochmodus: weiter/zurück/Pause — inkl. Mikrofon-Button in beiden
  Session-Screens).
- **Ehrlichkeit statt Echo-Fassade:** Die Pipeline spricht die
  Klassifikation nicht mehr zurück („timer_set (duration_sec=300)").
  13 Intents, deren Funktion noch fehlt, antworten klar „noch nicht
  verfügbar" (neuer Schlüssel `voice.not_available`, 40 Sprachen):
  Timer/Sleep-Timer (Scheduler folgt in Change-Set 5), Adhkar (Screen in
  Change-Set 6), Healthy-* (Feature fehlt), Lautstärke (kein
  Volume-Service in der App), Display aus (keine Helligkeitssteuerung),
  Afasy-Übersetzung (kein Umschalter vorhanden). Kein Intent tut mehr so,
  als wäre er ausgeführt worden; `VoiceResult.executed` trennt echt
  Ausgeführtes von ehrlich Abgelehntem, das VoiceSheet zeigt bei Erfolg
  „Lokal ausgeführt" (`voice.executed`).
- **Architektur zum Andocken:** `IntentActions`-Port (Produktion:
  `AppIntentActions` über `AppServices` — dieselben Feature-Services wie
  die Screens) und `IntentNavigator`-Port (Adapter wird von der
  HomeScreen registriert; Gast-Sperre und Modul-Lebenszyklus bleiben
  identisch zum Antippen). Spätere Change-Sets (Scheduler, Piper/Whisper)
  hängen sich an die Registry, ohne die Pipeline zu ändern.
  `AppServices.panicStopAll()` teilt die Stopper-Registrierungen mit dem
  Notfall-Screen; `addTask` schreibt optional die Menge (`quantity`), damit
  „2 kg Mehl" mit Menge in der Liste landet.
- **i18n:** 51 neue `voice.*`-Schlüssel × 40 Sprachen (Parity-Test grün);
  `voice.hint` nennt jetzt funktionierende Beispielbefehle (Liste statt
  Timer).
- **Tests:** 49 neue Executor-/Integrations-Tests (je ausgeführtem Intent
  mindestens einer gegen Fake-Services, Coverage-Test über alle 38
  Intents, Ehrlichkeits-Tests, End-to-End gegen echtes Bootstrap + echte
  DB); die Fassaden-Assertions in `voice_pipeline_test.dart` und
  `widget_test.dart` sind auf das ehrliche Verhalten umgestellt.
  Suite 462/462, Analyze 0.

Optimierungs-Runde (Gerätetest-Feedback) – 2026-12-28:

- **TTS-Tempo global verlangsamt:** Die Sprachausgabe lief überall mit
  der OS-Standardrate und war in allen Sprachen zu schnell. Neuer
  zentraler Faktor (`TtsSpeechRate`, Default 0,8×) auf dem einen
  geteilten TTS-Backend — wirkt damit auf Kids, Reader/Vorlesen,
  Tagebuch-Sprachzusammenfassung, Senior, Scribe, Emergency, Rezepte,
  Mushaf-TTS und Sprachantworten gleichermaßen. Persistierte Einstellung
  `speech_rate_factor` mit Regler unter Einstellungen → Barrierefreiheit
  (50–100 %); Umrechnung für flutter_tts (Rate 0,5 × Faktor) und Piper
  (`length_scale` = 1/Faktor) an einer Stelle dokumentiert.
- **Mushaf-Wiedergabe folgt der Rezitation:** Die laufende Aya wird als
  ganze Karte hervorgehoben (neuer `highlighted`-Modus der SectionCard)
  und die Ansicht scrollt automatisch mit — lädt dabei weitere Seiten
  nach und schreitet frameweise durch die lazy gebaute Liste, bis die
  Karte (samt Übersetzung) sichtbar ist. Das türkisfarbene Band quer
  über den Screenshots war das Leselineal (`ReadingRulerOverlay`, fix
  bei 42 % Höhe, Einstellung „Reading ruler") — kein Player-Element; es
  pausiert jetzt während der Wiedergabe, weil Highlight + Auto-Scroll
  die Führung übernehmen.
- **Mushaf-Player zeigt den echten Zustand:** Sind alle Ayat einer Sure
  lokal installiert (z. B. über das Archiv-Pack), verschwinden die rote
  Mirror-Warnung und die Download-Buttons; stattdessen steht dort der
  Hinweis, dass alles auf dem Gerät liegt und offline spielt (neuer
  i18n-Schlüssel `mushaf.audio_all_local`, 40 Sprachen).
- **Spracheingabe: ehrliche Fehlerursachen:** STT-Ergebnisse trennen
  jetzt Berechtigung fehlt (`voice.mic_denied` mit Handlungsanweisung,
  neuer Schlüssel `scribe.stt_permission_denied`), nichts verstanden
  (neuer Schlüssel `voice.not_recognized`) und Erkennung nicht verfügbar
  — statt wie bisher jede leere Erkennung als „Microphone permission
  denied" bzw. „Not understood" zu melden. Das Backend prüft die
  Berechtigung vor dem Zuhören und wertet `error_permission` aus; die
  Anfrage selbst löst weiterhin `initialize()` des Plugins aus
  (RECORD_AUDIO steht im Manifest). STT-Engine unverändert.
- **Rezepte ohne 25er-Kappe:** `searchRecipes` hatte `LIMIT 25` als
  Default — die Liste zeigte „25 recipes" von ~86.970, und Suchtreffer
  jenseits von Rang 25 waren unerreichbar. Jetzt: Pagination
  (Seitengröße 50, `LIMIT … OFFSET …`, stabile Sekundärsortierung
  `rank, id`) plus `countRecipes` über den gesamten Bestand; der
  Recipes-Screen zeigt die echte Gesamtzahl und lädt beim Scrollen
  nach (Lazy-Build bestand bereits). Neue i18n-Schlüssel:
  `settings.speech_rate`, `voice.not_recognized`,
  `scribe.stt_permission_denied`, `mushaf.audio_all_local`
  (je 40 Sprachen, Parity-Tests grün). Tests: 398 → 413.

Modell-Download für Direct-Download-Modelle wiederhergestellt – 2026-12-28:

- **Models-Screen:** Für direkt herunterladbare Modelle (z. B. Qwen 3.5
  0.8B) gab es in der App keinen Download-Weg mehr — die Karte zeigte
  nur „Not installed" ohne Button (der Fluss war bei der
  Wiederherstellung des Screens verloren gegangen; die Download-Strings
  lagen ungenutzt in allen 40 Sprachen vor). Neu:
  `AppServices.downloadModel()` lädt per DownloadManager (Resume,
  Pause/Abbrechen, Hintergrund-Fortschritt) nach `models/llm/` und
  verifiziert gegen den Registry-SHA-256; `discardModelDownload()`
  entfernt `.part`-Dateien. Die Modell-Karte zeigt für qualifizierte
  Modelle einen Download-Button mit Fortschritt, danach „Installed" +
  „Activate". Die Download-Quelle selbst war gesund (live geprüft:
  HTTP 200, Größe und ETag = Registry-Hash). 5 neue Tests.

Alafasy-Karten klar unterscheidbar (Manifest) – 2026-12-28:

- **`liveflow_manifest.json`:** Die beiden Alafasy-Einträge begannen mit
  demselben Titel (`Quran audio (Alafasy)` bzw. `… - archive pack`) und
  ließen sich auf der Update-Seite kaum auseinanderhalten — der
  Lazy-Deskriptor wurde versehentlich statt des Archiv-Packs angetippt.
  Titel jetzt mechanismus-klar: `quran.audio.alafasy` →
  `Quran audio (Alafasy) - per-ayah mirror download`,
  `quran.audio.alafasy.archive` →
  `Quran audio (Alafasy) - complete offline archive`. Beschreibungen und
  Changelogs beider Einträge entsprechend präzisiert (Archiv = einmaliger
  Download ~826 MB ohne Mirror; Lazy = segmentweiser Download, Mirror-URL
  in den Einstellungen nötig, mit Verweis auf das Archiv-Pack). Pack-IDs
  und alle Hashes unverändert. `manifest_version` → `2026.12.28.3`.

Archiv-Pack-Hash-Korrektur (audio-v1) + Mirror-Blockade im Update-Plan – 2026-12-28:

- **`liveflow_manifest.json`:** Der Part-Hash des Archiv-Packs
  `quran.audio.alafasy.archive` verzeichnete den auf der VM gebauten
  Tar-Container. Das tatsächlich im Release `audio-v1` liegende Tar wurde
  von der Laptop-Pipeline gebaut und ist als Container nicht byte-identisch
  (Windows-Tar-Metadaten: Member-Modus `0o666` statt `0o660`, dadurch andere
  Header-Prüfsummen) — die Installation brach mit SHA-256-Mismatch ab.
  Part-Hash auf den am echten Release-Tar gemessenen Wert korrigiert
  (Größe unverändert 865.218.560 B). Alle 6.236 Member des echten Tars
  gegen das Release-Manifest verifiziert: 0 Abweichungen, Inhalt gesund.
  `manifest_version` → `2026.12.28.2`.
- **Update-Plan:** Der Lazy-Deskriptor `quran.audio.alafasy` wird ohne
  konfigurierten Quran-Audio-Mirror jetzt als blockiert geführt
  (`blockedReason 'mirror'`, Install-Button deaktiviert, Hinweistext mit
  Verweis auf Mirror-Einstellung und Archiv-Pack, neuer i18n-Schlüssel
  `updates.mirror_not_configured` in allen 40 Sprachen), statt erst beim
  Installationsversuch mit der Roh-Fehlermeldung
  `AUDIO_SOURCE_NOT_CONFIGURED` zu scheitern. Das Archiv-Pack ist davon
  nicht betroffen.

Manifest-Hash-Korrektur (assets-v1-Audit) – 2026-12-28:

- **`liveflow_manifest.json`:** Der Member-Hash von `storage/kids_learn.db`
  (Pack `db.content`) stammte aus einem anderen DB-Build als die im
  Release-Tar ausgelieferte Datei — die Installation brach deshalb bei
  100 % mit einem SHA-256-Mismatch ab (Größe gleich, Inhalt per
  `integrity_check` intakt). Hash auf den im Archiv gemessenen Wert
  korrigiert. Voll-Audit aller Packs: 6/6 Parts und 82/83 Member korrekt,
  dies war die einzige Abweichung. `manifest_version` → `2026.12.28`.
- **Neu:** `tools/verify_manifest_hashes.py` — prüft Part- und
  Member-Hashes des Manifests gegen lokale Release-Archive, damit diese
  Inkonsistenzklasse vor einem Release auffällt.

Kompletter Feature- & Tabellen-Vollausbau (Folgeauftrag) – 2026-12-28:

- **DB-Schema v3:** Nutzer-DB-Version 2 → 3 mit idempotenter Migration
  (Kette 1 → 2 → 3). Neue Tabellen `kids_progress` (PK aus Profil/Aktivität/
  Item) und `scribe_pins` (Python-DDL + `sort_order` für die Pin-Reihenfolge)
  sowie Indizes auf den tatsächlich abgefragten Spalten. Die Migration
  überführt das bisherige `kids_progress_v1`-JSON aus `update_state`
  verlustfrei in die Tabelle (KV-Key bleibt als Rollback-Sicherung erhalten;
  defektes JSON bricht das Upgrade nicht ab). Migrations-Tests inklusive.
- **Kids:** `KidsProgressService` läuft jetzt auf der echten Tabelle
  (Upsert mit MAX-Sterne-Regel wie Python). Neu: **Kids-Canvas** als Port
  von `kids_canvas.py` — Malstudio mit 4 Werkzeugen, 10 Farben (mit
  TTS-Farbansage), 8 Stempeln, Undo, Bestätigungs-Gate für „Alles löschen",
  Auto-Speichern beim Verlassen und gespeicherten Zeichnungen als PNG +
  Index im eigenen Kids-Verzeichnis.
- **Scribe:** Neuer `ScribePinsService` (Anheften/Lösen/Reihenfolge/
  Abdunkeln, Aya-Pins über die Content-DB, Tagesimpuls) vollständig im
  `ScribeScreen` verdrahtet; **export_to_diary** schreibt den Tafeltext
  nach Bestätigung direkt ins Tagebuch (inkl. Embedding-Erzeugung).
- **Gebetszeiten:** `ContentRepository` liest jetzt `prayer_settings` aus
  `sacred_islam.db`; wirksame Einstellungen folgen der Vorrang-Regel
  Nutzer-DB > Content-DB > App-Defaults (inkl. Alert-Typen und
  Adhan-Auswahl); `adhan_schedule` liefert pro Gebet den Alert-Typ.
- **Reader & Tagebuch:** Gespeicherte `reading_clips` werden im
  Reader-Screen angezeigt (Öffnen, Satzsprung mit Persistenz, Löschen mit
  Bestätigung); `read_aloud` ist für Buch- und Clip-Sätze mit TTS
  verdrahtet; die Tagebuch-Zusammenfassung (`spokenSummary`) wird im
  Diary-Screen per TTS vorgelesen (inkl. Anhören-Button).
- **Senior-Modus:** Port von `senior_mode.py` — Medikamenten-Plan mit
  echtem Confirm-Flow („Einnahme bestätigen", persistiert in `update_state`,
  Bestätigungen zusätzlich im `health_logs`-Verlauf), CalmTouch-Debounce
  (1,2 s, tremor-sicher) auf dem Bestätigungs-Button und Trink-Erinnerung
  (120-Minuten-Regel auf Basis der `water`-Logs).
- **Notfall / Gast-Modus:** Echte App-Shell-Sitzungssperre — persistierter
  Gast-Modus mit PIN-geschütztem Austritt (gesalzenes SHA-256) und auf die
  Python-Allowlist beschränkter Navigation (Shell- und Home-Choke-Points),
  inklusive Banner und Neustart-Festigkeit. Keine Android-System-/
  Gerätesperre.
- **i18n:** 76 neue Keys in allen 40 Sprachen vervollständigt
  (868 Keys × 40 Sprachen, Paritätstest grün).

Funktions-Vollausbau – 2026-12-28 (alle vorgeplanten Funktionen in der Flutter-App):

- **Tagebuch & Vektorsuche:** `DiaryService` + Screen über `diary_entries`/
  `diary_embeddings`; das Embedding ist der exakte Dart-Port des Python-
  Verfahrens (deterministische gehashte Char-N-Gramme, dim=128, SHA-256,
  L2-normiert, Blob byte-kompatibel zu `struct.pack("128f")`,
  Modellname `liveflow-ngram-v1`) — vollständig offline, Cosine-Suche mit
  lazy erzeugten Vektoren.
- **Lernkarten SM-2:** `FlashcardService` + Lern-Session; SM-2-Übergänge
  1:1 aus dem Python-Kern (Ease-Formel, Intervall-Kette 1 → 6 → ×Ease,
  round-half-to-even, Cap 730 Tage).
- **Health Coach:** `HealthService` + Screen über `health_routines`/
  `health_logs` (Routinen-Sessions, Tages-Check-ins, Verlauf,
  Wochen-Summary, Pomodoro-/Atem-Pläne); Seed-Routinen aus der Python-
  Senior-Erweiterung (idempotent per Slug).
- **Gebetszeiten:** `PrayerService` als exakter Port der Python-Astronomie
  (Methoden MWL/ISNA/Egypt/Karachi, Asr-Faktor Standard/Hanafi,
  High-Latitude-Fallback) mit Golden-Tests gegen die Python-Referenz;
  Screen mit Tagesliste, Countdown und Standort-/Methoden-Einstellungen.
- **E-Book-Reader:** `ReaderService` + Screen über `books_library`/
  `book_sentences`/`reading_clips` (Import per Satz-Split wie Python,
  Positions-Persistenz, Clips).
- **Küche vervollständigt:** Portions-Skalierung (Python-`scale`, Faktor
  0,5–4,0, Half-Even-Rundung) und Schritt-für-Schritt-Kochmodus mit
  Countdown-Timern.
- **Kids-Praxismodus:** Sterne-Fortschritt (0–3, MAX-Regel wie Python)
  mit TTS-Feedback; Persistenz über das vorhandene `update_state`-KV,
  weil `kids_learn.db` in der App read-only ist (Tabellen-Vorschlag im
  Vollausbau-Bericht).
- **Scribe & Notfall:** `naive_polish`/`detect_writing_trigger` portiert
  (Polieren-Aktion im Editor, Notiz-Restore in den Editor); Notfall:
  Sperrbildschirm-Kurzinfo, Gast-Modul-Allowlist und „Alles stoppen"
  (PanicStop-Port über TTS/STT/Audio-APIs).
- **i18n komplett:** 792 Keys × 40 Sprachen vollständig belegt (vorher
  618 Keys, 33 Sprachen leer); Paritätstest (Sprachen × Keys +
  Platzhalter-Parität + RTL-Menge ar/he/fa/ur) läuft in der Testsuite mit.
- **Home:** Neue Modul-Kacheln für Tagebuch, Lernkarten, Gesundheit,
  Gebetszeiten und Reader.
- Verifikation: `flutter analyze` ohne Befunde, `flutter test` vollständig
  grün (288 Tests vor i18n-Abschluss; Endstand siehe Vollausbau-Bericht).

Ergänzung zum Vollausbau – 2026-12-28 (Präzisierungen):

- **Tagebuch-Embeddings:** definierter Lebenszyklus — Erzeugung bei der
  Anlage (`addEntry`), Neugenerierung bei Inhaltsänderung (neues
  `updateEntry`, Bearbeiten-Aktion im Detail-Sheet), Lazy-Backfill für
  Altbestände in der Suche; Fallback ist das lokale deterministische
  Verfahren selbst (kein Modell nötig), die LIKE-Schlüsselwortsuche
  findet jeden Eintrag unabhängig vom Vektor. Per Tests belegt.
- **Kids-Sterne:** Persistenz in der Nutzer-DB (`update_state`) jetzt
  zusätzlich per Test gegen die echte DB-Datei belegt (Schreiben →
  DB schließen → erneut öffnen → Stand vorhanden).
- **Reader:** Bibliotheks-Leerzustand als ausgewiesener Zustand mit
  Import-Hinweis (Text oben einfügen) statt bloßer Textzeile.
- **Gebetszeiten-Datenlage:** Die Berechnungsparameter (Koordinaten,
  Methode, Asr) pflegt die App in der Nutzer-DB; die `prayer_settings`-
  Tabelle der `sacred_islam.db` (Koordinaten/Methoden-/Alert-Felder)
  wird vom App-Code nicht gelesen — in der Abschluss-Matrix offen
  ausgewiesen.

Runde 2 – 2026-12-27 (Blocker-Runde nach Phase-1-Audit):

- **Build-Blocker behoben:** `app/lib/core/models/model_registry.dart`,
  `app/lib/core/models/model_compatibility.dart` und
  `app/lib/features/models/models_screen.dart` waren im Repo referenziert,
  aber nicht eingecheckt – sie sind wiederhergestellt und verifiziert
  (`flutter analyze` ohne Befunde, `flutter test` 142/142 grün,
  Flutter 3.41.8 / Dart 3.11.5).
- **Modell-Registry:** optionales 8B-Tier ergänzt (Qwen 3 8B Q4_K_M,
  4.794,9 MB, SHA-256 gegen die HF-API verifiziert) als `optional_models`
  für die 12-GB-Geräteklasse; die vier Standardmodelle sind unverändert.
- **Native Build reproduzierbar:** `tools/flutter/fetch_native_sources.ps1`
  lädt llama.cpp `v1.2.0` und whisper.cpp `v1.9.6` (Pins per GitHub-API
  und Header-Abgleich verifiziert) nach `app/android/third_party/`;
  Ablauf in `docs/flutter_native_ai.md`. `lf_llama.cpp` bleibt unverändert:
  Die dort genutzte `llama_batch_ext_*`-API ist am Pin die aktuelle
  Upstream-API (`llama_batch_init`/`llama_decode` sind dort deprecated).
- **Al-Afasy-Audio-Pack:** Konzept (`docs/quran_audio_pack.md`) und
  Build-Skript (`tools/quran/build_afasy_pack.py`) für ein
  PackInstaller-Archiv-Pack (separates Pack `quran.audio.alafasy.archive`,
  Tar-Teile < 2 GB, Hash-Manifest `quran/afasy_manifest.json`); der
  Lazy-Einzeldownload bleibt unverändert der optionale Mirror-Pfad.
  Audiodaten selbst werden lokal von Fouaad gepackt.
- **Lizenzen:** `docs/licenses_and_sources.md` angelegt (verifiziert vs.
  „zu prüfen" getrennt; Blocker: Piper-Stimmen einzeln, Al-Afasy-Rechte).
- **Korrekturen zum Stand 1.0.0** (Code war weiter als die Doku):
  Token-Ablage ist per Android-Keystore migriert (`SecureTokenStore`,
  Legacy-SQLite-Token wird migriert); Downloads laufen über einen
  Foreground-Service (`DownloadForegroundService`); Mushaf-Audio hat einen
  nativen Player-Controller (`AudioPlayerController`, eigener
  MethodChannel); die i18n-Datei enthält 616 Keys (nicht 586);
  Testanzahl ist 142 (nicht 124).
- Offen: native Binaries auf Windows bauen (Fetch-Skript + Release-Build),
  echte Geräte-Benchmarks, Produktions-Keystore, Lizenzprüfung der
  Inhalte/Stimmen, öffentliches Manifest-Hosting
  (siehe `docs/flutter_release_checklist.md`).

Runde 3 – 2026-12-28 (8B-Sichtbarkeit):

- **8B-Modell im Modell-Screen sichtbar:** Das optionale Qwen 3 8B
  (Q4_K_M, 4.794,9 MB) erscheint jetzt im Modelle-Tab in einer eigenen,
  beschrifteten Sektion „Optional — für Geräte mit viel RAM"
  (`models.optional_title`/`models.optional_subtitle`, de+en; i18n jetzt
  618 Keys). Die Kompatibilitäts-Ampel bewertet es mit derselben Engine
  und denselben Regeln wie die vier Standardmodelle
  (`ModelCompatibilityEngine.evaluateOptional`): Auf Geräten der
  12-GB-RAM-Klasse kann es empfohlen sein, auf kleineren Geräten ist es
  ehrlich als „Zu groß" markiert — inklusive Fallback-Vorschlag auf das
  größte passende Standardmodell. Die Standardauswahl bleibt unverändert
  bei vier Modellen (`registry.all`); der Zugriff auf die optionale Stufe
  läuft über `registry.optional`.

## Flutter App 1.0.0 – 2026-12-26

Erste vollständige, offline-first Android-App unter `app/` auf Basis des Python-Kerns
und des Release `assets-v1`. Der Python-Kern (`core/`, `modules/`, `ui/server.py`) bleibt
unverändert (1.482 Tests grün).

### Added

- **App-Gerüst (`app/`)**: Flutter 3.41.8 / Dart 3.11.5, Paket `liveflow`, Org
  `com.fouaadai` (Android `com.fouaadai.liveflow`), minSdk 24, targetSdk 36.
  Startet vollständig offline; die 6,4 GB Assets sind **nicht** in die APK eingebettet.
- **i18n & Barrierefreiheit**: 40 Sprachen aus `modules/i18n.py` exportiert (616 Keys),
  RTL (`ar`, `he`, `fa`, `ur`), Fallback-Kette exakt → Familie → `en` → Key,
  Themes (Hell/Dunkel/Auto/High-Contrast), Schriftgrößen, Blind-First-Modus,
  Untertitel- und Leselineal-Einstellungen, Onboarding in 4 Schritten.
- **Datenbanken**: beschreibbare Nutzer-DB `liveflow.db` (WAL, versionierte Migrationen,
  Schema v2) getrennt von read-only Content-DBs (`recipes.db`, `sacred_islam.db`,
  `kids_learn.db`, `query_only=ON`).
- **RAM-Kalkulator & Modell-Registry**: 4 Modelle von ultra-leicht bis groß
  (Qwen3.5 0.8B/2B/4B, Gemma 4 E2B) mit echten Größen/Hashes; Formel
  `Gewichte·1,05 + KV-Cache + Runtime-Overhead + OS/Audio-Puffer`; Ampeln grün/gelb/rot,
  konkreter Fallback-Vorschlag, Cloud-/Hub-Hinweis nur mit ausdrücklichem Opt-in,
  aufklappbare RAM-Aufschlüsselung.
- **Download- & Update-Engine**: manifestgesteuert, Mirror-Fallback, HTTP-Range/Resume,
  Pause/Fortsetzen, Abbruch mit Cleanup, Mehrteiler-Assembly, Streaming-Tar-Extraktor
  (SHA-256 on the fly) und ZIP, Pflicht-`SHA256SUMS`-Prüfung, transaktionales Staging,
  Atomic Swap + Rollback. „Nach Updates suchen" mit ETag/`If-None-Match`/304, Changelog,
  Downloadgröße, Speicher-/RAM-Kompatibilität, getrennte Kanäle `manifest`, `models`,
  `databases`, `packs`.
- **On-Demand-Lifecycle**: `ResourceArbiter` (Mutex, nur eine aktive Ressource),
  `ModelLifecycleManager` mit Unload bei Modul-/Moduswechsel; beim Schließen/Pausieren
  Session-Checkpoint, WAL-Checkpoint, Worker-Stopp.
- **Sprach- & KI-Pipeline**: FastRouter-Portierung (38 Intents, 105 Patterns, Parität
  mit `core/fast_router.py`, Unicode-Word-Boundaries), `VoicePipeline` mit lokalem
  Routing ohne LLM, OS-TTS (`flutter_tts`) / OS-STT (`speech_to_text`) als Fallback,
  ehrliche Meldung ohne lokales Modell, keine Cloud-Aufrufe.
- **Kernmodule**: Home/Briefing, Rezepte, Mushaf/Afasy, Kinder, Scribe, Notfall,
  Settings, Storage-Manager, Updates, Modelle, Onboarding.
- **Native Bridge**: MethodChannel `com.fouaadai.liveflow/device` und `/ai` in
  `MainActivity.kt`; die JNI-Anbindung (Module `:native_llama`/`:native_whisper`,
  dlopen-Fassade `liveflow_ai.cpp`, `NativeAi.kt`) ist implementiert und meldet
  `NATIVE_UNAVAILABLE`, solange die nativen Bibliotheken nicht gebaut sind.
- **Tests & Doku**: 14 Testdateien (124 Tests, `flutter test`), `flutter analyze` sauber;
  `docs/flutter_app_architecture.md`, `docs/pack_manifest_schema.json`,
  `docs/flutter_release_checklist.md`; Generator `tools/flutter/generate_assets.py`;
  Skripte `tools/flutter/test_all.ps1`, `build_android.ps1`, `release_android.ps1`.

### Known Limitations

- Native Binaries für llama.cpp/whisper.cpp/Piper fehlen (offener Punkt); lokale
  LLM-/STT-/TTS-Ausführung ist daher derzeit über die Bridge nicht verfügbar.
- Keine echten Geräte-Benchmarks; RAM-Formel ist konservativ, aber nicht gemessen.
- Release-Build ist mit dem Debug-Key signiert (Flutter-Template) – vor Store-Einreichung
  Produktions-Keystore konfigurieren.
- Downloads laufen über einen Android-Foreground-Service
  (`DownloadForegroundService`), kein WorkManager.
- Mushaf-Audio wird über den nativen `AudioPlayerController` abgespielt
  (eigener MethodChannel `com.fouaadai.liveflow/audio`); die Al-Afasy-Audiodaten
  selbst sind noch nicht veröffentlicht (Pack-Konzept: Runde 2, siehe oben).
- Manifest/Assets liegen im privaten Repo; Endnutzer benötigen Token oder einen Mirror.
- iOS-/Desktop-Builds sind nicht angelegt (Architektur ist darauf vorbereitet).

## assets-v1 – 2026-12-26

- GitHub-Release `assets-v1` mit 12 Assets (6.433 MB): Modelle, Content-Datenbanken,
  Rohdaten, venv und Werkzeuge; als Download-Quelle für die Flutter-App und
  `docs/flutter_app_architecture.md` dokumentiert.
- Release-Assets in `ASSETS.md` dokumentiert.

## Initial – 2026-12

- Python-Kern (FastRouter, i18n, Module, UI-Server) mit 1.482 Tests als privates Repo
  `FouaadAI/LiveFlow-Board` veröffentlicht.
