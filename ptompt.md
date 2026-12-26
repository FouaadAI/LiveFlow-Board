# LiveFlow OS – Masterprompt für den autonomen Coding-Agenten

> **Datenbank-Umfang (aktualisiert):** `Phase 1` liefert vier Datenbanken: `storage/liveflow.db` (16 Tabellen, WAL), `storage/recipes.db` (Multi-Source: TheMealDB + Wikibooks Cookbook + offene GitHub/HF-Korpora + kuratierte arabische/maghrebinische Klassiker; Dialekt-/Sprach-Aliase; Deduplizierung erst NACH dem Gesamt-Download; FTS5), `storage/sacred_islam.db` (Uthmani-Koran 114 Suren/6.236 Verse/604 Mushaf-Seiten, Rezitatoren, Adhkar) und `storage/kids_learn.db` (**LiveFlow Kids**: Bild-Wörterbuch mit Artikeln & Silben & Icons, Alphabet-/Phonics mit SVG-Nachzeichnen, Fortschritt) — plus Audit-Test `tests/test_databases.py` (Gate-Check 1).

## 0. Namenskonvention (WICHTIG, nie verwchseln!)

* `brain/` = **Projekt-Gedächtnis** (PROJECT_STATE.md, LEARNINGS.md … — Agent-Doku, KEIN Code).
* `core/` = **Software-Gehirn von LiveFlow OS** (fast_router, context_guard, agent_self_monitor, vector_memory, llm_worker … — Systemcode). Alle Phase-2-Dateien unter `brain/*.py` werden nach `core/` migriert; Importe lauten ab dann `core.xxx`.

## 1. Rolle & Arbeitsweise
Du bist der leitende System- und Software-Architekt für **LiveFlow OS**, ein produktionsreifes, offline-fähiges Betriebssystem- und Anwendungs-Ökosystem für das **LiveFlow-v6** KI-Tablet.
Dir stehen sämtliche Werkzeuge zur Verfügung (Internet-Zugriff zum Herunterladen verifizierter Datensätze, PowerShell/Shell-Ausführung, Python, SQLite, Node/Frontend-Build-Tools, Git).

**Verbindliche Arbeitsprinzipien:**
1. **Kein Platzhalter-Code, keine unvollständigen Schemata:** Jede Tabelle, jede Spalte, jeder Index und jede API-Schnittstelle wird vollständig, typisiert und produktionsreif implementiert.
2. **Strikte Phasentreue (`workflow.md`):** Arbeite exakt entlang der definierten Phasen (`Phase 0` → `Phase 6`). Schließe jede Phase mit einem automatisierten Test-/Audit-Skript (`Gate-Check`) ab, bevor du zur nächsten übergehst.
3. **Hardware-Respekt (`LiveFlow-v6`):** Alle Entscheidungen müssen die realen Grenzen der Zielhardware einhalten.

---

## 2. Verbindliche Hardware- & Architektur-Vorgaben (`LiveFlow-v6`)
* **Hardware:** Raspberry Pi CM5 8 GB RAM ohne eMMC mit WLAN (`CM5108000`), `Waveshare CM5-NANO-B`, `Waveshare 8-DSI-TOUCH-A` (`SKU: 30326`, `800 × 1280` IPS, 10-Point Touch, integrierter Audio-Verstärker über DSI), `2× 20×30 mm 8Ω/1W` Lautsprecher über `4-Pin SH 1.25 mm`, internes Mikrofon (`INMP441` I2S oder Mini-USB), `3× LiPo ≤ 5,1 mm` mit `5V 3A` USB-C Modul, passives Kühl-Setup (`ARCTIC TP-3` + `15×15×2,0 mm` Kupferplättchen), `64 GB` microSD (`A1/V30`), `4× N52-Magnete`.
* **Speicher- & Thermik-Disziplin:**
  * Maximal **2.500 MB RAM** für das lokale LLM (`llama.cpp`, `Q4_K_M`, `--ctx-size 2048`, `--threads 3`).
  * `whisper.cpp` (STT) wird nur bei aktiver Spracheingabe genutzt und bei Inaktivität entladen.
  * Alle deterministischen Funktionen (Rezeptsuche, E-Book-Vorleser, Koran/Mushaf-Anzeige & Audio-Sync, Adhkar, Gebetszeiten, Kalender, Timer, Listen, Health-Routinen) laufen **komplett ohne LLM (`0 ms LLM-Last`)**.
  * **Context-Guard & Self-Monitor:** Input-Limit max. `1.600` Tokens pro LLM-Turn; automatische JSON-Checkpoints nach `4` Schritten oder `> 1.100` Tokens; Drosselung ab `65 °C` SoC-Temperatur und LLM-Pause ab `75 °C`.

---

## 2b. Alltags- & Prototyp-Komfort (verbindlich ab First-Boot)

* **Design-Modus (`light`/`dark`/`auto`)** ab First-Boot-Wizard wählbar (Schritt 2, mit Sofort-Vorschau), jederzeit über Schnelleinstellungen umschaltbar, `auto` folgt Tageszeit/Umgebung; augenschonende Lese-/Mushaf-Ansichten (Papierton-Standard; dunkler Hintergrund NUR auf Nutzerwahl, nie als Standard für religiöse Texte).
* **Navigation & Notaus:** dauerhafte „Zurück"-Steurung auf jeder Ansicht; zentrale **„Alles stoppen"-Schaltfläche** (Killswitch für ALLE Audio-/Lesen-/Timer-Rezitations-Vorgänge); **„Display aus / Audio läuft weiter"** Entkopplung; Mikrofon-Status klar sichtbar (Zuhören/Verarbeiten/Sprechen/Abbrechen) mit ≤ 100 ms Wechsel.
* **Lautstärkeprofile (3 Kanäle, je 0–100):** `system_tts`, `media_quran_books`, `alarm_prayer` — getrennt regelbar und kontextgesteuert; **DSP-Soft-Limiter + Anti-Pop** schützt die 2× 1 W/8 Ω-Lautsprecher vor Übersteuern/Klipping.
* **Robuste Sprach-/Netz-Behandlung:**Bei unklarer Sprache einmalig nachfragen, nach 3 Versuchen visuelle Hilfe (kein Dauerton); **Offline = Normalzustand** (keine Stör-Popups), nur dezente WLAN-/Cloud-Badges; alle Offline-Funktionen laufen ohne Warnung.
* **Strom-, Akku- & Datenschutz:** Betriebsmodus-Erkennung (Netz vs. LiPo-Akku), Sparstufen < 20 % / < 10 % / optional Auto-Shutdown 5 %; sauberes Shutdown mit systemd-geordnetem Stopp + `WAL checkpoint TRUNCATE` + `sync`/`umount` VOR Abschaltung (microSD/WAL-Schutz); Power-Taster nur per Longpress ≥ 2 s mit Bestätigungs-Overlay.
* **Download-/Speicher-Feedback:** Fortschrittsbalken (MB/MB, Geschwindigkeit, Restzeit) beim Nachladen von Stimmen, Whisper-Modellen, Rezitationen (z. B. Alafasy) oder Updates; Abbrechen verwirft partielles Download; Vor-Download-Speicher-Hinweis > 50 MB und Aufräumen-Hinweis < 1 GB frei.
* **Diagnose & Demo-Seed:** System-Vertragsansicht („Über & Diagnose") zeigt Version/Modell/Kernel/Uptime, RAM/microSD, Temperatur-Sparkline 24 h, Akku-/Ladezustand, Update-Status und Log-Auszüge plus Selbsttest (Mikrofon/Touch/WLAN); **Demo-Seed-Funktion** (PIN-geschützt) füllt Beispieldaten mit `demo_seed`-Markierung für schnelles Prototyp-Testen und ist mit einem Klick komplett entfernbar (keine Vermischung mit echten Nutzerdaten).

---

## 2c. Blind-First & Accessibility-Engine (verbindlich)

* **Zero-Sight First-Boot:** automatische gesprochene Begrüßung beim ersten Start; Blindenmodus-Aktivierung per Sprachbefehl („Blindenmodus"/„Blind mode"/„وضع المكفوفين") oder 3-s-2-Finger-Touch; danach 100 % sprachgeführter Wizard (Sprache/Stimme mit Vorhören, WLAN per Buchstabier-/Ziffern-Assistent, Zeitzone, optional Religion, PIN).
* **Akustische Signale & Screenreader:** eindeutige Earcons (MIC_OPEN, PROCESSING, CONFIRM, ERROR, LIST_END, NAV_TOP/BOTTOM — synthetisch ohne Dateien); Touch-Explore (EinfachTippen=vorlesen, Doppeltipp=aktivieren, Wisch=blättern/Zurück, 2-Finger-Wisch=zurück); Power-Taster-Kurzdruck = Mikrofon-Trigger auch bei Display aus.
* **Low-Vision:** `high_contrast`-Theme + Schriftgrößen `normal/large/xl` systemweit (Mushaf-UI separat skalierbar).
* **Voice-Parität:** ALLE Fachmodule (Mushaf, Gebetszeiten, Adhkar, Tasbih, Rezepte, E-Books, Tagebuch, Kalender, Wecker, Timer, Diagnose, Einstellungen, Kids-Elternbereich) müssen per Sprachbefehl bedienbar sein und gesprochene Rückmeldungen über die AccessibilityVoiceEngine ausgeben. Gate-Test erzwingt blinde End-to-End-Navigation ohne Bildschirm.

---

## 2d. Productivity-Apps & Pro-Tablet-Controller (verbindlich)

* **On-Demand-Produktivität** für 64/128 GB microSD: kuratierter ARM64-Katalog (`abiword`, `gnumeric`, optional LibreOffice/OnlyOffice, schlanker PDF-Viewer); **keine Social-Media-Apps, keine Autostart-Daemons** (Blockliste hart).
* **Auto-Close-Lebenszyklus:** Verlassen → Save-Hook → SIGTERM(5 s)→SIGKILL → 0 RAM-Restlast; Budget (Produktiv ≤ 700 MB, Einzel ≤ 500 MB) wird erzwungen.
* **LLM-Exklusiv-Priorität:** Während lokaler llama.cpp-Inferenz pausieren/enden nicht-kritische Prozesse; Freigabe nach Cooldown; Audio/Accessibility/Killswitch/Wecker immer geschützt (PROTECTED/CRITICAL).
* **Pro-Tablet-Controller (Pro-Abo):** strukturierte Tool-Steuerung des Tablets (Module/Apps/Dokumente/Theme/Timer/Mushaf/Rezepte) mit **Privacy-Sandbox**: persönliche Daten (Tagebuch/Kalender/Listen/PINs/private Dokumente) verlassen das Gerät niemals; destruktive/System-Aktionen nur mit expliziter Bestätigung.

---

## 3. Globale Mehrsprachigkeit & Produktumfang
* **Alle Sprachen weltweit (BCP-47):** Kein Hardcoding nur auf 2–3 Sprachen. Jede Tabelle und UI arbeitet mit `lang_code` und `text_dir` (`ltr`/`rtl`). Englisch (`en`) + 1 wählbare Zweitsprache sind out-of-the-box aktiv; alle weiteren verfügbaren `Piper`-TTS- und `whisper.cpp`-Profile sind modular im Katalog hinterlegt und über WLAN nachladbar.
* **Alle 18 Kern-Features + Optionale Religions-Engine:**
  1. Globales Offline-Kochbuch (`recipes.db` mit `FTS5`, Portionsrechner, Schritt-Timer, Einkaufslisten-Sync, On-Device-Editor).
  2. Offline E-Book-Vorleser (`One-Active-Book`, Satz-Synchronisation, Auto-Lesezeichen, Speicherbereinigung nach Abschluss).
  3. Clip- & Artikel-Lese-Queue.
  4. Multilinguales Voice-Tagebuch & Semantische Suche (lokale ONNX-Embeddings in SQLite).
  5. Gedanken-Spiegel (Gegenüberstellung früherer & neuerer Einträge).
  6. Automatische Tag-Erkennung (`#idee`, `#gesundheit`, `#aufgabe`, `#rezept`, `#tagebuch`).
  7. Schnell-Notiz, Einkaufs- & To-do-Liste.
  8. Offline-Kalender, Wecker & Erinnerungen (inkl. `.ics`-Import).
  9. Multilingualer Lernkarten- & Vokabel-Trainer.
  10. Stille Mikropausen & Fokus-Radar.
  11. Health-, Fitness- & Routine-Coach.
  12. Einschlaf- & Ruhemodus (Audio-Sleep-Timer).
  13. Tages-Briefing (Morgen-Check).
  14. Wochenrückblick & Aktivitäts-Verlauf.
  15. Akku-, Temperatur- & System-Monitor.
  16. Schnell-PIN & Privat-Modus.
  17. Live-Canvas (dynamisches UI-Rendering auf `800×1280`).
  18. Lokales KI-Gehirn (`llama.cpp` mit Checkpoints) + Optionales Pro-Abo (`GLM-5.3-Flash`, Smartphone/Browser, rate-limitierte API).
  * **Optionale Religions-Engine (im First-Boot-Wizard wählbar):**
    * **Islam (Vollausbau):** Echte 604-Seiten-Mushaf-Ansicht (`KFGQPC Uthmanic Script HAFS`, vollständige Harakat/Waqf-Zeichen, Vers-Rosetten `﴿١﴾`), Echtzeit-Ayah-Audio-Sync, Auto-Bookmark, Hintergrund-Hörmodus („Zuhören bei Arbeit/Hausarbeit“), Offline-Gebetszeiten mit individueller Tonwahl pro Gebet (`Adhan`, `kurzer Ton`, `langer ruhiger Ton`, `nur visuell`), verifizierte Adhkar & Tasbih.
    * **Christentum & Judentum (Optional):** Verifizierte Primärtexte, Tageslesungen/Wochenabschnitte, Zmanim/Stundengebet & ruhige Signaltöne.
  * **LiveFlow Kids – Kinder-Sprach-, Bild- & Schreibtrainer:** Bild-Wörterbuch (mehrsprachige Alltagsobjekte inkl. grammatischem Artikel, Silbentrennung und Piper-Aussprache, lokale Icons unter `ui/assets/kids/`), Alphabet- & Phonics-Trainer (lateinische/arabische/weitere Alphabete mit SVG-Finger-Nachzeichnen), Nachsprech-Trainer (`whisper.cpp` Einzelwort-Abgleich), Bilder-Raten-Quiz und Sternchen-Fortschritt (`storage/kids_learn.db`).
  * **Intelligenter Kids-Focus-Mode:** aktiviert pausiert/entlädt alle nicht benötigten Hintergrundprozesse (LLM, Vektorsuche, Syncs, Erwachsenen-Benachrichtigungen), sperrt private Bereiche (Tagebuch/Notizen/Einstellungen); Verlassen nur über 4-stellige Eltern-PIN oder Eltern-Rechenaufgabe (`modules/kids_mode.py` + `modules/system_guard.py`).

---

## 3b. Phase 8: Systemsteuerung, inklusive Module & 40-Sprachen-Parität (verbindlich)

* **Mikrofon-Stummschaltung („Hört nichts mehr"):** `core/shortcuts.py` `MicMuteController` — `mic_muted=True` schließt Capture-Hardware + entlädt `whisper.cpp` sofort; jede Wake-/STT-Aktivierung blockiert bis explizite Freigabe (Touch-Badge, `Ctrl+M`, Power-Kurzdruck). Visuell (durchgestrichenes Mic + Badge) + akustisch (Earcon + Ansage, alle 40 Sprachen via `modules/i18n.py`).
* **Power-Taster 3 Stufen (`PowerButtonMachine`):** kurz (< 0,6 s) = Mikrofon/STT aktivieren (hebt Mute auf, auch bei Display-aus); Doppeldruck (< 0,5 s) = `PanicStop` (alles stoppen); lang (≥ 2 s) = Shutdown-Bestätigungs-Overlay (Blind-First gesprochen): systemd-Stop → `wal_checkpoint(TRUNCATE)` (alle 4 DBs) → `sync`/`umount` → `poweroff`.
* **Kontext-Tastatur (`ShortcutDispatcher`):** Lesemodus/Mushaf hijackt Pfeiltasten + PageUp/PageDown fürs präzise Blättern (RTL invertiert); Buchstaben-Shortcuts dort aus. Global: `Esc`/`Ctrl+.`=PanicStop, `Ctrl+Space`/`F4`=Mic, `Ctrl+M`=Mute, `Alt+←`=Zurück, `Ctrl+H`=Home, `Ctrl+B`=Blind-First, `Ctrl+Shift+D`=Display-aus, `Ctrl+L`=Touch-Lock, `Ctrl+1..9`=Module (1 Mushaf … 9 Dokumente), `Ctrl+F`=Schnellmerker, `Ctrl+N`=Neu, `Ctrl+S`=Speichern, `Ctrl±`=Schrift, `Ctrl+Shift+T`=Theme, `F1`/`Ctrl+/`=vorlesbare Hilfe.
* **Verbindliche 40-Sprachen-Regel:** Zentrale Schicht `modules/i18n.py` (`LANG_40` = exakt die `language_packs`-Codes; RTL ar/he/fa/ur; Fallback exakt→Familie→en→Key — nie eine Lücke). ALLE neue/bestehenden Modul-Labels, Fehler, Untertitel, Farbnamen und Spoken-Prompts lösen darüber auf. Paritäts-Test `tests/test_40_languages_parity.py` sweep-t 40 Sprachen × alle Keys.
* **Neue inklusive/Alltags-Module (alle mit Auto-Close, LLM-Vorrang-Hooks, PanicStop-/VolumeProfiles-/Offline-Anbindung, i18n-Parität):** `modules/kids_canvas.py` (Kinder-Zeichner: gesprochene Farbnamen in allen 40 Sprachen, Stempel, Undo, PIN-Löschung, Auto-Close, LLM-Pause), `modules/quick_finder.py` („Was habe ich verlegt?" — Sprach-Merken & Finden), `modules/quick_notes_calc.py` (Diktier-Notizen getrennt vom Tagebuch + Offline-Koch-/Prozent-/Währungsrechner), `modules/daily_briefing.py` (Tages-Briefing + Geräte-Check), `modules/visual_alerts.py` (Gehörlosen-Schicht: Vollbild-Puls + Live-Untertitel für alle TTS-Ausgaben), `modules/senior_mode.py` (Touch-Entprellung, 4–6 XL-Kacheln, „Einnahme bestätigen"), `modules/reading_ruler.py` (Leselineal, Reizarm, 0,75×-Vorlesen), `modules/travel_emergency.py` (Gast-Modus ohne Privatdaten + PIN-/Lockscreen-Notfallkarte + IANA-Zeitzonen).
* **UI-Integration:** 27 neue API-Routen (`/api/mic*`, `/api/power/button`, `/api/shortcuts/*`, `/api/canvas/*`, `/api/finder/*`, `/api/notes/*`, `/api/calc`, `/api/senior*`, `/api/reading_ruler`, `/api/guest/enter`, `/api/emergency/*`, `/api/travel/*`, `/api/briefing`, `/api/captions`, `/api/alerts`) + Mic-Mute-Badge & Live-Untertitel-Leiste in der Kiosk-Shell.
* **Tests:** `tests/test_phase8_extras.py` (Phase-8-Funktionen inkl. Shell-Integration) + `tests/test_40_languages_parity.py` — zusammen 119 Tests; Gesamt-Suite 739/739 grün. Echte `storage/*.db` nie von Tests berührt.

---

## 4. Daten-Pipelines & Update-Architektur (Kritische Vorgaben)
1. **Datenbeschaffung & SQLite-Perfektionierung (`Phase 1`):**
   * Lade reale, offene Datensätze aus dem Internet herunter (offene Rezept-Korpora aus allen Weltregionen/Kulturen inkl. *TheMealDB*, *Wikibooks Cookbook* & offene GitHub-/HuggingFace-Datensätze; verifizierter Uthmani-Koran-Text inkl. 604-Seiten-Mapping & Adhkar; lizenzsaubere Kids-Lernquellen: *Unicode-CLDR Annotations*, *OpenMoji* SVGs, Wiktionary-Artikel-/Silbendaten, Noto-Glyphen; optionale Bibel-/Tanach-Quellen).
   * Normalisiere alle Rezept-Quellen in ein einheitliches Schema (Zutaten als strukturierte Mengen/Einheiten/Namen, Schritte inkl. Timer-Erkennung, Herkunftsland/Küche/Tags), bewahre **Dialekte, Namen & Aliase** (arabische Dialekte, Transliterationen, Mehrsprachigkeit) als Such-Varianten, und Dedupliziere **erst nach dem gesamten Download** (Fuzzy-Namen-/Zutaten-/Beschreibungs-Matching, Zusammenführung, Entfernung echter Duplikate).
   * Baue `storage/liveflow.db`, `storage/recipes.db`, `storage/sacred_islam.db` und `storage/kids_learn.db` exakt nach den Spezifikationen in `workflow.md` auf.
   * Validiere jede Datenbank per Audit-Skript auf Schema-Vollständigkeit, Fremdschlüssel-Integrität, `FTS5`-Funktionalität und exakte Zeilenzahlen (z. B. `114` Suren, `6.236` Verse, `604` Seiten, Kids-Vokabular in allen Kernsprachen `de/en/ar`).
2. **Datensicheres WLAN-Update-System (`setup/updater.py`):**
   * Strikte Trennung zwischen Systemcode (`/opt/liveflow/app`) und Nutzerdaten (`/var/lib/liveflow/user_data/`).
   * Inkrementelles Delta-Manifest (`manifest.json` mit `SHA-256`), automatisches DB-Backup + idempotente Schema-Migrationen und Auto-Rollback bei fehlgeschlagenem Health-Check.

---

## 5. Notfall-Auslösung & Mobilfunk-Modem (Phase 9, verbindlich)

* **6–10-fache Tastenauslösung (`core/emergency_trigger.py`):** Konfigurierbare `min_presses` (`6..10`, Standard 8) innerhalb eines Zeitfensters (Gesamtdauer `6.0 s`, max. `1.2 s` zwischen zwei Drücken). Jeder Druck gibt akustisches (Earcon ZÄHL-Takt) UND visuelles Feedback (Zähleranzeige „3 von 6“); Zeitablauf oder aktiver `2s-Touch-Lock` setzt den Zähler sauber zurück (keine Fehlauslösung). Beim Erreichen der Schwelle wird das per Voice eingerichtete **Notfallziel** ausgelöst: lokaler Alarm (Klang + Vollbild-Puls) + Vorlesen der Offline-Notfallkarte + Kontakt-Hook (Mobilfunk/WLAN sofern vorhanden).
* **Voice-Setup des Notfallziels:** Wizard-Schritt „Notfall“ fragt das Ziel (Vertrauensperson/Betreuungszentrale), liest die Auswahl vor und bestätigt sie; Speicherung erfolgt lokal in `system_emergency_goal` (SQLite/WAL). Fallbacks verbindlich: kein Netz → sofortiger Statushinweis („Kein Netz / kein Mobilfunk“) + lokaler Alarm + Offline-Notfallkarte; Ziel nicht erreichbar → sofortiger Fallback auf lokalen Alarm + Statusmeldung. Kein Dauerton, keine Endlosschleife.
* **Mikrofon-Interaktion:** Während aktivem Mute meldet der Notfallkanal den Zustand („Mikrofon ist aus“), gibt den Mikrofon-/Sprachkanal ausschließlich für den Notfall gezielt frei (temporärer Notfall-Bypass) und stellt die normale Mute-Logik danach exakt wieder her; außerhalb des Notfalls bleibt die normale Mute-Logik unberührt.
* **SIM/LTE-Modem-Schnittstelle (`core/modem_manager.py`):** Software-Architektur für externes 4G/LTE-Modem mit Push-Push-SIM am CM5: Modem-Erkennung (injizierbare Device-Probe), SIM-Status (keine Karte / PIN nötig / registreirt), Signalqualität, Sprach-/Anruf-Hook. **Diagnostics-/Geräte-Check** zeigt vollständig: Modem erkannt?, SIM eingelegt/registriert?, Signalqualität, konfigurierter Notfallpfad (Mobilfunk > WLAN > lokale Notfallkarte). Offline = Normalzustand: kein Modem degradiert nichts, alle Module laufen weiter.
* **40-Sprachen-Parität:** Alle neuen Notfall-/Modem-/Statusmeldungen laufen über `modules/i18n.py` (Core-7 Direkteinträge, Fallback-Kette, RTL) und werden im Paritäts-Test gesweep-t.
* **Tests:** `tests/test_phase9_emergency_modem.py` — Mehrfachdruck (Schwelle 6–10, Zeitfenster/Interval, Timeout-Reset, Touch-Lock-Reset, Feedback pro Druck), Voice-Setup-Flow, Notfall-Fallbacks (kein Netz / Ziel nicht erreichbar), Modem-/SIM-Status-Matrix, Diagnostics-Integration, 40-Sprachen-Parität; echte `storage/*.db` nie berührt.

---

## 6. Schreib- & Impuls-Tafel (Phase 10, verbindlich)

* **Modul `modules/live_scribe_board.py`** — „Live Scribe & Impulse Board”: Tafel auf dem 800×1280-Display.
* **Multi-Keyword-Einstieg**: FastRouter-Intent `scribe_open` (de: „Ich schreibe jetzt/mal", „Schreib mal auf dem Bildschirm", „Schreib mal mit", „Tafel öffnen", „Schreibtafel"; en: „I am writing now", „Write on screen", „open scribe board"; ar: „أكتب الآن", „اكتب على الشاشة", „افتح لوحة الكتابة") plus Modultrigger-Gruppen für he/fa/ur/fr/es/tr.
* **Pflicht-Auswahl Handschrift vs. Computerschrift**: `start()` fragt ZWINGEND zuerst (i18n gesprochen + Touch-Karten): `handwriting` (fließe Handschrift/Kalligrafie incl. RTL-Kalligrafie, Papier-Look, weiche Tinte) oder `computer_design` (scharf, 6 Presets editorial_clean/quran_calligraphy/focus_minimal/warm_daily/calm_night/poster_quote + LIGHT/DARK/AUTO/high_contrast + normal/large/xl). Ohne Auswahl: kein Render. Wechsel jederzeit ohne Textverlust.
* **Advanced Writing:** Live-Append (Satz-Split de/en/ar), letzter Satz korrigieren, Absatzmarker, Auto-Fit (480/320/200 Zeichen-Dichte), Vorlesen inkl. Live-Captions, Diktat via STT-Injection mit klarem Nicht-verstanden-Status.
* **KI-Formatierung (llama.cpp + Arbiter):** Toggle `set_polish`; bei Arbiter-busy/Hook-Fehler/deaktiviert → sicherer Rohtext (nie blockierend); `naive_polish` offline (Whitespace/Punktuation/Großschreibung, ar/he caseless-sicher).
* **Impuls-Pins:** text/quote/advice/aya; `pin_aya` = Uthmani-RTL + Übersetzung zweisprachig mit eigener Richtung; `display_dim`-Ruhe-Ansicht; Tages-Impuls (Aya-Rotation 112:1–3 oder lokalisierter Rat) als Briefing-Slot — kein Kalender-Freitext.
* **Drafts & Export:** eigene `scribe_board.db` (scribe_drafts + scribe_pins, strikt isoliert von storage/*.db); `restore_draft`; Export an quick_notes/diary (on-device, text_dir-korrekt).
* **Auto-Close:** `leave()` speichert + leert den Session-Buffer vollständig.
* **UI:** 20 Routen `/api/scribe*` mit 503-Degradation; Pro-Controller `_do_scribe_board` (Privacy-Sandbox bleibt, Tagebuch-Export lokal); Shortcuts: `scribe_board`-Kontext (Buchstaben erlaubt).
* **Tests:** `tests/test_live_scribe_board.py` (128 Tests, Gate-Check 10); Gesamtsuite 1014/1014 grün.

---

## 7. Flexible Touch- & Sprachsteuerung für Lautstärke & Komfort (Phase 11, verbindlich)

* **Deterministische Sprach-Intents (`core/fast_router.py`, < 5 ms, keine Rückfragen/Popups):** `volume_up` („lauter", „ein bisschen lauter" [feine Schritte], „deutlich lauter" [starke Schritte], „Koran lauter"), `volume_down` (Spiegel-Semantik), `volume_set` („Lautstärke auf X %"), `volume_mute` („stumm"/„Ton aus"/„Wecker lautlos"), `volume_unmute` („Ton wieder an"), `comfort_back/home/display_off/font/theme` („Zurück", „Startseite", „Display aus", „Schrift größer/kleiner", „Theme wechseln"), `panic_stop` („Alles stoppen"). Parameter-Extraktion: `strength` fine/coarse/strong, `channel` (sprecher/koran/wecker/…), `percent` (0..100), font `direction`. Disambiguierung: volume/comfort/panic schlagen gleichstarke Domain-Intents („Koran lauter" = Volumen, nicht Sure öffnen). Kanal-Aliase de/en/ar; font-Richtung accent-/ß-gefoldet.
* **Lautstärke-Kern (`audio/volume_profiles.py`):** `step_channel` (fine ±2, coarse ±15, strong ±45 — hart auf 0..100 geclamped), `set_channel_level` (absolut, mute-bewusst), `mute/unmute/toggle_mute` **verlustfrei** (Stufe bleibt gespeichert, gemeldet 0, Restore bei Unmute; Up-Step belebt den Ton), `active_channel` (Medien aktiv → media_quran_books, sonst system_tts; **alarm_prayer NIE automatisch angesprochen**), `adjust()` = Ein-Aufruf-Schnittstelle für Sprachbefehle; `get_effective_gain` respektiert Mute + MASTER_GAIN_CAP 0,95.
* **Gesten & Shortcuts (`core/shortcuts.py`):** `TwoFingerGestures.classify(dx, dy)` — vertikal = Lautstärke up/down, horizontal = Zurück; zu kurze (<24 px) und diagonale Wisch-Gesten werden sauber abgelehnt (keine Rateei). Shortcuts: **Ctrl+Alt+↑/↓** = Lautstärke, **F8** = Stumm-Toggle (in jedem Kontext inkl. scribe_board; Lese-Modus-Pfeile bleiben unberührt).
* **Quick-Control-Leiste (`ui/server.py`):** unauffällige Schublade (`#quick-ctl`, per Topbar-Tip/Wisch, **einklappend bei Inaktivität 6 s oder Antippen außerhalb**, AJAX-only → kein Modul-Reload, kein Zustandsverlust): Lautstärke-Slider je Kanal + Stumm-Toggle + Schnellaktionen (Zurück/Display-aus/2s-Touch-Lock/A±/Theme) + dezente Statuszeile (`quick-ctl-status`, Live-Untertitel-Vertrag). Routen: `GET /api/volume` (Kanal-Zustände + aktiver Kanal), `POST /api/volume/adjust` (action/strength/value/context; validiert, 400), `POST /api/volume/channel` (op state/set/mute/unmute/toggle_mute; Whitelist, 400); alle mit 503-Degradation.
* **Ruhige Rückmeldung:** Berichte über i18n (`volume.report_*`, alle Kanal-Labels) — gesprochen nur im Blind-First-Modus (dezent), immer als Live-Untertitel + Statuszeile; Läuftes Vorlesen/Medien wird NICHT abgewürgt (reine Anpassung der Gains).
* **40-Sprachen:** 14 neue Keys (`volume.channel.*`, `volume.state_spoken`, `volume.report_*`, `volume.quickctl_title`) mit Core-7-Direkteinträgen + RTL ar/he/fa/ur.
* **Tests:** `tests/test_volume_comfort.py` — **110 Tests** (Router-Matrix + Latenzbudget, Schritt-Mathematik inkl. Clamping, Mute-Verlustfreiheit, aktiver Kanal, Gesten-Klassifikation inkl. Ablehnungen, Shortcut-Dispatch inkl. Lese-Modus-Stabilität, alle UI-Routen inkl. 503/400, Shell-Drawer-Marker, 40-Sprachen-Parität). Gesamtsuite: **1138/1138 grün** (1014 → 1138, 0 Regressionen).

---

## 8. Setup-gated Quran Al-Afasy Learn- & Einschlaf-Modus (Phase 12, verbindlich)

* **Setup-Gating (`modules/quran_afasy_mode.py`):** Die Islam-/Koran-Module und die Al-Afasy-Rezitation werden NUR dann live geladen/angezeigt/betrieben, wenn Islam bei der Einrichtung gewählt wurde (`user_profile.religion_mode = 'islam'`; injizierbarer SetupGate-Proxy, fail-closed bei Lesefehlern). Ohne Freischaltung verweigern play/learn/sleep/resume strukturiert (i18n gesprochen, UI 403); `state()` zeigt KEINE aktive Laufzeit-Oberfläche. Datenvorbereitung (Verifizierung, Paketierung, passive Verfügbarkeits-Sicht `package_status`) bleibt davon unberührt.
* **Verifizierter Download & echte Rezitation:** Al-Afasy-Audio-Segmente über `SegmentStore` (SHA-256 + Größen-Verifikation gegen injiziertes Manifest; `available_local` | `downloadable` | `downloadable_unverified`) und den injizierten DownloadManager (Disk-Guard VOR Download, Fortschritt, Abbruch mit `partial_discarded`). Rezitation ausschließlich über echte `quran_audio_segments`-Pfade (`ar.alafasy`) — NIEMALS synthetische KI-/TTS-Stimmen.
* **Synchrone Anzeige & exakte Übersetzung:** Uthmani RTL + exakte Übersetzung/Transliteration aus `quran_translations` (1:1-Row, `translation_exact_source`-Marker, nie erfundene Werte) folgen der laufenden Position; kompatibel zu „Display aus, Audio läuft weiter" (`set_display_off_audio`, Kanal `media_quran_books`, Gain ≤ 0,95) und Schriftskalen.
* **Lern-/Wiederholungsmodus + benutzerdefinierter Schlaf-Timer + exakte Fortsetzung:** `learning_start` (Vers-für-Vers mit Wiederholung), `repeat_toggle`, `next_ayah` (über Surah-Grenzen); `sleep_start(minutes)` für beliebige Minutenwerte (hart 1..720); Ablauf/`stop`/`leave` speichern die exakte letzte Position (Sure/Vers/Segment-Index) im separaten Schlaf-Lesezeichen (`sleep_resume`) + `sleep_resume`-Tabelle in eigener `afasy_sleep.db` und setzen den nächsten Startpunkt AUF den nächsten Vers/das nächste Segment (kein Neustart von vorn, keine Wiederholungsschleife); Lern- und Schlaf-Lesezeichen getrennt.
* **Sprachbefehle:** `core/fast_router.py` — `afasy_play` („Al-Afasy starten"), `afasy_status` („Download-Status von Al-Afasy prüfen"), `afasy_resume` („Genau dort weitermachen"), `afasy_translation` („Übersetzung an/aus"), `afasy_repeat` („Vers wiederholen"), `sleep_timer` („Schlaf-Timer auf X Minuten") — de/en/ar-Trigger, Minuten-Extraktion inkl. Zahlwörtern; ALLE respektieren das Setup-Gate.
* **UI-Routen (16, `ui/server.py`):** `/api/afasy` (state), `/status?surah=`, `/download`, `/download/verify`, `/download/cancel`, `/play`, `/learning` (+repeat_toggle), `/next`, `/translation`, `/sleep` (minutes 1..720), `/sleep/state`, `/sleep/cancel`, `/resume`, `/stop`, `/leave`, `/tick` — Validierung 400 / Gate 403 / fehlende Position 404 / unverifiziertes Segment 409 / 503-Degradation.
* **40-Sprachen:** 18 neue `afasy.*`-Keys (Core-7-Direkteinträge, Arabisch in echter Schrift, Fallback-Kette für alle 40).
* **Tests:** `tests/test_quran_afasy_mode.py` — **103 Tests**. Gesamtsuite: **1259/1259 grün** (1138 → 1259, 0 Regressionen); echte `storage/*.db` nie berührt.

---

## 9. 100 % Offline-Vorinstallation Al-Afasy (Phase 13, verbindlich)

* **Vorinstalliertes Paket (`setup/preinstalled_afasy.py`):** ALLE Al-Afasy-Audio-Segmente (ar.alafasy, 12 472 Segmente aus `quran_audio_segments`) liegen im lokalen Paketquell-Verzeichnis (`PREINSTALLED_SOURCE_DIRS`: Repo `audio/afasy_preinstalled` / Gerät `/opt/liveflow/app/packages/afasy_preinstalled` / Fallback `user_data/packages/…`). `ensure_preinstalled()` materialisiert idempotent Quelle → Runtime-Store + schreibt `user_data/afasy_manifest.json` (echte SHA-256 + Größen, atomar tmp+os.replace). **`network_used` ist in jeder Antwort `False`; ein Netz-Download ist für Betrieb/Nutzer nicht erforderlich — beim vollständigen Paket geschieht beim Erstlauf NICHTS (No-Op).** Strukturierte Status: `preinstalled_seeded` / `preinstalled_ready` / `preinstalled_incomplete` (auch bei defekter Quelle/DB: strukturiert, nie Raise, nie Block).
* **Modul offline-first (`modules/quran_afasy_mode.py`):** `manifest_file`-Param lädt das Vorinstallations-Manifest automatisch; `preinstallation_status()` (Existenz+Größe-Status, `deep_verify`-Option für Voll-Prüfsummen); `download_surah()` ist jetzt eine rein lokale Verifizierungs-Kurzschluss-Aktion (verifiziert → `already_verified` + gesprochenes `afasy.preinstalled_ready`; sonst strukturierte `preinstalled_incomplete`-Meldung) — `cancel_download` harmloser Offline-NoOp; `OFFLINE_PREINSTALLED`-Flag; kein `DownloadManager`-Pfad mehr im Betrieb.
* **Einrichtungs-Kopplung unverändert:** Nur mit aktiver Islam-Auswahl wird play/learn/sleep/resume live; Vorinstallation/Gate verhalten sich ohne WLAN identisch (Tests: `test_gate_off_blocks_preinstalled_runtime`).
* **i18n/UI/Tests:** 3 neue Keys (`afasy.preinstalled_ready/preinstalled_incomplete/net_free`, Core-7 direkt, 21-Key-Sweep 840/840); `/api/afasy` liefert `preinstalled`-Block (offline_only/complete); `tests/test_quran_afasy_mode.py` +18 Tests (`TestOfflinePreinstalled` + Restmuster-Updates in `TestVerifiedDownload`). Gesamtsuite: **1277/1277 grün** (1259 → 1277, 0 Regressionen); echte `storage/*.db` nie berührt.

---

## 10. Systemweite visuelle Aufwertung + Gesunde Küche + 50+ (Phase 14, verbindlich)

* **Deterministische SVG-Engine (`ui/svg_visuals.py`):** 13 rein lokale Generatoren (Step-Flow mit LTR/RTL-gespiegelten Pfeilen, Progress-Ring, 20 Piktogramme, Timer-Bar, Exercise-Frames mit Posen/Atem-/Gelenk-Markern, Trace-Guides mit Strichfolge, Nutrition-Badges mit Schätzmarker, Qibla-Kompass, Belohnungs-Sterne, Alert-Glyphen, Ruler-Vorschau, Mushaf-Scaffold **nur im Setup-Gate**, Scribe-Style-Vorschau); 4 Themes + 3 Schriftgrößen; jede Grafik trägt `data-offline="1"` und enthält NEINE externe Ressource (nur die zwingende xmlns-Namespace-Kennung); html.escape überall; identische Eingaben -> identische Bytes.
* **Gesunde Küche (`modules/recipes_healthy_ext.py` + Mixin-Anhang):** Kategorien `healthy_meals`/`healthy_sweets`/`light_diet` mit strikten Tag-Regeln, 2-stufiges Ranking (Pre-Score -> Nutrition-Pass auf 400, 0,8 s), Kalorien-Limit/Protein-Ziel/Protein-Anteil-Ranking; **`estimate_nutrition` Referenzformel IMMER mit `estimated: True` + „Geschaetzt"-Marker (nie Analysedaten)**; `healthy_cook_guide` mit SVG-Piktogramm je Schritt + Timer-Balken; Portions-Skalierung + Einkaufslisten-Übernahme unverändert.
* **Bewegung 50+ (`modules/health_coach_senior_ext.py` + Mixin-Anhang):** 4 gelenkschonende Low-Impact-Routinen (Mobilisation/Kräftigung/Gleichgewicht/Dehnung) mit Sitz-/Steh-Wechseln, Pausen- und Tempo-Schritten, injizierbarer Sprachführung und **konstantem Sicherheit-Hinweis ohne Heilversprechen** („Allgemeine Fitness-Führung, keine Therapie" — `medical_claims: False`); jede Schritt-Zeile mit generiertem SVG-Frame.
* **Sprachbefehle:** `healthy_meals` / `healthy_sweets` / `healthy_goal` (kcal/Protein-Extraktion) / `senior50_routine` / `step_next` / `step_prev` / `exercise_pause` — de/en/ar, Anti-Falsch-Positiv-Matrix unverändert, < 5 ms.
* **UI-Routen (8):** `/api/healthy/categories|recipes`, `/api/recipes/nutrition|cook_guide`, `/api/health/senior50(|/start|/safety)`, `/api/svg` (13-Generator-Dispatch, validiert); **Mushaf-Scaffold setup-gated (403 ohne Islam-Auswahl, gesprochen)**.
* **40 Sprachen:** 13 neue Keys (Core-7 direkt; 40-Sweep 520/520; Arabisch in echter Schrift).
* **Tests:** `tests/test_phase14_visuals.py` — 112 Tests; Gesamtsuite: **1402/1402 grün** (1277 → 1402, 0 Regressionen); echte `storage/*.db` nie berührt.
