# LiveFlow OS – Vollständige System-, Feature- & Update-Referenz (`LiveFlow-v6`)

Dieses Dokument dient als verbindliche technische Referenz für Entwicklung, KI-Agenten, Build-Pipelines und System-Updates von **LiveFlow OS** auf der Hardware-Plattform **LiveFlow-v6**.

---

## 1. Hardware-Basis & Systemgrenzen (`LiveFlow-v6`)

* **Compute & Speicher:** Raspberry Pi CM5 8 GB RAM ohne eMMC mit WLAN (`CM5108000`) + `64 GB` microSD (`A1/V30`).
* **Mainboard & Display:** `Waveshare CM5-NANO-B` + `Waveshare 8-DSI-TOUCH-A` (`SKU: 30326`, `800 × 1280` IPS, 10-Point Touch, integrierter Audio-Verstärker über DSI) + `22-Pin 0.5mm FPC`-Kabel (`Type A`).
* **Funk:** `EBYTE TXWF-FPC-3710` interne Dual-Band-Antenne (`2.4G / 5.8G`, U.FL/IPEX).
* **Stromversorgung:** **3×** flache LiPo-Zellen mit PCM (`≤ 5,1 mm` Dicke, z. B. `505573` 2500 mAh oder `505080` 3000 mAh) + kompaktes `5V 3A` USB-C Lade-/Entlademodul + externer Power-Taster + Silikonlitze (`22 AWG` / `28 AWG`).
* **Passives Thermomanagement:** `ARCTIC TP-3` Wärmeleitpad (`1,5 mm`) + `15 × 15 × 2,0 mm` Kupferplättchen.
* **Audio (Ein- & Ausgabe):** **2×** Mini-Lautsprecher (`20 × 30 mm`, `8 Ohm`, `1W`) über `4-Pin SH 1.25 mm` direkt am Display + **1×** internes Mikrofon (`INMP441` I2S-MEMS an GPIO oder ausgelötetes Mini-USB-Mikrofon). *(Keine externe USB-Soundkarte, kein PAM8403, keine Akkus > 5,1 mm).*
* **Gehäuse:** 3D-gedruckte `Shell` + `FrontFrame` (`liveflow-v6.FCStd`) + **4×** N52-Neodym-Magnete (`Ø15 × 3 mm`).

### Striktes RAM- & Thermik-Budget (8.192 MB RAM, passives Kühlsystem)
* **OS + Wayland Kiosk + Touch-UI (`800×1280`):** ~900 MB
* **Lokales LLM (`llama.cpp`, `Q4_K_M`, 3B–4B):** ~2.500 MB (`--ctx-size 2048`, `--threads 3`, `mlock`)
* **STT (`whisper.cpp`):** ~400 MB (On-Demand / Idle-Unloading nach Inaktivität)
* **TTS (`Piper` ONNX) + Audio-Player (`mpv`/`ALSA`):** ~140 MB
* **Multilinguale Embeddings (`ONNX`):** ~120 MB
* **Freier System- & Datenbank-Puffer:** > 4.000 MB (kein Swapping auf die microSD-Karte)

---

## 2. Produktmodell & Globale Mehrsprachigkeit (All-Languages-Architecture)

### Offline-First Basis vs. Optionales Pro-Abo
* **Offline-First Basis (im Kaufpreis enthalten, 0 € laufend):** 100 % lokaler Betrieb nach Ersteinrichtung (`whisper.cpp` STT, `Piper` TTS, lokales `llama.cpp`-Modell `Q4_K_M`, lokale ONNX-Embeddings in SQLite, `recipes.db`, optionale Religions-Datenbanken sowie deterministischer Python-Fast-Router mit 0 ms LLM-Last für feste Funktionen).
* **Optionales Pro-Abo:** Hybrid-Umschaltung auf `GLM-5.3-Flash`, Smartphone-Companion-Anbindung, Browser-Zugriff sowie authentifizierte, rate-limitierte API-Endpunkte für eigene Programme und Automatisierungen.

### Sprachagnostisches System (Alle Sprachen weltweit)
* **BCP-47-Sprachcodes (`lang_code`):** Alle UI-Texte, Audio-Pakete, Rezepte, Bücher und Einträge nutzen standardisierte Sprachcodes (`en`, `de`, `ar`, `fr`, `es`, `it`, `tr`, `pt`, `ru`, `uk`, `ja`, `ko`, `zh`, `hi`, `fa`, `ur` …) statt fester Spalten für einzelne Sprachen.
* **Out-of-the-Box-Konfiguration (1–2 sofort einsatzbereite Sprachen):** Englisch (`en`) ist immer vorinstalliert und sofort aktiv; eine zweite Hauptsprache nach Wahl wird im First-Boot-Wizard (oder per Regional-Image) sofort bereitgestellt. Alle weiteren verfügbaren `Piper`-Stimmen und `whisper.cpp`-Profile sind modular nachladbar, um die 64-GB-SD-Karte nicht unnötig zu belegen.
* **LTR & RTL + Unicode:** Automatische Umschaltung zwischen Links-nach-Rechts (`dir="ltr"`) und Rechts-nach-Links (`dir="rtl"`) sowie `dir="auto"` für gemischte Inhalte, gestützt durch einen vollständigen Unicode-Schriften-Stack (`Noto Sans`, `KFGQPC Uthmanic Script HAFS`, `Noto Naskh Arabic`, `Noto Sans Hebrew`, `Noto Sans CJK`).

---

## 3. WLAN- & Plattform-Update-System (Datensicher, Inkrementell & Speicher-Schutz)

### Ziel & Kernprinzipien
Über die **Systemeinstellungen → System-Update** prüft das Gerät bei aktiver WLAN-Verbindung gegen den offiziellen **LiveFlow-Release-Endpoint** (Plattform-API / Manifest-Server), ob eine neue Systemversion vorliegt.

1. **Zero-Overwrite für Nutzerdaten (Strikte Trennung):**
   * Systemcode, UI, Audio-Treiber und Engine-Module liegen im Systemverzeichnis (`/opt/liveflow/app`).
   * **Alle Nutzerdaten, Datenbanken, Tagebücher, Lesezeichen, eigenen Rezepte, PINs und Einstellungen liegen strikt getrennt in `/var/lib/liveflow/user_data/`** und werden beim Update **niemals überschrieben oder gelöscht**.
   * Datenbank-Updates erfolgen ausschließlich über **idempotente Schema-Migrationen** (`ALTER TABLE` / neue Tabellen mit `IF NOT EXISTS`) bei bestehender Sicherung (`liveflow.db.pre-update.bak`).
2. **Speicherschonendes Delta-/Datei-Update statt Voll-Image-Flashen:**
   * Statt ein mehrseitiges komplettes SD-Karten-Image blind über die Karte zu kopieren (was viel freien Speicher und Schreibzyklen kostet), lädt der Updater ein **signiertes Release-Manifest (`manifest.json`)** mit Prüfsummen (`SHA-256`).
   * Es werden **nur geänderte, neue oder optimierte Dateien/Module** (Delta/Diff-Pakete) heruntergeladen und gezielt ersetzt. Veraltete/entfernte Dateien aus dem Manifest werden sauber entfernt (`prune`), sodass kein Datenmüll auf der 64-GB-SD-Karte zurückbleibt.
   * **Master-Image-Workflow für Produktion:** Auf dem Entwicklungs-PC wird parallel das aktualisierte **Master-Image** für Neuauslieferungen gebaut, während bestehende Geräte inkrementell über den Endpoint aktualisiert werden.
3. **Transaktionaler Ablauf & Rollback-Schutz:**
   * **Check:** Systemeinstellungen → *Nach Updates suchen* ruft `GET /api/v1/updates/check?device_model=liveflow-v6&current_version=...&lang=...` ab.
   * **Download & Verifikation:** Lädt nur geänderte Pakete in `/var/lib/liveflow/update_staging/` und prüft Signatur + `SHA-256`.
   * **Staging & Swap:** Stoppt die LiveFlow-Dienste sauber, sichert `liveflow.db`, tauscht die geänderten Dateien in `/opt/liveflow/app` aus, führt SQLite-Migrationen aus und startet die Dienste neu.
   * **Auto-Rollback:** Schlägt ein Health-Check nach dem Neustart fehl, stellt der Updater automatisch den vorherigen Stand aus `/opt/liveflow/releases/prev_snapshot` (nur Systemcode, Nutzerdaten bleiben unberührt) wieder her.

---

## 3b. Display-Theming, Audio-Komfort & Bedienbarkeit (8"-Touch, 1 W-Speaker, Mikrofon)

### Design-Modus (Hell / Dunkel / Auto) — ab First-Boot
* **Three-Mode Theme-Steuerung:** `light` (Tag, Pergament-Töne), `dark` (Nacht, gedimmte Flächen), `auto` (Umschaltung nach Tageszeit und optional nach Ambient-Licht). Wählbar bereits im First-Boot-Wizard (Schritt 2) und jederzeit über die Schnelleinstellungen-Leiste (Pull-Down oben rechts) oder System → Display umschaltbar.
* **Augenschonende Ansichten:** Mushaf-/Koran-Leseansicht und E-Book-Vorleser bieten pro Theme Papierton (helles Pergament, dunkle Tinte) und Nachtmodus (schwarzer Hintergrund, warmweiße/amberfarbene Schrift, reduzierter Harakat-Kontrast); dunkler Hintergrund NUR auf ausdrückliche Nutzerwahl, um Traditionstext nicht zu färben.

### Navigation, Notaus & Display/Audio-Entkopplung
* **Klare Zurück-Steuerung:** Dauerhaft gleichbleibender „Zurück“-Layer auf jeder Ansicht (links unten) mit Breadcrumb; Sprachbefehl „zurück" analog.
* **„Alles stoppen"-Notaus:** Eine zentrale, immer erreichbare Schaltfläche beendet sofort ALLE aktiven Audio-/Lesen-/Timer-/Rezitations-Vorgänge (Killswitch für `media_player`, TTS und laufende Timer) und kehrt zum Home-Canvas zurück.
* **„Display aus / Audio läuft weiter":** Bei ausgeschaltetem Display bleiben Audio-/Wecker-/Sprachfunktionen aktiv (Wake-on-Touch des Waveshare-DSI-Touch weckt das Display); Umschaltbar über Schnelleinstellungen oder Sprachbefehl.

### Getrennte Lautstärkeprofile mit Schutz gegen Übersteuern
* **Drei unabhängige Lautstärkekanäle (je 0–100):** (1) `system_tts` (Sprachausgabe/Piper), (2) `media_quran_books` (Rezitation, E-Books, Clips), (3) `alarm_prayer` (Wecker, Adhan, Gebetszeiten, Timer-Endsignal), im Kontext austariert (z. B. TTS senkt während Media-Ausgabe automatisch).
* **Soft-Limiter gegen Übersteuern auf den 2× 1 W/8 Ω-Lautsprechern:** DSP-Limiter in `audio/media_player.py` mit Peak-Schutz, sanftem Anstieg (Anti-Pop) und Master-Gain-Begrenzung (95 %) zum Schutz der Mini-Lautsprecher.

### Mikrofon-/Sprach-Statusanzeigen und Fehlerbehandlung
* **Klare Statusanzeige:** `Zuhören` (Ohr-Symbol pulsiert sanft), `Verarbeiten` (Spinner/STT läuft), `Sprechen` (Wellenform/TTS), `Abbrechen` (rotes X stoppt sofort) — Sichtwechsel ≤ 100 ms.
* **Robuste Fehlerbehandlung bei leiser/unklarer Sprache:** Einmalige Nachfrage („Tut mir leid, bitte wiederhole das."), nach 3 Fehlversuchen sanfte visuelle Hilfe mit Beispielbefehlen — kein Dauerton.
* **Offline = Normalzustand:** KEINE störenden „Kein Internet"-Popups; WLAN-/Update-Badges nur in der Schnelleinstellungs-Leiste; explizit online-abhängige Funktionen (Updates, Pro-AI, Nachladen) deuten dezent ein Cloud-Symbol an.

## 3c. Strom-, Akku- & Datensicherheit (microSD + SQLite-WAL-Schutz)

### Akku- vs. Netzbetrieb-Logik
* **Betriebsmoduserkennung:** Netzbetrieb (USB-C 5 V/3 A, voller Performance) vs. Akkubetrieb (Display-Dim nach 10 s Inaktivität, LLM nur auf Anfrage, reduzierte STT/TTS-Warmup-Zyklen).
* **Energiespar-/Schutzverhalten bei niedrigem Akku:** < 20 %: Hinweis-Banner, LLM/Rezitations-Downloads pausieren (Timer/Wecker priorisieren weiterhin). < 10 %: wiederkehrende „Bitte ans Netz hängen"-Erinnerung + Display-Helligkeit 40 %. Optionales Auto-Shutdown-Treshold (im First-Boot-Wizard setzbar, default 5 %).

### Sauberes Shutdown-/Reboot-Verhalten
* **Geordneter Stopp:** systemd stoppt alle LiveFlow-Dienste (UI, STT/TTS-Worker, LLM-Server, Timer-Dispatcher), `sqlite3 WAL checkpoint TRUNCATE` + `sync` + `umount` auf ALLE Datenbanken, erst dann System-Shutdown — Schutz gegen Korruption der microSD- und WAL-Datenbanken.
* **Power-Taster:** Langes Drücken (≥ 2 s) → Bestätigungs-Overlay mit „Speicher sichern…"-Progress; kurzer Klick während Betrieb hat keine Funktion (verhindert versehentliches Abschalten).

### Nachlade- & Speicher-Feedback (Stimmen, Pakete, Rezitationen, Updates)
* **Download-Dialog mit Fortschritt:** Beim Nachladen von Piper-Stimmen, Whisper-Modellen, Rezitationen (z. B. Alafasy) oder Updates: Fortschrittsbalken (MB/MB), Geschwindigkeit, geschätzte Restzeit, Rest-speicher-Anzeige und Abbrechen-Schaltfläche (partielle Downloads werden verworfen).
* **Speicher-Hinweise:** Vor Downloads > 50 MB: „Benötigt X MB; Y MB frei"; bei < 1 GB frei: Aufräumen-Hinweis (alte Sprachpakete/Rezitatoren entfernbar).

### Diagnose-/System-Ansicht & Test-/Demo-Seed-Funktion
* **System → Über & Diagnose:** OS-/App-Version, Modell/Kernel, Uptime, freier RAM/microSD, CPU-Temperatur-Verlauf (24 h Sparkline), Akkuzustand/Ladezustand, letzter Update-Status, Log-Auszüge (letzte Fehler/Infos), Selbsttest (Mikrofon-Aufnahme, Speaker-Ton, Touch-Kalibrierung, WLAN-Ping).
* **Optionale Test-/Demo-Seed-Funktion (nur mit 4-stelliger PIN im Diagnose-Tab):** füllt Kalender/Einkaufsliste/Tagebuch mit Beispiel-Einträgen, lädt je 1 Rezept, 1 Surenauszug und 1 Kids-Vokabel als Demo; alle Einträge als `demo_seed` markiert und mit einem Klick komplett wieder entfernbar (keine Vermischung mit echten Nutzerdaten).

---

## 3d. Blind-First & Accessibility-Engine (Blinde & Sehbehinderte)

**Ziel:** Ein blinder Nutzer kann LiveFlow-v6 vom Auspacken an **komplett ohne Sehkraft und ohne fremde Hilfe** einrichten und bedienen; Menschen mit Sehrest erhalten High-Contrast- und XL-Schrift-Modi. Zusätzlich zur visuellen UI ist **jedes Fachmodul zu 100 % sprachbedienbar** mit klaren gesprochenen Rückmeldungen.

### Zero-Sight First-Boot
* **Automatische gesprochene Begrüßung** beim allerersten Start (Standardstimme `de_DE` bzw. Regional-Image-Sprache): „Willkommen bei LiveFlow. Für den Blindenmodus sagen Sie: Blindenmodus." Begrüßung wiederholt sich zyklisch (60 s), bis Interaktion erfolgt.
* **Blindenmodus-Aktivierung** per Sprachbefehl („Blindenmodus", „Blind mode", „وضع المكفوفين", „mode aveugle" u. a.) **oder per 3-Sekunden-2-Finger-Touch** auf das Display (hardwarenah erkannt, auch vor WLAN/Sprachauswahl).
* **100 % sprachgeführter Setup-Wizard** danach: Sprache/Stimme wählen (Vorhören je Stimme), WLAN wählen + **Passwort-Eingabe per Buchstabier-/Ziffern-Assistent** (Buchstabe für Buchstabe vorlesen lassen, „weiter", „zurück", „fertig"), Zeitzone/Region, Thememodus (gesprochen vorgestellt), optionaler Religion-Modus, optionale 4-stellige PIN (ebenfalls buchstabier-assistent), Abschluss-Bestätigung mit zusammenfassender Rückmeldung.

### Akustische Signale & Screenreader-Interaktion
* **Eindeutige Earcons:** `MIC_OPEN` (Mikrofon offen), `PROCESSING` (Verarbeitung läuft), `CONFIRM` (Aktion bestätigt), `ERROR` (Fehler), `LIST_END` (Listenanfang/-ende erreicht), `NAV_TOP`/`NAV_BOTTOM` (Beginn/Ende einer Ansicht). Kurze, unterscheidbare Tonmuster, generiert ohne externe Dateien.
* **Touch-Explore (Screenreader):** Einmal antippen → Element wird vorgelesen (Name/Funktion/Aktionshinweis); Doppeltipp → aktiviert; Wisch nach links/rechts → vor/zurück im Fokus-Zyklus; Wisch nach oben/unten → blättern/scrollen; Zwei-Finger-Wisch → Zurück. Fokus-Position wird gemerkt.
* **Power-Taster = Mikrofon-Trigger:** Kurzes Antippen des Power-Tasters öffnet direkt das Mikrofon (auch bei ausgeschaltetem Display); langer Druck (≥ 2 s) bleibt Ausschalt-Overlay (Widerspruchsfreiheit mit §3c).
* **Sprach-Feedback-Disziplin:** Jede erfolgreiche Aktion wird kurz bestätigt (≤ 1 Satz), Fehler werden benannt („Timer nicht gesetzt — Grund: …") und bieten Wiederholungs-Geste; keine doppelten/überflüssigen Ansagen, Antworten im gewählten `lang_code`.

### Low-Vision-Modus (Sehrest)
* **Kontrast-Theme `high_contrast`:** maximale Farbkontraste (schwarz/weiß/gelb-Akzent), keine Grautöne, dicke Fokusränder.
* **Skalierbare Schriftgrößen:** `normal` / `large` (1,25×) / `xl` (1,6×), systemweit inkl. Mushaf-UI-Elemente (Arabischer Text skaliert separat); Einstellbar im First-Boot und in System → Bedienbarkeit.

### Module-Verpflichtung (Voice-Parität)
* Alle Fachmodule — Koran/Mushaf, Gebetszeiten, Adhkar, Tasbih, Rezepte, E-Books/Clips, Tagebuch, Listen, Kalender/Wecker, Flashcards, Health, Diagnose, Einstellungen, Kids (Eltern-Teil) — müssen:
  1. jede Kernfunktion per Sprachbefehl (Fast-Router-Intent) ausführen,
  2. jede Rückmeldung gesprochen ausgeben (`AccessibilityVoiceEngine`),
  3. Touch-Explore-Announcement-Texte liefern (Elementname + Aktion), und
  4. ohne Bildschirm vollständig bedienbar sein (Gate-Test erzwingt das).

---

## 3e. Productivity-App-Management & Pro-User Tablet-Controller

### On-Demand Productivity-Apps (64/128 GB microSD, RAM-Disziplin)
* **Kuratierter ARM64-Katalog (keine Social-Media-Apps, keine Autostart-Daemons):** Text: `abiword` (~15 MB, ARM64), Tabellen: `gnumeric` (~20 MB), optional `libreoffice-writer`/`libreoffice-calc` (~350 MB je, nur wenn Nutzer auf SD bestätigt) oder `onlyoffice-desktopeditors` als ARM64-Option; schlanker PDF-Viewer (`evince`/`qpdfview`, ~12 MB). Katalog in `setup/productivity_apps.py` mit Größe/Install-Quelle/Startbefehl; Install nur on-demand via `setup/package_manager.py`-Contract (Download-Fortschritt + Speicher-Hinweis wie §3c).
* **Auto-Close-Lebenszyklus (0 RAM-Restlast):** Beim Verlassen einer App (Fokus weg + ≥ 30 s Idle oder UI-Exit) werden `save`-Hook (Dokument-Sicherung, Graceful SIGTERM mit 5-s-Timeout, danach SIGKILL) ausgeführt und der Prozess vollständig beendet; `AppLifecycleManager` überwacht Fokus/Zombies und erzwingt `RAM-Budget` (Produktiv-Apps zusammen ≤ 700 MB; Einzel-App ≤ 500 MB) mit Budget-Verweigerung bei Überschreitung.
* **Blockliste (hart):** Social-Media-/Dauer-Hintergrund-Kategorien (`social`, `streaming`, `messenger`, `auto_start_daemon`) sind per Konstanten-Blockliste im Manager gesperrt — Launch-Versuch wird abgelehnt und (Blind-First-konform) gesprochen begründet.

### LLM-Exklusiv-Priorität (`core/llm_resource_arbiter.py`)
* Sobald eine lokale `llama.cpp`-Inferenz aktiv ist (Signal von `brain/agent_self_monitor`/llm_worker), pausiert der Resource-Arbiter alle nicht-kritischen Hintergrundprozesse (Task-Pause via `SIGSTOP`/proc-Handle, oder Beenden bei Nicht-Pausierbaren) und gibt sie nach Abschluss + 10 s Cooldown wieder frei (SIGCONT).
* Geschützt bleiben immer: Audio-Pfad (`media_player`, SoftLimiter, TTS-STT-Worker), AccessibilityVoiceEngine, PanicStop-Registry, SystemGuard/Thermik — diese sind `PROTECTED` und werden nie pausiert; deklarierte `CRITICAL`-Arten (Wecker/Adhan/Timer-Scheduler) laufen weiter.
* Arbitrage-Reihenfolge: 1) Productivity-Apps pausieren/beenden, 2) Sync/Downloads pausieren, 3) Vektorsuche/Embeddings pausieren; Wieder-Reihenfolge invers (kürzeste erst). Health: CPU-Budget-Gate aus §3b bleibt aktiv — Arbiter pausiert maximal `MAX_PAUSE_SETS` parallel.

### Pro-User AI Tablet-Controller (`core/pro_tablet_controller.py`, Pro-Abo)
* **Strukturierte Aktions-Schnittstelle** für den authentifizierten Pro-User-Agent: Module/Apps öffnen & schließen, Dokumente/Tabellen anlegen (in Productivity-Apps oder Module wie Diary/Listen), Theme/Timer/Wecker/Mushaf/Rezepte/Diagnose steuern, Texte vorlesen; jede Aktion liefert strukturiertes Ergebnis + gesprochene Rückmeldung (Blind-First-Parität).
* **Strikte Privacy-Sandbox:** Persönliche Daten (Tagebuch-Inhalte, Kalender-Einträge, Listen, PINs, private Dokumente) verlassen das Gerät **niemals** — der Controller blockiert jeden Export/Weiterleitungs-Aufruf (`exfiltrate`-Guard) und meldet den Block gesprochen.
* **Bestätigungs-Pflicht:** destruktive/System-Aktionen (Löschen, Shutdown/Reboot, Update-Auslösung, PIN-Änderung, Kids-Mode-Exit, Demo-Seed-Reset) erfordern eine explizite Nutzerbestätigung (Confirm-Callback/`confirm_token`); ohne Bestätigung wird die Aktion mit klarem Hinweis abgelehnt.

---
---

## 4. Interaktiver KI-Agent: Selbst-Monitoring, Checkpoints & Context-Guard

Damit die KI interaktiv Aufgaben ausführen, schreiben, steuern und mehrstufig planen kann, ohne das Kontextfenster aufzublähen oder das passiv gekühlte CM5 zu überlasten:

* **Context-Guard (`context_guard.py`):** Begrenzt den Input strikt auf maximal ~1.600 Tokens pro Schritt. Nach jeweils **4 Interaktionsschritten** oder bei Überschreiten von **1.100 Tokens** wird der Zustand in einen kompakten **JSON-Checkpoint** in SQLite (`session_checkpoints`) verdichtet (`active_goal`, `completed_steps`, `pending_action`, `ui_state`). Ältere Rohdialoge werden verworfen; komplexe Aufgaben laufen als atomare Mikro-Schritte.
* **Agent-Self-Monitor (`agent_self_monitor.py`):** Prüft vor jeder KI-Inferenz Temperatur (`/sys/class/thermal/thermal_zone0/temp`), RAM-Auslastung und Antwortlatenz:
  * `< 65 °C`: Normalbetrieb (`max_tokens=350`, `threads=3`).
  * `65–74 °C`: Drosselmodus (`max_tokens=160`, `threads=2`).
  * `≥ 75 °C`: Automatische Pause des lokalen LLM und Fallback auf den **0-ms-Fast-Router** bis zur Abkühlung `< 62 °C`.

---

## 5. Alle Module & Features im Überblick

### A. First-Boot-Wizard (Einrichtungsprozess)
1. Auswahl von **Englisch (`en`)** + optionaler **zweiter Hauptsprache** (alle 40 Sprachpakete via BCP-47, automatisches `LTR`/`RTL`).
2. Zeitzone, Einheiten (`°C/°F`, `kg/lb`, `24h/12h`) & Region **+ Theme-Modus (`light`/`dark`/`auto`) mit Sofort-Vorschau**.
3. Optionales WLAN (für Updates, Nachladen weiterer Sprachen/Rezitatoren/Rezepte oder Pro-Abo; danach 100 % offline nutzbar).
4. Audio-, Lautsprecher- (`Piper`) & Mikrofon-Test (`whisper.cpp`) + Sensorcheck.
5. Nutzerprofil, Tagesrhythmus, optionale **4-stellige PIN** & **optionale religiöse/spirituelle Ausrichtung** (Keine / Islam / Christentum / Judentum).
6. Initialisierung der SQLite-Datenbanken im WAL-Modus & Start des Live-Canvas.

### B. Optionale Religions- & Spiritualitäts-Engine (Modular & Offline)
* **Islam (Vollausbau):**
  * **Echte Mushaf-/Koran-Ansicht:** Offizielle `KFGQPC Uthmanic Script HAFS`-Schrift mit vollständiger Tashkeel-/Tajweed-/Waqf-Zeichensetzung, Vers-Rosetten (`﴿١﴾`), Suren-Bannern, Juz'/Hizb-Markierungen und **604-Seiten-Mushaf-Layout** auf `800×1280` (inkl. Nacht-/Pergamentmodus).
  * **Audio- & Vers-Synchronisation + Auto-Bookmark:** Hebt die aktuell rezitierte Ayah farblich hervor, blättert automatisch um, speichert den Lesestand automatisch und bietet einen **Hintergrund-Hörmodus („Zuhören bei Hausarbeit / Arbeit“)** mit gedimmtem Display und Sprach-/Touch-Steuerung.
  * **Gebetszeiten, Adhan & Ton-Auswahl:** Lokale Gebetszeitenberechnung ohne Internet; pro Gebet frei wählbar: **Adhan**, **kurzer Ton**, **langer ruhiger Ton** oder **nur visuelle Anzeige**.
  * **Adhkar & Tasbih:** Verifizierte Morgen-/Abend-/Gebets-/Schlaf-Adhkar mit Quellenangabe, Audio-Wiedergabe und Zähler.
* **Christentum & Judentum (Optional):** Verifizierte Primärtexte (z. B. Bibel-Ausgaben bzw. Tanach/Sefaria), Tageslesungen/Wochenabschnitte, lokale Zeiten (z. B. Schabbat/Zmanim oder Stundengebet-/Meditations-Signale) und ruhige Ton-/Textansichten.

### C. Globale Rezepte, Medien, Alltag, Gesundheit & KI-Canvas
1. **Globales Offline-Kochbuch (`recipes.db` + FTS5):** Rezepte aus allen Ländern und Kulturen, Suche nach Name/Zutaten/Küche/Filter, Portionsrechner (`0.5×`–`4×`), Einkaufslisten-Export, automatische Schritt-Timer, Sprachführung sowie **Bearbeiten & Hinzufügen eigener Rezepte** auf dem Gerät.
2. **Offline E-Book-Vorleser (One-Active-Book):** Lädt jeweils ein Buch, liest mit `Piper` vor, markiert den aktiven Satz synchron, speichert Lesezeichen und gibt Speicher nach Abschluss frei.
3. **Clip- & Lese-Queue:** Speichert längere Texte zum Lesen und Hören mit Satz-Synchronisation.
4. **Voice-Tagebuch & Semantische Suche:** Lokale Transkription (`whisper.cpp`), multilinguale ONNX-Embeddings in SQLite, Direkt-Treffer ohne LLM oder kurze Zusammenfassung.
5. **Gedanken-Spiegel:** Stellt frühere und neuere Tagebucheinträge zum selben Thema gegenüber.
6. **Automatische Tag-Erkennung:** Ordnet Einträge regelbasiert Tags (`#idee`, `#gesundheit`, `#aufgabe`, `#tagebuch`) zu.
7. **Schnell-Notiz, Einkaufs- & To-do-Liste:** Per Sprache oder Touch anlegen und abhaken.
8. **Offline-Kalender, Wecker & Erinnerungen:** Lokale Termin- und Alarmverwaltung (inkl. `.ics`-Import).
9. **Multilingualer Lernkarten- & Vokabel-Trainer:** Abfrage und `Piper`-Aussprache für beliebige Sprachpaare/Themen.
10. **Stille Mikropausen & Fokus-Radar:** Visuelle Pomodoro- und Sitzpausen-Timer (Wasser, Augenruhe, Bewegung).
11. **Health-, Fitness- & Routine-Coach:** Workout-, Dehn-, Atem-Timer (z. B. 4-7-8) sowie Protokoll für Training, Gewicht und Gewohnheiten.
12. **Einschlaf- & Ruhemodus (Sleep-Timer):** Dimmt Display stark ab, spielt optional ruhige Inhalte ab und schaltet sauber ab.
13. **Tages-Briefing (Morgen-Check):** Termine, offenes Buch, Tagesziel und Tagebuch-Rückblick auf einen Blick.
14. **Wochenrückblick & Aktivitäts-Verlauf:** 7-Tage-Auswertung aus SQLite.
15. **Akku-, Temperatur- & System-Monitor:** Überwacht CPU-Temperatur, RAM, Speicher und Akku inkl. Schutzwarnung.
16. **Schnell-PIN & Privat-Modus:** Blendet persönliche Inhalte per 4-stelliger PIN oder Toggle sofort aus.
17. **Live-Canvas & Lokales LLM / Pro-Abo:** Rendert dynamische UI-Karten auf `800×1280`, nutzt lokal `llama.cpp` (`Q4_K_M`, kleiner Kontext) und erweitert sich im Pro-Abo um `GLM-5.3-Flash`, Handy/Browser und limitierte API-Endpunkte.

---

### D. LiveFlow Kids – Kinder-Sprach-, Bild- & Schreibtrainer (inkl. Kids-Focus-Mode)
* **Vier Lernwelten:** Bild-Wörterbuch (konkrete Alltagsobjekte aus Tiere, Essen, Farben, Zahlen, Körper, Fahrzeuge, Natur – mit lokal gespeicherten Icons in `ui/assets/kids/`, mehrsprachigen Wörtern per BCP-47 inkl. **grammatischem Artikel** (`der/die/das`, `الـ`, `le/la`, `el/la`), Silbentrennung und Piper-TTS-Aussprache), Alphabet- & Phonics-Training (lateinische, arabische und weitere Alphabete mit Lautwert, Beispielwort, Bildverknüpfung und SVG-Pfad-Daten zum Finger-Nachzeichnen), Nachsprech-Trainer mit Mikrofon-Abgleich (`whisper.cpp`, Einzelwort-Ähnlichkeit) und Bilder-Raten/Quiz-Modus mit kindgerechtem Sternchen-Fortschritt (`kids_progress`).
* **Intelligenter Kids-Focus-Mode:** Aktivierung pausiert/entlädt alle nicht benötigten Hintergrundprozesse (lokales LLM `llama.cpp`, Vektorsuche/Embeddings, Hintergrund-Syncs, Erwachsenen-Benachrichtigungen) für minimale CPU-Last, keine Thermik-Last und maximale UI-Geschwindigkeit. Private Bereiche (Tagebuch, Notizen, Einstellungen) werden gesperrt; Verlassen nur über **4-stellige Eltern-PIN** oder Eltern-Rechenaufgabe (`modules/kids_mode.py` mit `brain/system_guard.py`).
* **Datenbasis:** `tools/build_kids_db.py` → `storage/kids_learn.db` (Tabellen `kids_vocabulary`, `kids_alphabet`, `kids_progress`) aus lizenzsauberen offenen Quellen (Unicode-CLDR-Annotationen für mehrsprachige Bilder-Wörter, OpenMoji-SVG-Icons, Wiktionary-/CLDR-Artikel- & Silbendaten, Noto-Glyphen als SVG-Pfade).

---

## 5f. Phase 8: Systemsteuerung, Inklusion & Alltags-Module

* **Mikrofon-Stummschaltung („Hört nichts mehr") — `core/shortcuts.py` + `audio/stt_whisper.py` + `modules/system_guard.py`:** Expliziter `mic_muted`-Zustand zusätzlich zur Hardware-Trennung: Mute schließt den Audio-Capture-Stream (Geräte-Laufzeit), entlädt `whisper.cpp` sofort (`_unload()`) und blockiert JEDE Wake-/STT-Aktivierung (`transcribe()`/`wake()` → None). Freigabe nur per Touch-Badge, `Ctrl+M` oder Power-Taster-Kurzdruck. Unmissverständliche Anzeige: durchgestrichenes Mikrofon-Symbol + Status-Badge (kiosk-shell `mic-muted-badge`) und akustisch (Earcon NAV_TOP/MIC_OPEN + gesprochene Ansage „Mikrofon ausgeschaltet"/"eingeschaltet" via i18n in allen 40 Sprachen).
* **Power-Taster (3 Stufen) — `PowerButtonMachine` (`core/shortcuts.py`):** Kurz (< 0,6 s) öffnet Mikrofon/STT (hebt Mute nach Bestätigung auf, funktioniert auch bei Display-aus); Doppeldruck (< 0,5 s Abstand) löst sofort `PanicStop` aus; langer Druck (≥ 2 s) öffnet das Shutdown-Bestätigungs-Overlay (Blind-First: gesprochene Bestätigung, `SystemGuard.shutdown_confirmation()` → gestufte Sequenz: systemd-Stop → `PRAGMA wal_checkpoint(TRUNCATE)` auf allen 4 DBs → `sync`/`umount` → `poweroff`).
* **Kontextabhängige Tastatursteuerung — `ShortcutDispatcher` (`core/shortcuts.py`) + `ui/server.py`:** Lese-/Mushaf-Modus hijackt `ArrowLeft/Right/Up/Down` + `PageUp/PageDown` dediziert fürs Blättern (RTL invertiert links/rechts), Buchstaben-Shortcuts ohne Modifier sind im Lesemodus deaktiviert. Global (außerhalb Textfelder): `Esc`/`Ctrl+.`=PanicStop, `Ctrl+Space`/`F4`=Mikrofon, `Ctrl+M`=Mute, `Alt+←`=Zurück, `Ctrl+H`=Home, `Ctrl+B`=Blind-First, `Ctrl+Shift+D`=Display-aus, `Ctrl+L`=Touch-Lock, `Ctrl+1..9`=Direktstart (1 Mushaf … 9 Dokumente), `Ctrl+F`=Schnellmerker, `Ctrl+N`=Neu, `Ctrl+S`=Speichern, `Ctrl±`=Schriftgröße, `Ctrl+Shift+T`=Theme, `F1`/`Ctrl+/`=Hilfe-Übersicht (sichtbar + vorlesbar, i18n).
* **Verbindliche 40-Sprachen-Regel — `modules/i18n.py` + `tests/test_40_languages_parity.py`:** Zentrale Lokalisierungs-Schicht mit `LANG_40` (Spiegel von `language_packs`), RTL-Erkennung (ar/he/fa/ur + Varianten) und Fallback-Kette exakt→Familie→en→Key. Jedes neue/bestehende Modul, alle UI-Labels, Untertitel, Farbnamen (Kinder-Zeichner) und Spoken-Prompts lösen darüber auf. Paritäts-Test sweep-t systematisch alle 40 Codes × alle Keys („X/40 resolved"-Zähler).
* **Neue inklusive & Alltags-Module:**
  * `modules/kids_canvas.py` — Kinder-Zeichner (800×1280): Farbpalette mit gesprochenen Farbnamen (40 Sprachen), Filzstift/Wachsmalkreide/Neon/Radierer, Zauber-Stempel, Undo-Verlauf, Bestätigungs-Dialog vor „Alles löschen", PNG-Speicherung im Kids-Verzeichnis, Eltern-PIN für Löschen/Export, Auto-Close beim Verlassen (0 Restlast) und `pause()/resume()`-Hooks für die LLM-Ressourcen-Priorität; registriert in `SystemGuard`/`Diagnostics`.
  * `modules/quick_finder.py` — „Was habe ich verlegt?": Gegenstand+Ablageort per Sprache/Touch merken („Merke: Reisepass in der blauen Mappe"), Abfrage („Wo liegt der Reisepass?") per Stimme + großer Anzeige; eigene SQLite-DB mit Upsert/Fuzzy-Kandidaten.
  * `modules/quick_notes_calc.py` — Diktier-/Vorlese-Notizblock (strikt getrennt vom Tagebuch, Vorlese-Zähler) + Offline-Rechner für Kocheinheiten (g/ml/Tassen/EL/TL), Prozentrechnung und manuell gepflegte Offline-Währungsfaktoren (EUR-Pivot, 10 Währungen).
  * `modules/daily_briefing.py` — Tages-Briefing: Termine, offene Aufgaben, Medikamenten-Erinnerung, Gebetszeiten (falls Religion aktiv) + Geräte-Zustand (Akku %, Temperatur °C, freier GB) in klarer Alltagssprache (gesprochen + Karte).
  * `modules/visual_alerts.py` — Gehörlosen-/Schwerhörigen-Schicht: Vollbild-Puls-Signale mit Icons (Timer/Alarm/Adhan/Fehler) und dauerhafte große Live-Untertitel für ALLE gesprochenen TTS-Ausgaben (bindet `AccessibilityVoiceEngine.announce` transparent).
  * `modules/senior_mode.py` — Senioren-Modus: Touch-Entprellung gegen Zittern (Doppeltipp-Kollaps), reduzierter Start mit 4–6 XL-Kacheln, Medikamenten-/Trink-Erinnerung mit echter Bestätigung („Einnahme bestätigen").
  * `modules/reading_ruler.py` — Leselineal (Zeilen-Fokus mit Abdunkelung, 5-%-Schritte, Klammerung am Viewport), langsame Vorlese-Geschwindigkeit 0,75× und Ein-Schritt-Reizarm-Modus (UI-Deko aus).
  * `modules/travel_emergency.py` — Gast-Modus (nur öffentliche Module: Mushaf/Rezepte/Reader/Prayer/Rechner; niemals Tagebuch/Notizen/Einstellungen) + Offline-Notfallkarte (Kontakte, Allergien, Blutgruppe, Vorerkrankungen; PIN-geschützt ODER Sperrbildschirm), Offline-Währungsrechner und IANA-Zeitzonen-Umschaltung (zoneinfo).
* **UI-Integration (`ui/server.py`):** 27 neue API-Routen (`/api/mic*`, `/api/power/button`, `/api/shortcuts/*`, `/api/canvas/*`, `/api/finder/*`, `/api/notes/*`, `/api/calc`, `/api/senior*`, `/api/reading_ruler`, `/api/guest/enter`, `/api/emergency/*`, `/api/travel/*`, `/api/briefing`, `/api/captions`, `/api/alerts`), Mikrofon-Mute-Badge + Live-Untertitel-Leiste in der Kiosk-Shell, alle Eingaben validiert, Blind-First-Sprachparität überall.

---

## 5g. Phase 9: Notfall-Mehrfachdruck, Voice-Notfallziel & SIM/LTE-Modem

* **6–10-fache Tastenauslösung (`core/emergency_trigger.py`):** Konfigurierbare `min_presses` (6..10, Standard 8) in einem Zeitfenster (`EMERGENCY_WINDOW_S=6,0 s`, `INTERVAL_MAX_S=1,2 s`, injizierbare Uhr). JEDER Tastendruck gibt unmittelbar akustisches Feedback (Earcon über die AccessibilityVoiceEngine) und ein Zustandsdiktat (Zählerstand, Fortschritt) für die visuelle Zähleranzeige („3 von 6“). Zähler-Reset sauber bei Zeitablauf (Fenster oder Interval) oder aktivem `2s-Touch-Lock` (Grund im Resultat); absichtlich geringe Fehlauslösungsrate (absichtsbasierte Schwelle).
* **Voice-Notfallziel (Setup bei der Einrichtung):** Wizard-/Setup-Flow wählt das Ziel (Vertrauensperson oder Betreuungs-/Zentralkontakt), liest die Auswahl zur Bestätigung vor und speichert sie lokal (injizierbar); bei jeder Auslösung wird das Ziel vorgelesen. Notfall-Ablauf: lokaler Alarm (Vollbild-Puls via `VisualAlertEngine`) + Vorlesen der Offline-Notfallkarte (`EmergencyCard`) + Kontakt-Hook. **Fallbacks verbindlich:** kein Netz (Probe injizierbar) → sofortige Meldung „Kein Netz / kein Mobilfunk“ + lokaler Alarm + Offline-Karte (Kontakt-Hook NICHT aufgerufen); Ziel nicht erreichbar → sofortiger lokaler Alarm + klare Statusmeldung. Kein Dauerton, keine Warteschleife.
* **Mikrofon-Interaktion im Notfall:** Während aktivem `mic_muted` meldet der Notfallkanal den Zustand klar („Mikrofon ist aus — Notfallfreigabe“), gewährt ausschließlich für den Notfall einen temporären Bypass (`emergency_bypass_begin()`, `emergency_bypass_end()`) und stellt danach exakt die normale Mute-Logik wieder her; außerhalb des Notfalls bleibt die normale Mute-Logik unberührt.
* **SIM/LTE-Modem-Schnittstelle (`core/modem_manager.py`):** Software-/Schnittstellenarchitektur für ein externes 4G/LTE-Modem mit Push-Push-SIM am CM5: Modem-Erkennung (Geräte-Probe injizierbar), SIM-Status-FSM (keine Karte → PIN nötig → bereit → registriert/roaming/abgelehnt), Signalqualität (0–5 aus RSSI), Voice-/Anruf-Hook (`place_call()` mit strukturiertem Ergebnis-Contract). **Diagnostics-/Geräte-Check** zeigt vollständig und nachvollziehbar: Modem erkannt?, SIM eingelegt/registriert?, Signalqualität und der aktuell konfigurierte Notfallpfad (Mobilfunk > WLAN > lokale Notfallkarte). Offline/kein Modem = Normalzustand (keine Degradation anderer Module).
* **40-Sprachen-Parität & UI:** Alle neuen Strings über `modules/i18n.py`; UI-Routen `/api/emergency/trigger`, `/api/emergency/goal*`, `/api/emergency/feedback`, `/api/modem/status` (Validierung, 503-Degradation, Blind-First). Tests: `tests/test_phase9_emergency_modem.py` (Schwelle 6–10, Fenster/Interval/Timeout-Reset, Touch-Lock-Reset, Druck-Feedback, Voice-Setup, Fallbacks, Modem-Matrix, Diagnostics, i18n).
* **Umsetzungsstand (2026-12-07, Gate-Check 9 ERFÜLLT):** 858/858 Tests grün (739 Alt + 101 Phase-9 + 18 neue Paritäts-Sweeps). `core/emergency_trigger.py` + `core/modem_manager.py` produktionsreif; 15 i18n-Keys Core-7-komplett; UI-Routen integriert + Diagnostics `modem`-Block. Echte `storage/*.db` unberührt (ContextGuard-Tests isoliert, geleakete 452 Checkpoint-Zeilen entfernt).

---

## 5i. Phase 11: Flexible Lautstärke- & Komfort-Steuerung (ohne Zusatz-Hardware)

* **Deterministische Sprach-Intents (`core/fast_router.py`):** relative Lautstärke („lauter"/„leiser", „ein bisschen lauter" = feine Schritte ±2 %, „deutlich leiser" = starke Schritte ±45 %, hart 0..100 geclamped), absolute Setzung („Lautstärke auf X %"), Stumschaltung („stumm"/„Ton aus"/„Wecker lautlos") und Entstumschaltung („Ton wieder an"); Kanalsteuerung gezielt („Koran lauter", „Stimme leiser", „Wecker lautlos") oder automatisch auf den aktiven Kanal (Medien aktiv → media; sonst TTS; **alarm_prayer wird NIE automatisch anvisiert**); Komfort-Befehle: „Zurück", „Startseite", „Display aus — Audio läuft weiter", „Schrift größer/kleiner", „Theme wechseln", „Alles stoppen" (PanicStop). Alle < 5 ms (0,07 ms im Test), keine Rückfragen, keine Block-Popups; Disambiguierung: Lautstärke/Komfort/Notfall-Intents schlagen gleichstarke Domain-Intents.
* **Verlustfreies Mute + Ruhige Rückmeldung (`audio/volume_profiles.py`):** Mute speichert das Level (Meldung 0), Restore exakt beim Unmute; Up-Step belebt den Ton; Berichte als dezente Statuszeile + Live-Untertitel (gesprochen nur im Blind-First-Modus); laufendes Vorlesen/Medien wird NICHT abgewürgt (nur Gain-Anpassung, SoftLimiter unberührt).
* **Gesten & Shortcuts (`core/shortcuts.py`):** 2-Finger-Wisch vertikal (hoch/runter) = Lautstärke, horizontal (beide Richtungen) = Zurück; zu kurze (<24 px) und diagonale Wischgesten werden sauber abgelehnt. Shortcuts **Ctrl+Alt+↑/↓** (Lautstärke) und **F8** (Stumm-Toggle) in jedem Kontext; Lese-Modus-Pfeile bleiben unberührt.
* **Quick-Control-Leiste (`ui/server.py`):** schlanke, per Topbar-Tip oder Wisch erreichbare Schublade: Lautstärke-Slider für alle 3 Kanäle + Stumm-Toggle je Kanal, Schnellaktionen (Zurück, Display aus, 2s-Touch-Lock, Schrift A±, Theme) und dezente Statuszeile. Einklappen bei Inaktivität (6 s) oder Antippen außerhalb — **AJAX-only: laufende Module (scribe_board, sacred_islam, reader, recipes_engine) werden NICHT neu geladen, kein Zustandsverlust**. Routen: `GET /api/volume`, `POST /api/volume/adjust` (action/strength/value/context), `POST /api/volume/channel` (op state/set/mute/unmute/toggle_mute) — validiert, 503-Degradation.
* **40-Sprachen:** 14 neue `volume.*`-Keys (Kanal-Labels, Berichte, Zustand, Titel) mit Core-7-Direkteinträgen + RTL.
* **Tests:** `tests/test_volume_comfort.py` — 110 Tests; Gesamtsuite 1138/1138 grün.

---

## 5j. Phase 12: Setup-gated Quran Al-Afasy Learn- & Einschlaf-Modus

* **Setup-Gating (verbindlich):** Islam-/Koran-Inhalte und die Al-Afasy-Rezitation werden sauber vorbereitet und verifiziert heruntergeladen, aber nur dann live geladen/angezeigt/betrieben, wenn diese Option bei der Einrichtung gewählt wurde (`user_profile.religion_mode = 'islam'` in `liveflow.db`; injizierbarer SetupGate-Proxy, fail-closed). Ohne Freischaltung: play/learn/sleep/resume verweigern strukturiert (i18n gesprochen / UI 403), `state()` meldet KEINE aktive Laufzeit-Oberfläche — keine aktive Fläche, keine Anzeige.
* **Verifizierter Download (`SegmentStore` + DownloadManager):** jedes Segment wird NACH dem Empfang SHA-256/Größen-geprüft (Manifest-Eintrag Pflicht); Status je Vers: `available_local` (verifiziert) / `downloadable` / `downloadable_unverified`; Disk-Guard verweigert bei zu wenig freiem Speicher VOR dem Start; Abbruch verwirft Partial-Bytes; Offline bleibt Normalzustand (strukturierte Ergebnisse, niemals Popups).
* **Echte Rezitation (`ar.alafasy`):** Wiedergabe ausschließlich über echte Al-Afasy-Audio-Segmente aus `sacred_islam.db` (`quran_audio_segments`, Pfade-only, keine Blobs) — niemals synthetische TTS-/KI-Stimmen. Unverifiziertes Segment → gesprochene Prüfsummen-Ablehnung.
* **Sync-Anzeige & exakte Übersetzung:** Uthmani-Vers (immer RTL) + Übersetzung/Transliteration strikt aus `quran_translations` (1:1-Row für Ayah_key/lang_code, `translation_exact_source`-Marker) folgen mit jedem Aufruf der Wiedergabeposition; „Display aus / Audio läuft weiter" über `set_display_off_audio` (media_quran_books-Kanal, Gain ≤ 0,95). Schriftgrößen (normal/large/xl) werden durchgereicht.
* **Lern-/Wiederholungsmodus + Schlaf-Timer + exakte Fortsetzung:** Lernmodus (`learning_start`, Vers-Wiederholung via `repeat_toggle`, weiterschalten über `next_ayah` inkl. Surah-Grenze) speichert Fortschritt im separaten Lern-Lesezeichen (`learning`); Schlaf-Timer (`sleep_start(minutes)`, beliebige Minuten 1..720) sichert bei Ablauf/`stop`/`leave` die exakte letzte Position (Sure/Vers/Segment-Index) im separaten Schlaf-Lesezeichen (`sleep_resume`) + eigene `afasy_sleep.db`-Tabelle und setzt den nächsten Startpunkt AUF den nächsten Vers/das nächste Segment (kein Neustart von vorn, keine Wiederholungsschleife auf demselben Vers).
* **Sprachbefehle (FastRouter):** `afasy_play` / `afasy_status` / `afasy_resume` / `afasy_translation` (an/aus) / `afasy_repeat` / `sleep_timer` (Minuten) — deterministisch < 5 ms, de/en/ar; alle respektieren das Setup-Gate.
* **UI-Routen (16):** `/api/afasy` + `/status`, `/download`, `/download/verify`, `/download/cancel`, `/play`, `/learning`, `/next`, `/translation`, `/sleep`, `/sleep/state`, `/sleep/cancel`, `/resume`, `/stop`, `/leave`, `/tick` — validiert, 403 ohne Gate, 404 ohne Position, 409 bei unverifiziertem Segment, 503-Degradation.
* **i18n:** 18 neue `afasy.*`-Keys; Core-7-Direkteinträge + 40-Sprachen-Sweep ohne Lücken.
* **Umsetzungsstand (2026-12-07, Gate-Check 12 ERFÜLLT):** `tests/test_quran_afasy_mode.py` — **103 Tests**; Gesamtsuite **1259/1259 grün** (1138 → 1259, 0 Regressionen); echte `storage/*.db` nie berührt (Prod-Postcheck: checkpoints 0, Bookmarks 0, quick_check ok).

---

## 5k. Phase 13: 100 % Offline-Vorinstallation Al-Afasy (keine Verbindung beim Nutzer)

* **Vorinstalliertes Paket (`setup/preinstalled_afasy.py`):** Alle Al-Afasy-Segmente liegen lokal im Paket (`PREINSTALLED_SOURCE_DIRS`); `ensure_preinstalled()` materialisiert idempotent Quelle → Runtime-Store + Manifest-JSON (echte SHA-256 + Größen, atomar); Status `preinstalled_seeded/ready/incomplete` — beim vollständigen Paket No-Op beim Erstlauf. `network_used` in jeder Antwort `False`; Offline = Normalzustand (nicht blockierend, keine Stör-Popups, keine Fehlerzwänge bei fehlendem WLAN).
* **Modul offline-first:** `manifest_file`-Param lädt das Vorinstallations-Manifest als Verifizierbasis; `preinstallation_status()` (Existenz+Größe, `deep_verify`-Audit-Option); `download_surah()` = lokale Verifizierungs-Kurzschluss-Aktion (verifiziert → gesprochenes `afasy.preinstalled_ready`, sonst strukturierte `preinstalled_incomplete`-Meldung); `cancel_download` harmloser Offline-NoOp; `OFFLINE_PREINSTALLED`-Contract-Flag.
* **Setup-Gate unverändert:** Islam-Auswahl in der Einrichtung entscheidet ALLEINE über Aktivierung; die Freischaltung selbst ist offline (nur DB-Lese-Zeile im Runtime-Store).
* **i18n/UI/Tests:** 3 neue Keys (`afasy.preinstalled_ready/preinstalled_incomplete/net_free`, 21-Key-Sweep 840/840); `/api/afasy` liefert `preinstalled`-Block; +18 Tests. Umsetzungsstand (2026-12-07, Gate-Check 13 ERFÜLLT): Gesamtsuite **1277/1277 grün** (1259 → 1277, 0 Regressionen); echte `storage/*.db` nie berührt.

---

## 5l. Phase 14: Systemweite visuelle Aufwertung + Gesunde Küche + 50+

* **SVG-Engine (`ui/svg_visuals.py`):** 13 deterministische, rein lokale Generatoren (keine Assets, kein Netz; `data-offline="1"`-Marker; html.escape; 4 Themes + 3 Schriftgrößen; LTR/RTL-gespiegelte Flussrichtung) — Step-Flow, Progress-Ring, 20 Piktogramme, Timer-Bar, Exercise-Frames (Posen/Atem/Gelenk-Marker, Sitz-/Steh-Varianten), Trace-Guides mit nummerierter Strichfolge, Nutrition-Badges (`~`-Schätzmarker), Qibla-Kompass, Belohnungs-Sterne, Alert-Glyphen, Lesefenster-Vorschau, Mushaf-Scaffold, Scribe-Style-Vorschau.
* **Gesunde Küche + gesunde Süßigkeiten:** 3 Kategorien mit strikten Tag-Regeln; Kalorien-Ziel-Limit, Protein-Ziel, Protein-Anteil-Vorzugs-Ranking (2-stufig, 0,8 s); **Schätzwerte IMMER gekennzeichnet (`estimated: True` + „Geschaetzt", Referenzformel — nie Analysedaten)**; Schritt-Kochführung mit SVG-Piktogrammen + Timer-Balken; Portions-Skalierung + Einkaufslisten-Übernahme unverändert.
* **Bewegung 50+ / gelenkschonend:** 4 strukturierte Low-Impact-Routinen (Mobilisation/Kräftigung/Gleichgewicht/Dehnung) mit Pausen- und Tempo-Schritten, Sitz-/Steh-/Balance-Wechseln, gesprochener Führung und **konstantem Sicherheits-/Nichtheilversprechen-Hinweis** (`medical_claims: False`); generierte SVG-Schritt-Frames.
* **Sprachbefehle:** `healthy_meals/healthy_sweets/healthy_goal/senior50_routine/step_next/step_prev/exercise_pause` (de/en/ar, kcal/Protein-Extraktion, Anti-Falsch-Positiv unverändert).
* **UI-Routen (8):** `/api/healthy/categories|recipes`, `/api/recipes/nutrition|cook_guide`, `/api/health/senior50(|/start|/safety)`, `/api/svg` — validiert (400), 503-Degradation, **Mushaf-Scaffold setup-gated (403)**.
* **i18n:** 13 neue Keys, Core-7 direkt, 40-Sweep 520/520, RTL unverändert.
* **Umsetzungsstand (2026-12-07, Gate-Check 14 ERFÜLLT):** 112 neue Tests; Gesamtsuite **1402/1402 grün** (1277 → 1402, 0 Regressionen); echte `storage/*.db` nie berührt.

---

## 5h. Phase 10: Schreib- & Impuls-Tafel (`modules/live_scribe_board.py`)

* **Multi-Keyword-Einstieg:** `FastRouter`-Intent `scribe_open` (de/en/ar: „Ich schreibe jetzt/mal", „Schreib mal auf dem Bildschirm", „Schreib mal mit", „Tafel öffnen", „Schreibtafel", „I am writing now", „Write on screen", „open scribe board", „أكتب الآن", „اكتب على الشاشة", „افتح لوحة الكتابة") + Multi-Keyword-Erkennung im Modul (`detect_writing_trigger` mit Triggergruppen für de/en/ar/fr/es/tr/he/fa/ur). Router-Latenz bleibt < 5 ms (getestet).
* **Pflicht-Modus-Auswahl:** Jede neue Tafel startet im `asking_mode`-Zustand — **KEIN** Append/Revise/Absatz/Vorlesen/Export vor der Auswahl. Frage gesprochen (i18n) + große Touch-Karten mit beiden Optionen (`handwriting` = fließe Handschrift/Kalligrafie mit Papier-Look + RTL-Kalligrafie; `computer_design` = gestochen scharfe Typografie mit 6 Design-Presets `editorial_clean`/`quran_calligraphy`/`focus_minimal`/`warm_daily`/`calm_night`/`poster_quote` + Theme LIGHT/DARK/AUTO/high_contrast + Skalen normal/large/xl).
* **Live Wechsel ohne Textverlust:** Mode/Design/Theme/Font jederzeit per Touch, Sprache oder Shortcut (`choose_design` flipped handwriting↔computer_design implizit: Nicht-Kalligrafie-Preset → computer_design, `quran_calligraphy` → handwriting); Text bleibt IMMER erhalten (getestet).
* **Advanced-Funktionen:** Live-Mitschreiben (Satz-Splitting de/en/ar), Korrigieren des letzten Satzes, Absatz-Umbrüche (Marker-Zeilen), Schriftgrößen `normal/large/xl` mit **Auto-Fit** (wächst automatisch bei >480/320/200 Zeichen-Dichte), Vorlesen via AccessibilityVoiceEngine (parallel Live-Captions), Diktier-Modus (`dictate()` über injizierten STT-Hook; stumm/nächtig → klarer Status statt Fehler).
* **Optionale lokale KI-Formatierung:** `set_polish()` Toggle + injizierbarer `polish_fn` (llama.cpp in der Geräte-Laufzeit). **Sicherer Fallback in 3 Fällen:** deaktiviert → Rohtext, Arbiter `inference_active()==True` → sofort Rohtext, Hook-Exception/`PolishFallback` → Rohtext. `naive_polish` korrigiert Offline auch ohne LLM (Whitespace, Satzzeichen-Abstand, Großschreibung nur für lateinische Schriften; ar/he caseless-sicher).
* **Aufsteller-/Impuls-Modus:** `pin_text()` (Kinds: text/quote/advice/aya) + `pin_aya(surah, ayah, translation_lang)` — Zweizeilig: Uthmani (immer RTL) + Übersetzung mit eigenem `sub_text_dir`, wahlweise `display_dim` für die Ruhe-Ansicht; `unpin` + Pins-Liste.
* **Tages-Impuls:** `daily_impulse()` (deterministische Aya-Rotation Al-Ikhlas 112:1–3 mit aktivem Religionsmodul; sonst lokalisierter Rat + offene Aufgaben) + `daily_impulse_text()` als Briefing-Slot — **ohne Kalender-Überladung** (`DailyBriefing._day_impulse` nutzt ihn; compose() hat jetzt den Impuls-Absatz).
* **Entwürfe & Export:** `scribe_drafts`/`scribe_pins`-Tabellen in **eigener, strikt isolierter `scribe_board.db`** (Produktions-DBs bleiben unberührt — getestet); `restore_draft` mit Mode/Design-Wiederherstellung; Export an `quick_notes` (Notiz) oder `diary` (Tagebuch; text_dir wird respektiert, alles bleibt auf dem Gerät).
* **Auto-Close:** `leave()` speichert den Entwurf, leert den Session-Buffer vollständig (sentences=[], mode zurück in Frage-Zustand, 0 Restzeilen) — verifiziert.
* **Integration:** FastRouter (`scribe_open`), Pro-Controller (`STEERABLE += scribe_board`, `_do_scribe_board` mit Ops open/choose_mode/choose_design/append/pin_aya/pin_text/read_aloud/export_notes/export_diary/leave — Privacy-Sandbox bleibt: Tagebuch-Export ist lokal), Shortcuts (`scribe_board`-Kontext erlaubt Buchstabeneingabe — KEIN Lese-Modus), DailyBriefing (Impuls-Slot), sacred_islam (Aya-Vertrag), quick_notes/diary (Exporte).
* **UI:** 20 neue Routen `/api/scribe` (state inkl. drafts_count + pins), `/start`, `/mode`, `/design`, `/theme`, `/font`, `/append`, `/dictate`, `/revise`, `/paragraph`, `/read`, `/polish`, `/pin`, `/pin_aya`, `/unpin`, `/impulse`, `/drafts`, `/restore`, `/export`, `/leave` — validiert, 503-Degradation, 404 für fehlende Drafts/Pins.
* **Tests:** `tests/test_live_scribe_board.py` — **128 Tests** (Trigger-Matrix de/en/ar + Nicht-Trigger, Pflicht-Modus-Verweigerung, Design-Switch ohne Textverlust, Satz-Split/Revise/Absatz/Auto-Fit (normal→large→xl Dichte-Grenzen), Diktat + STT-Ausfälle, Polish 3-fach-Fallback + Toggle-States, Pins inkl. Aya-RTL + Übersetzungsrichtung, Tages-Impuls + Briefing-Slot, Export + text_dir-Regeln, Auto-Close 0-Restlast, Drafts-Isolation + **Prod-/DB-Mutationsguard**, 20 UI-Routen inkl. 503/404/400, Parität über alle 40). Gesamtsuite: **1014/1014 grün** (858 → 1014).

---

## 6. PC-Build-Pipelines & Verzeichnisstruktur

Auf dem Entwicklungs-PC werden vorab aus offenen/verifizierten Quellen die Datenbanken gebaut (`tools/build_recipes_db.py` und `tools/build_sacred_dbs.py`) und als fertige SQLite-Dateien (`recipes.db`, `sacred_islam.db` usw. mit FTS5/Indizes) bereitgestellt:

```text
liveflow/
├── setup/
│   ├── wizard/                    # First-Boot Setup (Sprachen, Region, WLAN, Audio, PIN, Religion)
│   ├── package_manager.py         # Nachladen von Piper-Stimmen, Whisper-Profilen & Audio-Paketen
│   └── updater.py                 # WLAN-/Endpoint-Updater (Delta-Dateien, DB-Migration, Rollback)
├── audio/
│   ├── stt_whisper.py             # whisper.cpp (Idle-Unloading)
│   ├── volume_profiles.py         # 3-Kanal-Lautstärke + Phase 11: relative Schritte, verlustfreies Mute, aktiver Kanal
│   ├── tts_piper.py               # Piper TTS (alle Sprachen)
│   └── media_player.py            # ALSA/mpv-Player (Koran-Sync, E-Books, Adhan/Töne)
├── core/                          # LiveFlow OS software brain (NUR Systemcode!)
│   ├── emergency_trigger.py   # Phase 9: 6–10x-Notfall-Mehrfachdruck + Voice-Notfallziel
│   ├── modem_manager.py       # Phase 9: SIM/LTE-Modem-Schnittstelle (SIM-FSM, Signal, Anruf-Hook)
│   ├── app_lifecycle_manager.py   # On-Demand Productivity-Apps, Auto-Close, Blockliste
│   ├── llm_resource_arbiter.py    # LLM-Exklusiv-Priorität (Pause/Release Hintergrund)
│   ├── pro_tablet_controller.py   # Pro-User KI-Tablet-Controller + Privacy-Sandbox
│   ├── shortcuts.py               # Phase 8/9: Mic-Mute (+Notfall-Bypass), 3-Stufen-Power-Taster, Tastatur-Dispatcher
│   ├── fast_router.py             # Deterministischer Router (0 ms LLM-Last)
│   ├── context_guard.py           # Token-Wächter & JSON-Checkpoints
│   ├── agent_self_monitor.py      # Temperatur-, RAM- & Latenz-Steuerung
│   ├── offline_state.py           # Offline = Normalzustand (keine Popups)
│   ├── power_manager.py           # Akku-/Netz-Betriebslogik
│   ├── vector_memory.py           # Multilinguale ONNX-Embeddings + SQLite-Vektorsuche
│   └── llm_worker.py              # llama.cpp (Q4_K_M, ctx=2048) + Pro-Abo (GLM-5.3-Flash)
├── modules/
│   ├── sacred_islam.py            # 604-Seiten-Mushaf, Ayah-Sync, Adhan/Töne, Adhkar, Tasbih
│   ├── sacred_other.py            # Optionale Module (Christentum & Judentum)
│   ├── recipes_engine.py          # Globales Kochbuch (FTS5), Skalierung, Editor, Einkaufsliste
│   ├── reader.py                  # E-Book (One-Active-Book) & Clip-Queue mit Satz-Sync
│   ├── diary.py                   # Voice-Tagebuch, Gedanken-Spiegel & Auto-Tagging
│   ├── lists_calendar.py          # Einkauf, To-dos, Kalender, Wecker, Erinnerungen
│   ├── flashcards.py              # Multilingualer Lernkarten- & Vokabel-Trainer
│   ├── kids_mode.py               # LiveFlow Kids: Sprach-/Bild-/Schreibtrainer + Kids-Focus-Mode
│   ├── kids_canvas.py             # Phase 8: Kinder-Zeichner (Farbnamen gesprochen, Auto-Close, LLM-Pause)
│   ├── live_scribe_board.py       # Phase 10: Schreib- & Impuls-Tafel (Handschrift/Designschrift, Pins, Drafts)
│   ├── quick_finder.py            # Phase 8: "Was habe ich verlegt?"-Schnellmerker (SQLite)
│   ├── quick_notes_calc.py        # Phase 8: Diktier-Notizblock + Einheiten/Währungs-Rechner (offline)
│   ├── daily_briefing.py          # Phase 8: Tages-Briefing (Termine/Aufgaben/Gebete/Gerätezustand)
│   ├── visual_alerts.py           # Phase 8: Gehörlosen-Schicht (Vollbild-Puls + Live-Untertitel)
│   ├── senior_mode.py             # Phase 8: Senioren-Modus (Touch-Debounce, XL-Kacheln, Med-Erinnerung)
│   ├── reading_ruler.py           # Phase 8: Leselineal + Reizarm-Modus + 0,75×-Vorlesen
│   ├── travel_emergency.py        # Phase 8: Gast-Modus, Notfallkarte (PIN/Lockscreen), Zeitzonen
│   ├── i18n.py                    # Phase 8: Zentrale 40-Sprachen-Lokalisierung (LANG_40, RTL, Fallback)
│   ├── health_coach.py            # Workouts, Atem-Timer, Fokus-Radar, Gewohnheiten
│   └── system_guard.py            # Temp/RAM/Akku-Wächter, Sleep-Timer, PIN-Lock, Kids-Sperren, Mic-Mute-Status
├── tools/
│   ├── build_recipes_db.py        # PC-Pipeline für globale Rezepte (recipes.db) - Multi-Source + Dialekt-Aliase + Nach-Download-Deduplizierung
│   ├── build_sacred_dbs.py        # PC-Pipeline für Mushaf/Koran & religiöse Texte
│   └── build_kids_db.py           # PC-Pipeline für LiveFlow Kids (kids_learn.db + Icons + Alphabet-SVGs)
├── ui/                            # Kiosk-Touch-UI (800×1280, LTR/RTL, Mushaf-View, Live-Canvas)
└── storage/
    ├── liveflow.db                # Nutzerdaten, Checkpoints, Tagebuch-Vektoren, Kalender, Lesezeichen
    ├── recipes.db                 # Globale Rezept-Datenbank (FTS5, mehrsprachige Aliase, dedupliziert)
    ├── sacred_islam.db            # Optionales Modul (Mushaf-Seiten, Uthmani-Text, Adhkar, Audio-Index)
    └── kids_learn.db              # LiveFlow Kids (Vokabeln mit Artikeln & Silben, Alphabet-SVGs, Fortschritt)
```