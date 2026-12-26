# LiveFlow OS – Master Development Workflow (Phase 0 → Phase 6)

Dieser Workflow steuert die vollständige, schrittweise Entwicklung von **LiveFlow OS** für die Hardware-Plattform **LiveFlow-v6** (`Raspberry Pi CM5 8GB Wi-Fi`, `CM5-NANO-B`, `Waveshare 8-DSI-TOUCH-A 800×1280`, `3× LiPo ≤ 5,1 mm`, `ARCTIC TP-3 + 15×15×2,0 mm Kupfer`, `2× 20×30 mm 8Ω/1W Speaker via 4-Pin SH 1.25 mm`, `Mikrofon`, `64 GB microSD A1/V30`, `4× N52-Magnete`).

Jede Phase endet mit einem verbindlichen **Gate-Check (Verifikation)**, bevor die nächste Phase gestartet wird.

---

## Phase 0: Workspace-, Repo- & Toolchain-Initialisierung (PC-Host)
* **Ziel:** Saubere Projektstruktur, Python-Umgebung, SQLite-Tools (inkl. `FTS5`-Support) und Verifikations-Skripte auf dem Entwicklungs-PC aufsetzen.
* **Schritte:**
  1. Verzeichnisbaum anlegen (`setup/`, `audio/`, `brain/`, `modules/`, `tools/`, `ui/`, `storage/`, `releases/`, `tests/`).
  2. Python-Umgebung (`3.11+`) mit `requests`, `beautifulsoup4`, `ebooklib`, `numpy`, `onnxruntime`, `fastapi`, `uvicorn`, `pydantic`, `sqlite-utils` einrichten.
  3. Prüfen, dass SQLite auf dem Host mit `ENABLE_FTS5` und `WAL`-Modus kompiliert ist.
* **Gate-Check 0:** Alle Ordner existieren, `python -c "import sqlite3; conn=sqlite3.connect(':memory:'); conn.execute('CREATE VIRTUAL TABLE t USING fts5(x)')"` läuft fehlerfrei.

---

## Phase 1: Daten-Pipelines & Perfektionierte SQLite-Datenbanken (A → Z)
* **Ziel:** Alle statischen und vorbefüllten Wissens- und Systemdatenbanken automatisiert aus verifizierten offenen Quellen herunterladen, bereinigen, normalisieren, indizieren und auf Vollständigkeit prüfen (`0 fehlende Tabellen, Spalten oder Pflicht-Rows`).

### Schritt 1.1: `storage/liveflow.db` (Zentrale System-, Nutzer-, Tagebuch-, Kalender-, Buch- & Health-DB)
* **Tabellen & Spalten (verbindlich):**
  * `system_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL, updated_at TEXT NOT NULL)`
  * `user_profile(id INTEGER PRIMARY KEY CHECK (id=1), display_name TEXT, primary_lang TEXT NOT NULL DEFAULT 'en', secondary_lang TEXT, timezone TEXT NOT NULL DEFAULT 'UTC', unit_system TEXT NOT NULL DEFAULT 'metric', time_format TEXT NOT NULL DEFAULT '24h', pin_hash TEXT, privacy_locked INTEGER NOT NULL DEFAULT 0, religion_mode TEXT NOT NULL DEFAULT 'none', morning_hour INTEGER NOT NULL DEFAULT 7, evening_hour INTEGER NOT NULL DEFAULT 22, created_at TEXT NOT NULL, updated_at TEXT NOT NULL)`
  * `language_packs(lang_code TEXT PRIMARY KEY, native_name TEXT NOT NULL, english_name TEXT NOT NULL, text_dir TEXT NOT NULL DEFAULT 'ltr', piper_voice_id TEXT, piper_installed INTEGER NOT NULL DEFAULT 0, whisper_supported INTEGER NOT NULL DEFAULT 1, font_family TEXT NOT NULL, file_size_mb REAL DEFAULT 0)`
  * `session_checkpoints(checkpoint_id TEXT PRIMARY KEY, session_id TEXT NOT NULL, step_index INTEGER NOT NULL, active_goal TEXT, completed_steps_json TEXT NOT NULL, pending_action TEXT, ui_state_json TEXT, token_budget_used INTEGER NOT NULL, created_at TEXT NOT NULL)`
  * `diary_entries(id INTEGER PRIMARY KEY AUTOINCREMENT, lang_code TEXT NOT NULL, text_dir TEXT NOT NULL DEFAULT 'ltr', content TEXT NOT NULL, summary TEXT, mood_score INTEGER, tags_json TEXT NOT NULL DEFAULT '[]', source_type TEXT NOT NULL DEFAULT 'voice', audio_duration_sec REAL, created_at TEXT NOT NULL)`
  * `diary_embeddings(entry_id INTEGER PRIMARY KEY REFERENCES diary_entries(id) ON DELETE CASCADE, model_name TEXT NOT NULL, dim INTEGER NOT NULL, vector_blob BLOB NOT NULL, norm REAL NOT NULL)`
  * `lists_items(id INTEGER PRIMARY KEY AUTOINCREMENT, list_type TEXT NOT NULL, title TEXT NOT NULL, quantity TEXT, category TEXT, is_done INTEGER NOT NULL DEFAULT 0, due_at TEXT, priority INTEGER NOT NULL DEFAULT 0, lang_code TEXT DEFAULT 'en', created_at TEXT NOT NULL, updated_at TEXT NOT NULL)`
  * `calendar_events(id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, description TEXT, start_at TEXT NOT NULL, end_at TEXT, all_day INTEGER NOT NULL DEFAULT 0, recurrence_rule TEXT, reminder_minutes INTEGER DEFAULT 15, alarm_tone TEXT DEFAULT 'chime_soft', is_active INTEGER NOT NULL DEFAULT 1, external_uid TEXT, created_at TEXT NOT NULL)`
  * `books_library(id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, author TEXT, lang_code TEXT NOT NULL, text_dir TEXT NOT NULL DEFAULT 'ltr', file_format TEXT NOT NULL, file_path TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'queued', total_chapters INTEGER NOT NULL DEFAULT 0, total_sentences INTEGER NOT NULL DEFAULT 0, current_chapter INTEGER NOT NULL DEFAULT 0, current_sentence INTEGER NOT NULL DEFAULT 0, last_read_at TEXT, added_at TEXT NOT NULL)`
  * `book_sentences(id INTEGER PRIMARY KEY AUTOINCREMENT, book_id INTEGER NOT NULL REFERENCES books_library(id) ON DELETE CASCADE, chapter_index INTEGER NOT NULL, sentence_index INTEGER NOT NULL, text_content TEXT NOT NULL)`
  * `reading_clips(id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, source_label TEXT, lang_code TEXT NOT NULL, text_dir TEXT NOT NULL DEFAULT 'ltr', full_text TEXT NOT NULL, current_sentence INTEGER NOT NULL DEFAULT 0, is_archived INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL)`
  * `flashcard_decks(id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, front_lang TEXT NOT NULL, back_lang TEXT NOT NULL, category TEXT, created_at TEXT NOT NULL)`
  * `flashcards(id INTEGER PRIMARY KEY AUTOINCREMENT, deck_id INTEGER NOT NULL REFERENCES flashcard_decks(id) ON DELETE CASCADE, front_text TEXT NOT NULL, back_text TEXT NOT NULL, example_text TEXT, ease_factor REAL NOT NULL DEFAULT 2.5, interval_days INTEGER NOT NULL DEFAULT 0, repetitions INTEGER NOT NULL DEFAULT 0, next_review_at TEXT NOT NULL)`
  * `health_routines(id INTEGER PRIMARY KEY AUTOINCREMENT, slug TEXT UNIQUE NOT NULL, title_json TEXT NOT NULL, category TEXT NOT NULL, duration_sec INTEGER NOT NULL, steps_json TEXT NOT NULL)`
  * `health_logs(id INTEGER PRIMARY KEY AUTOINCREMENT, log_type TEXT NOT NULL, numeric_value REAL, unit TEXT, note TEXT, routine_id INTEGER REFERENCES health_routines(id), logged_at TEXT NOT NULL)`
  * `system_telemetry(id INTEGER PRIMARY KEY AUTOINCREMENT, cpu_temp_c REAL NOT NULL, ram_used_mb INTEGER NOT NULL, ram_free_mb INTEGER NOT NULL, disk_free_mb INTEGER NOT NULL, battery_pct INTEGER, is_charging INTEGER, recorded_at TEXT NOT NULL)`
* **Vorbefüllung:** Alle verfügbaren `Piper`- & `whisper.cpp`-Sprachmetadaten in `language_packs` eintragen (inkl. `text_dir` `ltr`/`rtl`), Standard-Health-Routinen (`7-Min-Workout`, `Rücken-Dehnung`, `4-7-8-Atmung`, `Augen-Mikropause`) und Starter-Vokabeldecks einfügen.

### Schritt 1.2: `storage/recipes.db` (Globale, mehrsprachige Rezept-Datenbank mit FTS5)
* **Build-Skript:** `tools/build_recipes_db.py`
* **Datenbeschaffung (Multi-Source, Deduplizierung erst NACH dem Gesamt-Download):**
  1. *TheMealDB* komplett nach allen Ländern/Kategorien (Rohdaten-Cache unter `tools/_raw/`).
  2. *Wikibooks Cookbook* (MediaWiki-API: Küchen- & Kategorie-Seiten als Rezept-Wikitext, inkl. arabischer, levantinischer, maghrebinischer, europäischer, asiatischer Küchen).
  3. Offene GitHub-/Hugging-Face-Datensätze (z. B. `dpapathanasiou/recipes` ~67 k Epicurious-Spiegel, türkische Rezept-Korpora, Kerala/Italien-Kuratierungen).
  4. Kuratierte Seed-Klassiker (handverifizierte arabische, levantinische, golfarabische, maghrebinische und internationale Gerichte für die Dialekt-Such-Aliase).
* **Normalisierung:** Einheitliches Schema für alle Quellen — Zutaten als strukturierte Mengen/Einheiten/Namen (`ingredients_json`), Zubereitungsschritte inkl. automatischer Timer-Erkennung (`steps_json`), Herkunftsland/Küche/BiDi-Tags je Satz (`lang_code`+`text_dir`).
* **Dialekt-, Namen- & Alias-Erhaltung:** Für jedes Gericht werden alle Namen, Schreibweisen und regionalen Dialektbezeichnungen (Arabisch Fusha + Levantinisch/Gulf/Maghrebinisch-Dialekte, Transliterationen, Englisch, Deutsch u. a.) als Such-Aliase in `recipe_aliases` bewahrt. Suche findet ein Gericht unabhängig von Dialekt, Schreibweise oder Sprache.
* **Zentrale Deduplizierung NACH dem gesamten Download:** Erkenne doppelte/fast identische Rezepte über normalisierte Namen, Zutatenlisten (Token-Overlap/Jaccard) und Beschreibungssimilarität; führe Duplikate zusammen (Aliase, Quellen, Länder unionieren) und entferne echte Duplikate.
* **Mehrsprachige Bearbeitung & Suchbarkeit:** Titel, Beschreibungen, Zutaten und Schritte für mehrsprachige Nutzung/Suchbarkeit aufbereiten (FTS5-Volltextindex + Alias-Tabelle), ohne `liveflow.db` oder das System zu belasten.
* **Tabellen & Spalten (verbindlich):**
  * `recipes(id INTEGER PRIMARY KEY AUTOINCREMENT, canonical_slug TEXT NOT NULL, lang_code TEXT NOT NULL, text_dir TEXT NOT NULL DEFAULT 'ltr', country_code TEXT, cuisine TEXT NOT NULL, category TEXT, prep_minutes INTEGER DEFAULT 15, cook_minutes INTEGER DEFAULT 30, servings INTEGER NOT NULL DEFAULT 2, difficulty TEXT DEFAULT 'medium', title TEXT NOT NULL, summary TEXT, ingredients_json TEXT NOT NULL, steps_json TEXT NOT NULL, nutrition_json TEXT, diet_tags TEXT, source_name TEXT, is_user_created INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL, updated_at TEXT NOT NULL)`
  * `recipe_aliases(id INTEGER PRIMARY KEY AUTOINCREMENT, recipe_id INTEGER NOT NULL REFERENCES recipes(id) ON DELETE CASCADE, lang_code TEXT NOT NULL, alias_title TEXT NOT NULL)`
  * `recipes_fts` (`VIRTUAL TABLE USING fts5(recipe_id UNINDEXED, lang_code, cuisine, title, ingredients_text, diet_tags, tokenize='unicode61')`)
* **FTS-Suchstrategie:** Haupt-Index `recipes_fts` deckt Titel/Zutaten/Küche/Diät-Tags ab; Alias-Suche läuft über `recipe_aliases` (JOIN) gefolgt von `recipes_fts`-Lookup auf `recipe_id` — damit sind Dialekt- und Mehrsprach-Suchen ohne zweiten FTS-Index abgedeckt.
* **Qualitätsregeln:** Jede Zutat in `ingredients_json` hat `{"name": str, "amount": float|null, "unit": str, "optional": bool}`; jeder Schritt in `steps_json` hat `{"step": int, "text": str, "timer_sec": int|null}` (automatisch aus Zeitangaben geparst).

### Schritt 1.3: `storage/sacred_islam.db` + Optionale `sacred_christian.db` & `sacred_judaism.db`
* **Build-Skript:** `tools/build_sacred_dbs.py`
* **Datenbeschaffung (verifizierte Primärquellen):**
  * **Koran (Uthmani):** Offizieller verifizierter *Tanzil.net* / *KFGQPC* Uthmani-Text (`114` Suren, `6.236` Verse) + vollständige Metadaten pro Vers (`page_number` `1..604` für exaktes Medina-Mushaf-Seitenlayout, `juz_number` `1..30`, `hizb_quarter` `1..240`, `ruku_number`, `sajda_type`, `revelation_place` `makkah`/`madinah`, Surennamen auf Arabisch + mehrsprachige Namen).
  * **Audio-Index & Rezitatoren:** Struktur für Vers-genaue Audio-Synchronisation (`surah`, `ayah`, `reciter_id`, `audio_url`, `local_path`, `duration_ms`) sowie vorinstallierte Adhan- und Hinweistöne (`adhan_makkah`, `adhan_madinah`, `tone_short`, `tone_long_calm`).
  * **Adhkar (*Hisn al-Muslim*):** Authentische Adhkar-Kategorien (Morgen, Abend, Nach dem Gebet, Schlaf, Aufwachen, Reise, Alltag) mit arabischem Text inkl. Harakat, Transliteration, Übersetzung, Hadith-Quelle und Wiederholungszahl (`repeat_count`).
* **Tabellen in `sacred_islam.db` (verbindlich):**
  * `surahs(surah_number INTEGER PRIMARY KEY, name_ar TEXT NOT NULL, name_simple TEXT NOT NULL, names_json TEXT NOT NULL, revelation_place TEXT NOT NULL, ayah_count INTEGER NOT NULL, start_page INTEGER NOT NULL)`
  * `quran_ayahs(id INTEGER PRIMARY KEY AUTOINCREMENT, surah_number INTEGER NOT NULL REFERENCES surahs(surah_number), ayah_number INTEGER NOT NULL, ayah_key TEXT UNIQUE NOT NULL, text_uthmani TEXT NOT NULL, text_simple TEXT NOT NULL, page_number INTEGER NOT NULL, juz_number INTEGER NOT NULL, hizb_quarter INTEGER NOT NULL, sajda_type TEXT, UNIQUE(surah_number, ayah_number))`
  * `quran_translations(id INTEGER PRIMARY KEY AUTOINCREMENT, ayah_key TEXT NOT NULL REFERENCES quran_ayahs(ayah_key), lang_code TEXT NOT NULL, translator_name TEXT NOT NULL, text_translated TEXT NOT NULL, UNIQUE(ayah_key, lang_code, translator_name))`
  * `reciters(reciter_id TEXT PRIMARY KEY, name_ar TEXT NOT NULL, name_en TEXT NOT NULL, style TEXT, bitrate_kbps INTEGER DEFAULT 48, is_downloaded INTEGER NOT NULL DEFAULT 0)`
  * `quran_audio_segments(reciter_id TEXT NOT NULL REFERENCES reciters(reciter_id), ayah_key TEXT NOT NULL REFERENCES quran_ayahs(ayah_key), file_rel_path TEXT NOT NULL, start_ms INTEGER NOT NULL DEFAULT 0, end_ms INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(reciter_id, ayah_key))`
  * `quran_bookmarks(id INTEGER PRIMARY KEY AUTOINCREMENT, label TEXT NOT NULL DEFAULT 'default', surah_number INTEGER NOT NULL, ayah_number INTEGER NOT NULL, page_number INTEGER NOT NULL, reciter_id TEXT, updated_at TEXT NOT NULL)`
  * `adhkar_categories(id INTEGER PRIMARY KEY AUTOINCREMENT, slug TEXT UNIQUE NOT NULL, title_ar TEXT NOT NULL, titles_json TEXT NOT NULL, sort_order INTEGER NOT NULL)`
  * `adhkar_items(id INTEGER PRIMARY KEY AUTOINCREMENT, category_id INTEGER NOT NULL REFERENCES adhkar_categories(id), sort_order INTEGER NOT NULL, text_ar TEXT NOT NULL, transliteration TEXT, translations_json TEXT NOT NULL, reference_source TEXT, repeat_count INTEGER NOT NULL DEFAULT 1, audio_rel_path TEXT)`
  * `prayer_settings(id INTEGER PRIMARY KEY CHECK (id=1), latitude REAL, longitude REAL, city_name TEXT, method TEXT NOT NULL DEFAULT 'MWL', asr_juristic TEXT NOT NULL DEFAULT 'Standard', fajr_alert TEXT NOT NULL DEFAULT 'adhan', dhuhr_alert TEXT NOT NULL DEFAULT 'adhan', asr_alert TEXT NOT NULL DEFAULT 'adhan', maghrib_alert TEXT NOT NULL DEFAULT 'adhan', isha_alert TEXT NOT NULL DEFAULT 'adhan', selected_adhan TEXT NOT NULL DEFAULT 'adhan_makkah')`
* **Gate-Check 1:** Automatisierter Audit-Test (`tests/test_databases.py`) prüft: `114` Suren, `6.236` Verse, `604` Mushaf-Seiten lückenlos vorhanden, `recipes_fts` liefert `< 5 ms` Treffer, `liveflow.db` hat alle 16 Tabellen ohne NULL-Violations, `kids_learn.db` vollständig (Schritt 1.4).

### Schritt 1.4: `storage/kids_learn.db` (LiveFlow Kids – Bild-Wörterbuch, Alphabete, Fortschritt)
* **Build-Skript:** `tools/build_kids_db.py`
* **Datenbeschaffung (offene, lizenzsaubere Quellen):**
  1. *Unicode-CLDR Annotations* für mehrsprachige Bild-Wörter (Tiere, Essen, Farben, Zahlen, Körper, Fahrzeuge, Natur) mit Artikel-/Grammatik-Informationen pro Sprache (`de`, `ar`, `en`, `fr`, `es`, `tr` …).
  2. *OpenMoji* SVG-Icons (lokal gespeichert unter `ui/assets/kids/`, CC-BY-SA 4.0).
  3. *Wiktionary*/CLDR-Metadaten für grammatischen Artikel und Silbentrennung.
  4. *Noto*-Glyphenpfade als SVG-Path-Daten zum Finger-Nachzeichnen für lateinische, arabische und weitere Alphabete.
* **Tabellen in `kids_learn.db` (verbindlich):**
  * `kids_vocabulary(id INTEGER PRIMARY KEY AUTOINCREMENT, concept_key TEXT NOT NULL, category TEXT NOT NULL, emoji_char TEXT, asset_path TEXT, lang_code TEXT NOT NULL, word TEXT NOT NULL, article TEXT, syllabified TEXT, tts_text TEXT NOT NULL, UNIQUE(concept_key, lang_code))`
  * `kids_alphabet(id INTEGER PRIMARY KEY AUTOINCREMENT, script TEXT NOT NULL, lang_code TEXT NOT NULL, letter TEXT NOT NULL, letter_order INTEGER NOT NULL, sound_value TEXT, example_word TEXT, example_concept_key TEXT, svg_path TEXT NOT NULL, UNIQUE(script, lang_code, letter))`
  * `kids_progress(id INTEGER PRIMARY KEY AUTOINCREMENT, kid_profile_id INTEGER NOT NULL, activity_type TEXT NOT NULL, item_key TEXT NOT NULL, stars INTEGER NOT NULL DEFAULT 0, attempts INTEGER NOT NULL DEFAULT 0, last_practice_at TEXT, UNIQUE(kid_profile_id, activity_type, item_key))`
* **Inhaltsregeln:** Vokabeln decken mindestens `de`, `en`, `ar` ab und weitere verfügbare Piper-Sprachen modular; Artikel (`der/die/das`, `الـ`, `le/la`, `el/la` …) je Sprache korrekt; Silbentrennung als `·`-getrennte Silben; Alphabete lateinisch (A–Z), Arabisch (28) und weitere installierbar; Piper-TTS-Aussprache-Text (`tts_text`) für Offline-Vorlesen.
* **Kids-Logik (PC-seitig vorbereitet, Laufzeit-Logik in Phase 3 `modules/kids_mode.py`):** Nachsprechen mit Mikrofon-Abgleich (`whisper.cpp` Einzelwort-Erkennung), Bilder-Raten-Quiz, Sternchen-Fortschritt in `kids_progress`.

---

## Phase 2: Kern-Backend, Fast-Router, Context-Guard & Self-Monitor
* **Ziel:** Ereignisgesteuertes Python-Backend (`core/` — Software-Gehirn, getrennt vom Projekt-Gedächtnis `brain/` — + `audio/`), das das CM5 unter 68 °C hält und niemals das Kontextfenster überlädt.
* **Komponenten:**
  1. `core/fast_router.py`: Deterministische Intent-Erkennung ohne LLM für Rezepte, Koran/Adhkar/Gebetszeiten, Timer/Wecker, Einkaufsliste, Buch-Vorleser, Health-Routinen und Systemstatus.
  2. `core/context_guard.py`: Striktes 1.600-Token-Budget, Rolling-Checkpoints nach 4 Turns oder > 1.100 Tokens in `session_checkpoints`, Zerlegung mehrstufiger Aufgaben in atomare Mikro-Schritte.
  3. `core/agent_self_monitor.py`: Live-Auslesen von CPU-Temperatur (`/sys/class/thermal/thermal_zone0/temp`), RAM und Antwortzeit; automatisches Drosseln ab `65 °C` und LLM-Pause ab `75 °C`.
  4. `brain/vector_memory.py`: Multilinguales ONNX-Embedding (`paraphrase-multilingual-MiniLM-L12-v2`) + Cosine-Search über `diary_embeddings`.
  5. `brain/llm_worker.py`: Anbindung an lokalen `llama.cpp`-Server (`Q4_K_M`, `--ctx-size 2048`, `--threads 3`) sowie Pro-Abo-Hook (`GLM-5.3-Flash`).
  6. `audio/stt_whisper.py`, `audio/tts_piper.py`, `audio/media_player.py`: On-Demand-STT, dynamisches TTS für alle installierten BCP-47-Sprachen und `mpv`/`ALSA`-Audio-Player mit Soft-Limiter für die `2× 1W/8Ω`-Lautsprecher.
* **Gate-Check 2:** Unit- & Lasttests bestätigen 0 ms LLM-Nutzung bei Fast-Router-Intents, automatische Checkpoint-Erstellung bei > 1.100 Tokens und sauberes Temperatur-Throttling.

---

## Phase 2b: Alltags- & Prototyp-Komfort (Theme, Audio, Strom, Diagnose) — Agent-selbstständig
* **Ziel:** Alle Bedien-, Themen-, Störungs- und Schutz-Details, die einen Alltagsprototyp erst benutzbar machen, werden vollständig und getestet implementiert (UI-agnostisch kontraktiert, UI-seitig in Phase 4 angebunden).
* **Schwerpunkte (Agent erledigt diese selbstständig, ohne Nachfrage):**
  1. **Design-Modus (`light`/`dark`/`auto`)**: Theme-Engine (`ui/theme.py`-Kontrakt + `user_profile.theme_mode`), Tageszeit-/Licht-Umschaltung inkl. augenschonender Lese-/Mushaf-Ansichten (Papierton vs. Nachtmodus); Theme-Wahl ab First-Boot-Wizard (Schritt 2) und Schnelleinstellungen.
  2. **Notaus & Entkopplung** (`modules/system_guard.py` + `audio/media_player.py`): „Alles stoppen"-Killswitch (alle Audio-/Lesen-/Timer-Vorgänge), „Display aus / Audio läuft weiter", dauerhafte Zurück-Steurung.
  3. **Lautstärkeprofile & Soft-Limiter**: 3 Kanäle (`system_tts`, `media_quran_books`, `alarm_prayer`) pro Kanal 0–100; DSP-Limiter/Anstiegs-Schutz für die 2× 1 W-Lautsprecher (kein Klipping/Übersteuern).
  4. **Mikrofon-/Sprach-Status** (`audio/stt_whisper.py` + UI-Kontrakt): Zustände Zuhören/Verarbeiten/Sprechen/Abbrechen; robuste Fehlerbehandlung bei unklarer Sprache (1 Nachfrage, nach 3 Versuchen visuelle Hilfe; kein Dauerton).
  5. **Offline-Zustandslogik**: „Offline = Normalzustand" — keine Netz-Popups, only dezent WLAN-/Cloud-Badges; alle Offline-Funktionen ohne Warnung.
  6. **Akku-/Netzbetriebs-Logik** (`modules/system_guard.py`): Betriebsmoduserkennung (I2C-Telemetrie), Sparstufen < 20 % und < 10 %, optionales Auto-Shutdown bei 5 %.
  7. **Sauberes Shutdown-/Reboot**: systemd-geordneter Stopp aller Dienste, `WAL checkpoint TRUNCATE` + `sync` + `umount` aller DBs VOR Shutdown (microSD-Schutz); Power-Taster-Longpress-Overlay mit Speicher-Fortschritt.
  8. **Download-Feedback & Speicher-Hinweis** (`setup/package_manager.py` + `setup/updater.py`): Fortschrittsbalken (MB/MB, Geschwindigkeit, Restzeit), Abbrechen verwirft partielles Download, Vor-Download-Speicher-Hinweis > 50 MB, Aufräumen-Hinweis < 1 GB frei.
  9. **Diagnose-Ansicht (Kontrakt)**: System → Über & Diagnose — Version, RAM/microSD, Temperatur-Verlauf 24 h, Akku-/Ladezustand, Update-Status, Log-Auszüge, Selbsttest (Mikrofon/Touch/WLAN).
  10. **Demo-Seed-Funktion (Prototyp-Schubser)**: PIN-geschützte Testdaten-Füllung (Kalender, Einkaufsliste, Tagebuch, 1 Rezept, 1 Surenauszug, 1 Kids-Vokabel) mit `demo_seed`-Markierung und One-Click-Löschung — saubere Trennung von echten Nutzerdaten.
* **Gate-Check 2b:** Unit-Tests bestätigen: Theme-Modus-Umschaltung persistent & Tageszeit-gesteuert; Killswitch stoppt wirklich alle Prozesse; 3 Lautstärkekanäle unabhängig & Limiter aktiv; Status-Maschine Zuhören/Verarbeiten/Sprechen/Abbrechen komplett; Offline-Modus ohne Popups; Shutdown schreibt WAL-Checkpoints VOR Beenden; Download-Brecher mit Fortschritt+Abbrechen; Demo-Seed isoliert markiert & wieder löschbar.

---

## Phase 3: Fachmodule (`modules/`)
* **Ziel:** Implementierung aller 18 Kernfunktionen + Religions-Module + LiveFlow Kids als saubere Service-Klassen über `liveflow.db`, `recipes.db`, `sacred_*.db` und `kids_learn.db`.
* **Schwerpunkte:**
  * `modules/sacred_islam.py`: 604-Seiten-Mushaf-Paginierung, Echtzeit-Ayah-Highlighting bei Audio-Wiedergabe, Auto-Bookmark, Hintergrund-Hörmodus („Zuhören bei Arbeit/Hausarbeit“), Offline-Gebetszeitenberechnung (astronomisch) + Adhan/Kurzton/Langton-Scheduler, Adhkar & Tasbih.
  * `modules/sacred_other.py`: Optionale Module für Christentum & Judentum (verifizierte Primärtexte, Tageslesungen, Zmanim/Stundengebet).
  * `modules/recipes_engine.py`: FTS5-Suche, Portionsrechner (`0.5×`–`4×`), Einkaufslisten-Brücke, Schritt-Timer-Extraktion und On-Device-Rezept-Editor.
  * `modules/reader.py`, `modules/diary.py`, `modules/lists_calendar.py`, `modules/flashcards.py`, `modules/health_coach.py` — Voice-Parität für alle Kernaktionen; `modules/system_guard.py` inkl. **2 s-Touch-Lock** (Blindenmodus-Geste) und Bindung an `setup/shutdown_protocol.py`; `setup/package_manager.py` (Piper-Stimmen/Whisper-Profile/Rezitationen nachladen, Download-Feedback via `setup/download_manager.py`).
  * `modules/kids_mode.py` (**LiveFlow Kids**): Bild-Wörterbuch (Icons + Artikel + Silben + Piper-Aussprache), Alphabet-/Phonics-Training mit SVG-Finger-Nachzeichnen auf dem 8"-Touchscreen, Nachsprech-Trainer (`whisper.cpp` Einzelwort-Abgleich über das interne Mikrofon), Bilder-Raten-Quiz, Sternchen-Fortschritt (`kids_progress`) — plus **intelligenter Kids-Focus-Mode:** pausiert/entlädt beim Aktivieren alle nicht benötigten Hintergrundprozesse (lokales LLM `llama.cpp`, Vektorsuche/Embeddings, Hintergrund-Syncs, Erwachsenen-Benachrichtigungen via `modules/system_guard.py`) für 100 % CPU/Thermik-Kapazität zu Gunsten der Kinder-UI; sperrt private Bereiche (Tagebuch, Notizen, Einstellungen); Verlassen nur über **4-stellige Eltern-PIN** oder Eltern-Rechenaufgabe.
  * **Alltagskomfort-Bindung (aus Phase 2b, UI-agnostisch):** alle Module nutzen den gemeinsamen Notaus/„Alles stoppen"-Killswitch, das Offline-Zustandslogik-Flag, die Lautstärke-Kanäle (`system_tts`, `media_quran_books`, `alarm_prayer`) und den Diagnose-Datenvertrag (Module liefern Status-Zeilen für die Diagnose-Ansicht).
* **Gate-Check 3:** End-to-End-Tests aller 18 Features + Religionsmodule + LiveFlow Kids (inkl. Kids-Focus-Mode-Prozess-Entladung, Eltern-PIN-Sperre, Nachsprech-Abgleich) + PIN-Sperre & Sleep-Timer + Killswitch-Integration über alle Module + **Voice-Parität: jedes Fachmodul per STT-Intent ausführbar und per AccessibilityVoiceEngine rückmeldbar; blinde End-to-End-Navigation (Mushaf öffnen → Ayah rezitieren → Rezept suchen → Timer setzen) ausschließlich über Sprache/Audio-Signale.**

---

## Phase 7: Productivity-App-Management & Pro-Tablet-Controller (Post-GUI)
* **Ziel:** On-Demand-Produktivität (ARM64-Werkzeuge) ohne RAM-Verlust, LLM-Exklusiv-Priorität und der Pro-User KI-Tablet-Controller mit Privacy-Sandbox.
* **Schwerpunkte:**
  1. `core/app_lifecycle_manager.py`: kuratierter ARM64-Katalog (abiword/gnumeric/LibreOffice-Optionen/onlyoffice/schlanker PDF-Viewer), Start mit RAM-/CPU-Budget-Prüfung (Produktiv gesamt ≤ 700 MB, Einzel ≤ 500 MB), Fokus-Überwachung, **Auto-Close beim Verlassen** (Save-Hook → SIGTERM 5 s → SIGKILL → 0 RAM-Restlast), **strikte Blockliste** (social/streaming/messenger/auto_start_daemon).
  2. `core/llm_resource_arbiter.py`: bei aktiver llama.cpp-Inferenz Pause (`SIGSTOP`) oder Beenden aller nicht-kritischen Prozesse, Freigabe nach Abschluss + 10 s Cooldown (SIGCONT); PROTECTED-Arten (Audio/SoftLimiter/AccessibilityVoiceEngine/PanicStop/SystemGuard) und CRITICAL (Wecker/Adhan/Timer) bleiben immer aktiv.
  3. `core/pro_tablet_controller.py`: strukturierte Aktionen (Module/Apps öffnen/schließen, Dokumente/Tabellen anlegen, Theme/Timer/Wecker/Mushaf/Rezepte/Diagnose steuern) mit **Privacy-Sandbox** (persönliche Daten verlassen das Gerät niemals — Export-Block gesprochen) und **Confirm-Pflicht** für destruktive/System-Aktionen (ohne Token → Ablehnung).
  4. `setup/productivity_apps.py` + `ui/server.py`-Integration: Katalog-/On-Demand-Launcher-Routen in der Touch-UI mit Blind-First-Sprachparität und Killswitch-Bindung.
* **Gate-Check 7:** Tests bestätigen Auto-Close (Save-Hook + 0 Restlast), Blocklisten-Ablehnung gesprochen, Arbiter-Pause→Cooldown→Release mit PROTECTED-Ausnahmen, Controller-Privacy-Block für persönlichen Export und Confirm-Ablehnung ohne Token; UI-Routen Launch/catalog/kill switch integriert; Gesamtsuite grün.

---

## Phase 4: Touch-UI (`800×1280`), Mushaf-Renderer & First-Boot-Wizard
* **Ziel:** Reaktionsschnelle Kiosk-Oberfläche (Wayland `Cage` + lokal gerenderte Web-UI) mit dynamischem `LTR`/`RTL`, `KFGQPC Uthmanic Script HAFS`-Mushaf-Ansicht, Live-Canvas und 6-Schritte-First-Boot-Wizard.
* **First-Boot-Theme-Schritt:** der Wizard zeigt im Schritt 2 die Theme-Wahl (`light`/`dark`/`auto`) mit Sofort-Vorschau und speichert nach `user_profile.theme_mode`; Schnelleinstellungen-Leiste ermoeglicht jederzeitigen Wechsel.
* **Gate-Check 4:** UI-Tests auf `800×1280` Hoch- und Querformat, RTL-Spiegelung für Arabisch/Hebräisch, korrekte Darstellung von Harakat und Vers-Rosetten (`﴿١﴾`), Kids-UI (Bild-Wörterbuch, Alphabet-Nachzeichnen, Sternchen), Kids-Focus-Mode-Kiosk-Sperre, Theme-Modi light/dark/auto auf allen Kernen (Mushaf/Rezepte/Kalender/Kinder), „Alles stoppen"-Schaltfläche sichtbar & funktional auf JEDEM Screen, Mikrofon-Status (Zuhören/Verarbeiten/Sprechen/Abbrechen) sichtbar & korrekt, Download-Dialoge mit Fortschritt/Abbrechen/Speicher-Hinweis, Diagnose-Ansicht vollständig gerendert, Demo-Seed-Ansicht mit PIN-Abfrage.

---

## Phase 5: WLAN-/Plattform-Updater (`setup/updater.py`) & Pro-Abo-Schnittstelle
* **Ziel:** Inkrementeller Delta-Updater über den LiveFlow-Release-Endpoint ohne Überschreiben von `/var/lib/liveflow/user_data/`, inklusive SQLite-Schema-Migrationen, `SHA-256`-Prüfung und automatischem Rollback.
* **Shutdown-/Datensicherheits-Tests (aus Phase 2b):** Der Update-Vorgang endet mit geordnetem Stopp + `WAL checkpoint TRUNCATE` + `sync`/`umount` aller Datenbanken vor Reboot; Download-Dialog zeigt Fortschritt Geschwindigkeit/Restzeit/Restspeicher und Abbrechen verwirft partielles Download sauber.
* **Gate-Check 5:** Simuliertes Update von `v1.0.0` → `v1.0.1` bestätigt: Nutzerdaten (`diary_entries`, `quran_bookmarks`, eigene Rezepte, PIN) bleiben 100 % erhalten; fehlgeschlagener Health-Check löst sauberen Rollback aus; WAL-Datenbanken sind nach stromlosem Abschalten ohne Korruption wieder lesbar (Kill-Power-Test).

---

## Phase 6: Raspberry Pi CM5 OS-Integration & Master-Image-Build
* **Ziel:** Bereitstellung von `config.txt` (Waveshare `8-DSI-TOUCH-A`, I2S/USB-Mikrofon, DSI-Audio), `systemd`-Units, Build-Skripten für `llama.cpp` + `whisper.cpp` + `Piper` auf Cortex-A76 und Erstellung des auslieferungsfertigen Master-Images.
* **Gate-Check 6:** Vollständiger System-Smoke-Test auf der LiveFlow-v6-Hardware.
---

## Phase 8: Systemsteuerung (Mic-Mute & Power-Taster), Inklusion & Alltags-Module
* **Ziel:** Vollständige physische Systemsteuerung (Mikrofon-Stummschaltung, 3-Stufen-Power-Taster, kontextabhängige Tastatur), verbindliche 40-Sprachen-Lokalisierung und die inklusiven/Alltags-Module (Kinder-Zeichner, Schnellmerker, Notizblock/Rechner, Tages-Briefing, Gehörlosen-Schicht, Senioren-Modus, Leselineal, Gast-/Notfallmodus) — alle mit Auto-Close, LLM-Vorrang, PanicStop-, VolumeProfiles- und Offline-Anbindung.
* **Unterphase 8.1 — Mikrofon & Power (`core/shortcuts.py`, `audio/stt_whisper.py`, `modules/system_guard.py`):**
  - `MicMuteController`: `mic_muted=True` schließt Capture-Hardware (injektierbar), entlädt whisper sofort, blockiert jede Wake-/STT-Aktivierung bis explizite Freigabe (Touch-Badge / `Ctrl+M` / Power-Kurzdruck).
  - Visuell: durchgestrichenes Mikrofon + Badge in der Kiosk-Shell (dynamisch aus `SystemGuard.mic_mute_status()`).
  - Akustisch: Earcons + gesprochene Ansage über i18n in allen 40 Sprachen.
  - 3-Stufen-Power-Taster (`PowerButtonMachine`): kurz < 0,6 s = Mikrofon/STT (mit Mute-Aufhebung), Doppeldruck < 0,5 s = `PanicStop`, lang ≥ 2 s = Shutdown-Bestätigungs-Overlay (Blind-First: gesprochen; Sequenz systemd → WAL-Checkpoint → sync/umount → poweroff).
* **Unterphase 8.2 — Tastatur-Dispatcher (`core/shortcuts.py` + `ui/server.py`):**
  - Lese-/Mushaf-Kontexte hijacken Pfeiltasten + PageUp/Down fürs Blättern (RTL invertiert horizontale Pfeile), Buchstaben-Shortcuts deaktiviert.
  - Globale Shortcuts außerhalb Textfelder: `Esc`/`Ctrl+.`=PanicStop, `Ctrl+Space`/`F4`=Mikrofon, `Ctrl+M`=Mute, `Alt+←`=Zurück, `Ctrl+H`=Home, `Ctrl+B`=Blind-First, `Ctrl+Shift+D`=Display-aus, `Ctrl+L`=Touch-Lock, `Ctrl+1..9`=Startmodule, `Ctrl+F`=Schnellmerker, `Ctrl+N`=Neu, `Ctrl+S`=Speichern, `Ctrl±`=Schrift, `Ctrl+Shift+T`=Theme, `F1`/`Ctrl+/`=vorlesbare Hilfe.
* **Unterphase 8.3 — Verbindliche 40-Sprachen-Regel (`modules/i18n.py` + `tests/test_40_languages_parity.py`):**
  - Zentrale Lokalisierungsschicht: `LANG_40` = Spiegel von `language_packs`, RTL (ar/he/fa/ur), Fallback-Kette exakt→Familie→en→Key (nie eine Lücke).
  - Automatisierter Paritäts-Test: alle 40 Sprachcodes × alle Keys; Core-7 (de/en/en-GB/ar/fr/es/tr) mit Direkteinträgen; RTL-Abgleich gegen die DB; Farbnamen des Kinder-Zeichners für alle 40 Sprachen.
* **Unterphase 8.4 — Neue inklusive/Alltags-Module:**
  - `modules/kids_canvas.py` (Zeichner, gesprochene Farbnamen in 40 Sprachen, PIN-Löschung, Auto-Close, LLM-Pause),
  - `modules/quick_finder.py` (verlegte Gegenstände merken/finden per Stimme),
  - `modules/quick_notes_calc.py` (Diktier-Notizen getrennt vom Tagebuch + Offline-Koch-/Prozent-/Währungsrechner),
  - `modules/daily_briefing.py` (Tages-Briefing + Geräte-Check in Alltagssprache),
  - `modules/visual_alerts.py` (Hörbehinderten-Schicht: Vollbild-Puls + Live-Untertitel über TTS-Mirror),
  - `modules/senior_mode.py` (Touch-Entprellung, 4–6 XL-Kacheln, Medikamenten-Bestätigung),
  - `modules/reading_ruler.py` (Leselineal + Reizarm + 0,75×-Vorlesen),
  - `modules/travel_emergency.py` (Gast-Modus ohne Privatdaten + PIN-/Lockscreen-Notfallkarte + Zeitzonen).
  - UI-Integration: 27 neue API-Routen + Mic-Badge + Untertitel-Leiste (`ui/server.py`).
* **Systemregeln (verbindlich, geprüft im Gate-Check):** echte `storage/*.db` werden von Tests NIE berührt (tmp_path/iso-Kopien); Auto-Close (Verlassen speichert + entlädt, 0 Restlast); LLM-Vorrang via `LLMResourceArbiter`-Hooks (PanicStop/SoftLimiter/AccessibilityVoice bleiben unberührt); Offline = Normalzustand ohne Netz-Popups; i18n-Parität überall.
* **Gate-Check 8:** `tests/test_phase8_extras.py` (Mic-Mute-Vollstopp, 3-Stufen-Power inkl. Klassifikation, Buch-/Mushaf-Pfeilhijack LTR/RTL, alle globalen Shortcuts + `Ctrl+1..9`, Auto-Close, LLM-Pause, Privacy/Guest-Sandbox, alle Alltags-/Inklusionsmodule, alle 27 UI-Routen + Shell-Badge) + `tests/test_40_languages_parity.py` (40×Key-Sweep) — vollständig grün neben der Gesamt-Suite.
---

## Phase 9: Notfall-Mehrfachdruck, Voice-Notfallziel & SIM/LTE-Modem-Schnittstelle
* **Ziel:** Zuverlässige, absichtsbasierte Notfallauslösung (6–10-facher Tastendruck mit akustisch/visuellem Zähler-Feedback und sauberem Reset), das bei der Einrichtung per Voice festgelegte Notfallziel (Vertrauensperson/Betreuzungszentrale) mit lokalem Alarm + Offline-Notfallkarte + Fallback-Hierarchie, und die Software-Architektur für ein externes 4G/LTE-Modem mit Push-Push-SIM (Erkennung, SIM-Status, Signal, Anruf-Hook) mit vollständigem Modem-/Notfall-Status im Geräte-Check/Diagnostics.
* **Unterphase 9.1 — Mehrfachdruck-Erkennung (`core/emergency_trigger.py`):**
  - `min_presses` konfigurierbar im Bereich `6..10` (Standard `8`, Grenzen hart validiert).
  - Zeitfenster: Gesamtdauer `6,0 s` (EMERGENCY_WINDOW_S) und max. `1,2 s` Interval zwischen zwei Drücken (INTERVAL_MAX_S); beides konfigurierbar für Tests (injizierbare Uhr).
  - JEDER Druck gibt Feedback: Earcon (Zähl-Takt über die AccessibilityVoiceEngine) + Zustandsdiktat (Zähleranzahl, Zielmodus) für die visuelle Zähleranzeige „3 von 6“.
  - Reset sauber bei: Zeitablauf des Fensters/Intervals, aktiverem `2s-Touch-Lock` (Reset-Rückgabe enthält den Grund).
  - Interaktion mit `MicMuteController`: Bei ausgelöstem Notfall wird ein temporärer Notfall-Bypass des Mikrofons gewährt (`emergency_bypass_begin/end`), der Status klar gemeldet („Mikrofon ist aus — Notfallfreigabe“) und danach exakt die normale Mute-Logik wiederhergestellt; außerhalb des Notfalls bleibt die normale Mute-Logik unberührt.
* **Unterphase 9.2 — Voice-Notfallziel (`EmergencyTrigger` + `EmergencyCard`):**
  - Setup-Flow: Auswahl (Vertrauensperson/Betreuzungszentrale/Kontakt aus der Notfallkarte), Vorlesen der Auswahl, Bestätigung („Ist das richtig?“), Speicherung lokal (injizierbar); Vorlesen des gespeicherten Ziels bei jedem Notfall.
  - Auslösung (Schwelle erreicht): lokaler Alarm (Vollbild-Puls via `VisualAlertEngine`) + Ausgabe/Vorlesen der Offline-Notfallkarte aus `EmergencyCard` + Kontakt-Hook mit Ergebnisberichts-Matrix.
  - Fallbacks verbindlich: `no_network` (Netz-Probe injizierbar) → sofortiger Status „Kein Netz / kein Mobilfunk“ + lokaler Alarm + Offline-Notfallkarte, Kontakt-Hook wird NICHT aufgerufen; `target_unreachable` (Hook wirft/failed) → sofortiger lokaler Alarm + klare Statusmeldung, kein Dauerton/Endlosschleife.
* **Unterphase 9.3 — SIM/LTE-Modem-Schnittstelle (`core/modem_manager.py`):**
  - `ModemManager`: Modem-Erkennung (Geräte-Probe injizierbar — Tests laufen ohne Hardware), SIM-Status-FSM (`no_sim`→`sim_pin_required`→`sim_ready`→`registered`/`roaming`/`denied`), Signalqualität (0–5 Balken aus RSSI), Voice-/Anruf-Hook (`place_call(number)` → Ergebnis-Contract, Fehlschlag = strukturiertes Ergebnis, nie Exception-Leak).
  - Status-Abfrage `status()`: Modem vorhanden?, SIM-Status, Registrierung, Signal, bevorzugter Notfallpfad (`cellular` > `wlan` > `local_card` — konsistent mit dem Fallback der Auslösung).
  - Diagnostics-/Geräte-Check-Integration: `DiagnosticsSnapshot.modem_view(modem_manager)` liefert alle Zeilen (Modem erkannt/SIM/Signal/Notfallpfad) für die System-Ansicht.
* **40-Sprachen & UI:** Alle neuen Strings (Notfallzähl-Feedback, Setup-Prompts, Fallback-Meldungen, Modem-Statuszeilen) über `modules/i18n.py` (Core-7-Direkteinträge, Fallback-Kette, RTL); UI-Routen (`/api/emergency/trigger`, `/api/emergency/goal*`, `/api/emergency/feedback`, `/api/modem/status`) in `ui/server.py` mit Validierung/503-Degradation.
* **Gate-Check 9:** `tests/test_phase9_emergency_modem.py` + 40-Sprachen-Paritäts-Test — vollständig grün neben der Gesamt-Suite; echte `storage/*.db` nie berührt.
---

## Phase 10: Schreib- & Impuls-Tafel (Live Scribe Board)
* **Ziel:** Ein erweitertes Schreibmodul (`modules/live_scribe_board.py`): Multi-Keyword-Einstieg in allen Sprachen, PFLICHT-Abfrage „Handschrift vs. Computerschrift/Designschrift" beim Start (Sprache + Touch-Karten), Live-Diktat/-Text auf 800×1280 mit Bearbeiten/Absätzen/Auto-Fit/ Vorlesen, optionale lokale KI-Formatierung (llama.cpp + Arbiter, sicherer Rohtext-Fallback), Aufsteller-/Impuls-Pins (inkl. Quran-Aya zweisprachig RTL), Entwürfe in eigener `scribe_board.db`, Export an Notizen/Tagebuch, Auto-Close, 40-Sprachen-Parität, UI-Routen.
* **Unterphase 10.1 — Trigger & Pflicht-Auswahl:** `FastRouter`-Intent `scribe_open` + `detect_writing_trigger` (Triggergruppen de/en/ar/fr/es/tr/he/fa/ur); `start()` → `asking_mode`; Append/Revise/Paragraph/Read/Export verweigern ohne `choose_mode(handwriting|computer_design)`.
* **Unterphase 10.2 — Advanced Writing + KI:** Satz-Split (de/en/ar), `revise_last`, Absatzmarker, Auto-Fit normal→large→xl (Dichte-Grenzen 480/320/200), `read_aloud` (Captions-Mirror), `dictate()` über STT-Injection; `set_polish` + `polish_fn` (llama.cpp) mit sicherem Rohtext-Fallback bei disabled/Arbiter-busy/Hook-Fehler; `naive_polish` offline.
* **Unterphase 10.3 — Impulse, Drafts, Export, Auto-Close:** `pin_text` (text/quote/advice/aya) + `pin_aya` (Uthmani RTL + Übersetzung mit eigener Richtung, `display_dim`), `daily_impulse` + `daily_impulse_text`-Briefing-Slot ohne Kalender-Überladung; `scribe_drafts`/`scribe_pins` in `scribe_board.db` (isoliert), `restore_draft`, Export `notes`/`diary` (text_dir-respektierend, on-device); `leave()` = Save + 0-Restlast.
* **Gate-Check 10:** `tests/test_live_scribe_board.py` (128 Tests: Trigger, Pflicht-Modus, Design-Switch ohne Textverlust, Polish-Fallbacks, Aya-Pins, Impuls/Briefing, Export, Auto-Close, DB-Isolation, UI-Routen, Parität) — Gesamtsuite grün ohne Regressionen; echte `storage/*.db` nie berührt.
---

## Phase 11: Flexible Touch- & Sprachsteuerung (Lautstärke & Komfort)
* **Ziel:** Flexible, unauffällige Lautstärke- & Alltagskomfort-Steuerung — ganz ohne zusätzliche physische Hardware-Tasten. Deterministische Sprach-Intents (< 5 ms) für relative/absolute Lautstärke, Stummschaltung und Komfort-Navigation; 2-Finger-Wischgesten (vertikal = Lautstärke, horizontal = Zurück); Ctrl+Alt+↑/↓-Shortcuts und F8-Stumm-Toggle; schlanke Quick-Control-Schublade in der Kiosk-Shell (Slider je Kanal, Stumm-Toggle, Schnellaktionen), die sich bei Inaktivität/Außen-Antippen einklappt — ohne Modul-Reload (AJAX-only, kein Zustandsverlust). Ruhige Rückmeldung dezent über Live-Untertitel/Statuszeile (Blind-First gesprochen, ohne laufende Medien abzuwürgen).
* **Unterphase 11.1 — Sprach-Intents (`core/fast_router.py`):** `volume_up/down/set/mute/unmute` + `comfort_back/home/display_off/font/theme` + `panic_stop`; Parameter-Extraktion (strength fine/coarse/strong, channel-Aliase de/en/ar, percent 0..100, font-Richtung) und Prioritätsdisambiguierung („Koran lauter" = Volumen, nicht Sure).
* **Unterphase 11.2 — Lautstärke-Kern (`audio/volume_profiles.py`):** `step_channel` (fine ±2 / coarse ±15 / strong ±45, hart 0..100 geclamped), verlustfreies Mute (Level bleibt gespeichert, Restore beim Unmute, Up-Step belebt den Ton), `active_channel` (media aktiv → media, sonst TTS; alarm_prayer NIE automatisch).
* **Unterphase 11.3 — Gesten, Shortcuts, Quick-Control (`core/shortcuts.py`, `ui/server.py`):** `TwoFingerGestures` (vertikal/horizontal, Ablehnung zu kurz/diagonal), Ctrl+Alt+↑/↓ + F8; 3 Routen `/api/volume` (state), `/api/volume/adjust`, `/api/volume/channel` (Whitelist-Ops, 503-Degradation); Shell-Schublade mit Auto-Close (6-s-Idle/Außen-Antippen, AJAX-only).
* **Gate-Check 11:** `tests/test_volume_comfort.py` (110 Tests) — Gesamtsuite grün ohne Regressionen; echte `storage/*.db` nie berührt.
---

## Phase 12: Setup-gated Quran Al-Afasy Learn- & Einschlaf-Modus
* **Ziel:** Der optionale Islam/Koran-Anteil des Geräts ist strikt an die Einrichtungsauswahl gekoppelt („Setup-Gating"): Vorbereitung, verifizierter Download und Paketierung der Al-Afasy-Rezitation laufen jederzeit, aber LIVE Ladung/Anzeige/Wiedergabe gibt es NUR, wenn Islam in der Einrichtung gewählt wurde (`user_profile.religion_mode = 'islam'`). Rezitation läuft ausschließlich über echte Al-Afasy-Audio-Segmente aus `sacred_islam.db` (`quran_audio_segments`, Pfade-only) — niemals TTS/KI-Stimmen. Exakte Übersetzung/Transliteration strikt aus `quran_translations` (kind/lang_code) synchron zur laufenden Position; benutzerdefinierter Schlaf-Timer (5/10/20/beliebig, 1..720) mit exakter Fortsetzung am nächsten Vers/Segment über getrennte Schlaf- (`sleep_resume`) und Lern-Lesezeichen (`learning`); Auto-Close speichert beide Lesezeichen + 0 Restlast.
* **Unterphase 12.1 — Setup-Gate & verifizierter Download (`modules/quran_afasy_mode.py` + `setup/download_manager.py`):**
  - `QuranAfasyMode.islam_enabled()`: injizierter SetupGate-Proxy sonst read-only `user_profile.religion_mode` (`'islam'` = offen); fail-closed (Lesefehler → geschlossen).
  - `SegmentStore` (SHA-256 + Größe gegen Manifest): `available_local` (verifiziert) | `downloadable` | `downloadable_unverified`; `download_surah()` = Disk-Guard VOR Download (Ablehnung gesprochen), Plan via DownloadItem im DownloadManager (Fortschritt/Abbruch/`partial_discarded`), `verify_segment()`-Hook für den Download-Runner, `package_status()` als passive Sicht (keine aktive Fläche).
  - Offline = Normalzustand: alle Download-/Play-Pfade liefern strukturierte Ergebnisse (nie Popups/Exception-Leaks).
* **Unterphase 12.2 — Sync-Anzeige, Lern-/Wiederholungsmodus, Schlaf-Timer & exakte Fortsetzung:**
  - `play_ayah()` = Gate → Ayah-Bounds → Segment-Verifikation → exakte Anzeige-Payload (Uthmani RTL + Übersetzung 1:1 aus DB mit `translation_exact_source`) + Player-Aufruf; `display_off` hält Audio aktiv (Kanal `media_quran_books`, Gain ≤ 0,95).
  - `learning_start` (Lernmodus, Repeat-Schleife versweise), `repeat_toggle`, `next_ayah` (Surah-Grenze überschreitend); Lern-Fortschritt = Bookmark-Label `learning` + `learning_progress`-Zeile in eigener `afasy_sleep.db`.
  - `sleep_start(minutes)` validiert 1..720; `sleep_tick` (Ablauf) → Stop-Hook (Audio aus) + `_save_resume_from_active`: exakte letzte Position (Sure/Vers/Segment-Index) in `sleep_resume`-Tabelle + Bookmark-Label `sleep_resume` mit der NÄCHSTEN Position (nie von vorn, nie Wiederholungsschleife auf demselben Vers); `resume_position()` liest beides; `stop()`/`leave()` (Auto-Close) nutzen denselben Vertrag.
* **Unterphase 12.3 — Sprachbefehle, UI-Routen, 40 Sprachen:**
  - `core/fast_router.py`: 6 neue Intents `afasy_play`, `afasy_status`, `afasy_resume`, `afasy_translation` (An/Aus-Extraktion), `afasy_repeat`, `sleep_timer` (Minuten-Extraktion inkl. Wörter fünf/zehn/zwanzig, de/en/ar); Prioritätsliste erweitert; Anti-Falsch-Positiv-Matrix (Timer/Rezepte/Mushaf/Lautsärke unverändert).
  - `ui/server.py`: 16 Routen `/api/afasy*` (state/status/download/download/verify/download/cancel/play/learning/next/translation/sleep/sleep/state/sleep/cancel/resume/stop/leave/tick) — Validierung (400), Gate-Verweigerung (403), fehlende Position (404), Segment unverifiziert (409), 503-Degradation.
  - `modules/i18n.py`: 18 neue `afasy.*`-Keys (Core-7-Direkteinträge, Arabisch in echter Schrift, `{n}/{m}/{surah}/{ayah}`-Platzhalter); Paritäts-Sweep 40×18 = 720/720.
* **Gate-Check 12:** `tests/test_quran_afasy_mode.py` — **103 Tests** (Gate aktiv/inaktiv + fail-closed + echte-DB-Standard, Download-Plan/-Verifikation/-Ablehnung/-Disk-Guard/-Offline-Lauf, Sync-/Übersetzungs-Exaktheit 1:1 aus DB, Display-off-Vertrag, Lern-Wiederholung + Fortschritt, Schlaf-Timer benutzerdefiniert + Grenzen + Ablauf + nächste-Position-Vertrag + Lesezeichen-Trennung, Sprachbefehle + Latenzbudget < 5 ms + Anti-Falsch-Positiv, 16 UI-Routen inkl. 403/404/400/503, 40-Sprachen-Parität 18 Keys, DB-Isolation + Mutation-Guards). **Gesamtsuite 1259/1259 grün** (1138 → 1259, 0 Regressionen); echte `storage/*.db` nie berühmt (Prod-Postcheck 0 Geleaks, quick_check ok).
---

## Phase 13: 100 % Offline-Vorinstallation Al-Afasy (keine Verbindung beim Nutzer)
* **Ziel:** ALLE Al-Afasy-Audiodateien liegen vollständig vorinstalliert im System/Paket — Einrichtung, Setup-Gate-Freischaltung, Wiedergabe, Lern-/Wiederholungsmodus, Schlaf-Timer und exakte Fortsetzung laufen ohne WLAN/Internet. Der Legacy-Download-Hook bleibt API-kompatibel, wird aber zur rein lokalen Verifizierungs-Kurzschluss-Aktion und darf im Offline-Betrieb NIE blockieren oder Stör-Meldungen erzeugen.
* **Unterphase 13.1 — Vorinstallations-Paket (`setup/preinstalled_afasy.py` NEU):**
  - `PREINSTALLED_SOURCE_DIRS` (Repo-Checkout `audio/afasy_preinstalled`, Gerät `/opt/liveflow/app/packages/afasy_preinstalled`, schreibbarer Fallback `user_data/packages/afasy_preinstalled`); `MANIFEST_FILE = user_data/afasy_manifest.json`.
  - `load_segment_rows` / `load_segment_rows_source(surahs=…)` (read-only ar.alafasy-Zeilen), `find_source_dir`, `build_manifest_from_source` (jede Zeile SHA-256+Größe gegen Quelle, strikt all-or-nothing-Report), `ensure_preinstalled` (idempotent, kopiert fehlende/veränderte Dateien Quelle → Runtime-Store, post-copy Re-Verify, atomischer Manifest-Write tmp+os.replace; strukturierte Reports `preinstalled_seeded` / `preinstalled_ready` / `preinstalled_incomplete`, `network_used` IMMER False, niemals Raise) — Gerät macht beim vollständigen Paket NOTHING on first run.
  - `preinstallation_status(deep_verify, surahs)` = billige Existenz+Größe-Sicht (Sub-ms je Segment) für den Gerätestatus; `deep_verify` = Voll-SHA-256 (nur Audits).
  - Lazy-Imports (`modules.quran_afasy_mode` wird funktional importiert) — Zirkel-Import verhindert.
* **Unterphase 13.2 — Modul offline-first (`modules/quran_afasy_mode.py`):**
  - `QuranAfasyMode(..., manifest_file=…)` lädt das Vorinstallations-Manifest automatisch als Verifizierbasis (offline, kein Netz); `preinstallation_status()` (Existenz+Größe) + `QuranAfasyMode.preinstall()`-One-Call-Wrapper; `OFFLINE_PREINSTALLED = True`-Contract-Flag; `_offline_mode` immer True.
  - `download_surah` = lokale Verifikations-Kurzschluss-Aktion: verifizierte Surer → `already_verified` + gesprochenes `afasy.preinstalled_ready`; sonst strukturierte `preinstalled_incomplete`-Refusal — NIE Netz, NIE Block, NIE `DownloadManager`-Aufruf mehr.
  - `cancel_download` = harmloser Offline-NoOp (API-kompatibel, `network_used: False`).
* **Unterphase 13.3 — i18n/UI/Tests:**
  - 3 neue i18n-Keys `afasy.preinstalled_ready` / `afasy.preinstalled_incomplete` / `afasy.net_free` (Core-7 direkt, 40-Sweep erweitert auf 21 Keys = 840/840).
  - UI-Status-Route `/api/afasy` liefert jetzt `preinstalled`-Block (`offline_only: True`, `complete`).
  - `tests/test_quran_afasy_mode.py` erweitert: Klasse `TestOfflinePreinstalled` (7 Tests) — idempotente Vorinstallation ohne Netz, Offline-Erstbetrieb ohne manager (Play funktioniert), Download-Kurzschluss offline, unvollständiges Paket strukturiert ohne Netz, Gate bleibt über Vorinstallation hinaus aktiv, quellen-robust, Lern-/Schlaf-/Resume offline-only + Status-Route-Contract; Klasse `TestVerifiedDownload` auf Offline-Contract umgestellt (Kurzschluss/noop/no-network-Flags); AFASY_KEYS auf 21 erweitert.
* **Gate-Check 13:** Offline-Erstbetrieb ohne WLAN (Play/Lern/Schlaf/Resume OK mit `download_manager=None`), Vorinstallation idempotent + 0 Kopien auf der 2. Ausführung, keine Netz-Spuren in jeder Antwort (`network_used=False`/`offline_only=True`), Setup-Gate unverändert aktiv, exakte Fortsetzung unangetastet, 40-Sprachen-Parität 840/840. **Gesamtsuite 1277/1277 grün** (1259 → 1277, 0 Regressionen); echte `storage/*.db` nie berührt (Prod-Postcheck checkpoints 0, afasy-Bookmarks 0, quick_check ok).
---

## Phase 14: Systemweite visuelle Aufwertung + Gesunde Küche + 50+-Bewegung
* **Ziel:** Überall dort, wo Nutzer präzise sehen wollen, was passiert und wie etwas ausgeführt wird: deterministische, rein lokale SVG-Grafik (keine Assets, kein Netz), integriert in Gesundheitsroutinen, Kochbuch, Kinder-Lernwelt, Schreib-Tafel, Mushaf-Scaffold (setup-gated), Lesehilfe, Alarm-/Notfall-Signale. PLUS die neuen Fachfunktionen Gesunde Küche (Kalorien-/Protein-Ziele, gesunde Süßigkeiten) und Bewegung 50+ (gelenkschonend, sachlich, keine Heilversprechen). 100 % offline, kein Download.
* **Unterphase 14.1 — SVG-Engine (`ui/svg_visuals.py` NEU):**
  - Determinismus: identische Eingaben -> identische Bytes (fixe 2-Dezimal-Formatierung, sortierte Attribute); `data-offline="1"`-Marker auf JEDER Grafik; keine externen Ressourcen (`<image`/`xlink`/http verboten — nur die zwingende `xmlns`-Namespace- Kennung, kein Fetch); html.escape für alle dynamischen Labels (XSS-sicher).
  - 13 Generatoren: `step_flow` (nummerierte Kreise mit gespiegelten Pfeilen LTR/RTL), `progress_ring` (Donut), `pictogram` (20 Küchen-/Übungs-Glyphen), `timer_bar` (Segmentleiste mit RTL-Füllrichtung), `exercise_frame` (Start/Bewegung/Halten-Posen mit Gelenk- und Atem-Markern, Sitz-/Steh-/Balance-/Dehn-Variante), `trace_guide` (Nachzeichnen: Grundlinien, nummerierte Strichfolge mit Richtungspfeilen, RTL-gespiegelt), `nutrition_badges` (Kcal/Protein-Paar mit `~`-Schätzmarker), `compass_qibla` (N-Ring + Nadel nach bearing_deg), `reward_progress` (Sterne-Zeile), `alert_glyph` (Timer/Alarm/Gebet/Fehler/Akku/Info), `ruler_guide` (Lesefenster-Vorschau), `quran_page_scaffold` (Pergamentrahmen + Rosetten; **nur im Setup-Gate**), `scribe_style_preview` (Handschrift vs. Design).
  - Themes LIGHT/DARK/AUTO (-> Licht-Auflösung bei Build-Zeit)/high_contrast mit dedizierten Paletten; Schriftgrößen normal/large/xl (16/20/25,6 px wie ui/theme.py); 720×960-Inhalts­rahmen, 800×1280-optimiert.
* **Unterphase 14.2 — Gesunde Küche & gesunde Süßigkeiten (`modules/recipes_healthy_ext.py` NEU, Mixin auf `RecipesEngine` angehängt):**
  - 3 Kategorien `healthy_meals` / `healthy_sweets` / `light_diet` mit strikten Tag-Matchern (Ausschluss frittiert/geschlagen etc.), 2-stufiges Ranking (billiger Pre-Score -> Nutrition-Pass auf 400 Kandidaten — 0,8 s statt 3 s, CM5-Budget).
  - Kalorien-Limit (`max_kcal`/Portion), Protein-Ziel (`min_protein_g`), Protein-Anteil-Vorzug (`goal_protein_pct`) — alle harten, bestimmten Filter.
  - **Erhliche Schätzwerte**: `estimate_nutrition` über Referenztabellen (kcal + Protein je 100 g, Größen-Hints in Namen wie „1 (400g) Tin"), IMMER mit `estimated: True` + `formula: reference_table_v1` + gesprochenem „(Geschaetzt)"-Marker; niemals als Labor-/Analysedaten präsentiert.
  - `healthy_cook_guide` = Schritt-für-Schritt-Kochführung MIT SVG-Piktogramm je Schritt (Text-Klassifikator de/en, umlaut/folded-tolerant) + Timer-Balken bei Timern; Portionen-Skalierung + Einkaufslisten-Übernahme aus Phase 3 unverändert.
* **Unterphase 14.3 — Bewegung 50+ & gelenkschonend (`modules/health_coach_senior_ext.py` NEU, Mixin auf `HealthCoachService` angehängt):**
  - 4 strukturierte Low-Impact-Routinen: `mobilisation_50` (8 Schritte), `low_impact_strength_50` (9), `balance_50` (7, immer mit Stütze), `stretch_50` (7) — Sitz-/Steh-/Balance-Wechsel, Pausen- und Tempo-Schritte in JEDER Routine.
  - **Sachliche, schonende Führung ohne Heilversprechen**: konstantere Sicherheit-Hinweis (`health.senior50.safety_note`, alle 40 Sprachen) — „Schonendes Tempo… bei Schmerzen abbrechen und ärztlich abklären. Allgemeine Fitness-Führung, keine Therapie."; `medical_claims: False` auf jeder Oberfläche.
  - Jede Schritt-Zeile: Übungstext + Timer + Posen-Frame (`start/move/hold`) + Atem-Marker (inhale/neutral/exhale) + Gelenk-Schutz-Marker + SVG-Frame; gesprochene Führung via injizierte Voice-Engine (Voice-Parität).
* **Unterphase 14.4 — Sprachbefehle (`core/fast_router.py`):** 7 neue Intents: `healthy_meals` („gesunde Hauptspeise", „leichte Kost"), `healthy_sweets` („gesunde Süßigkeit"), `healthy_goal` (Kalorienlimit/Protein-Extraktion: „unter 400 kcal", „Protein mindestens 30 g", %-Anteil), `senior50_routine` („Routine für 50", „gelenkschonende Übung", Slug-Ableitung mobilisation/strength/balance/stretch), `step_next`/`step_prev` (Schritt vor/zurück, ue/ü-tolerant), `exercise_pause` („Pause"); alle de/en/er/en/ar; Anti-Falsch-Positiv-Matrix unverändert (Timer/Rezepte/Volume/unknown bleibt); Prioritätsliste erweitert.
* **Unterphase 14.5 — UI-Routen (`ui/server.py`):** 8 neue Routen: `GET /api/healthy/categories`, `POST /api/healthy/recipes` (Filter validiert: category/max_kcal/min_protein_g/goal_protein_pct/max_minutes), `POST /api/recipes/nutrition`, `POST /api/recipes/cook_guide`, `GET /api/health/senior50`, `POST /api/health/senior50/start`, `GET /api/health/senior50/safety`, `POST /api/svg` (Generator-Dispatch mit art-Whitelist + Parameter-Validierung 400). **`quran_page_scaffold` über die SVG-Route ist SETUP-GATED (403 + gesprochene `afasy.gate_off`-Ablehnung, solange Islam nicht gewählt)**; alle anderen SVG-Arten sind zustandslos/offline (kein Dienst nötig).
* **Unterphase 14.6 — i18n:** 13 neue Keys (3 Kategorie-Namen, kcal-/Protein-Ziel-Sätze, estimated-Note, senior50-Titel/Safety/Step-next/prev/pause, visuals-Titel/Offline-Note) — Core-7-Direkteinträge, 40-Sweep 520/520, Arabisch in echter Schrift.
* **Gate-Check 14:** `tests/test_phase14_visuals.py` — **112 Tests** (SVG-Determinismus/-Themes/-RTL-Fallspiegelung/-Escaping/-Validierung, Gesunde-Küche-Ranking + Filter + Schätzwert-Kennzeichnung + Piktogramm-Klassifikator + Cook-Guide-Mit-SVG, 4×50+-Routinen-Inklusive-Safety + Voice-Parität, Router-Matrix inkl. Anti-Falsch-Positiv + Latenzbudget, 8 UI-Routen inkl. Gate 403/Validierung 400/503, 40-Sprachen-Parität 13 Keys, DB-Schutz + Offline-Contract in JEDER generierten Grafik). **Gesamtsuite 1402/1402 grün** (1277 → 1402, 0 Regressionen); echte `storage/*.db` nie berührt (Prod-Postcheck: liveflow ok/checkpoints 0, recipes ok, sacred ok/afasy-Bookmarks 0).
* **Phase-9-Details (2026-12-07, Gate-Check 9 ERFÜLLT — 858/858 Tests grün):**
  - `core/emergency_trigger.py`: `EmergencyTrigger` (`press()` FSM: `min_presses` 6..10 hart validiert via `clamp_min_presses`, effektives Fenster = max(6,0 s, (min-1)×1,2 s + Epsilon) damit ein Volltempo-Ablauf NIE fälschlich verfällt, Intervall-Gap mit 10 ms Boundary-Toleranz gegen Float-Jitter, `reset(reason)`, `touch_lock_check` priorisiert vor dem Zähler, per-Press-Feedback = Earcon PROCESSING-Takt + gesprochener Zähler i18n „3 von 6“). `EmergencyGoalStore` (eigenes Table in emergency.db, propose/confirm-Flow mit gesprochener Bestätigung + Persistenz-Test). `_trigger()` → `_execute_flow()`: lokaler Alarm (VisualAlertEngine `alert('error', …)`) + Notfallkarten-Vorlesen (injizierbar, read-only) + Kontakt-Hook NUR bei Netz; Fallbacks `no_network` (Hook NICHT aufgerufen, klarer Status), `no_goal_configured`, `target_unreachable` (Hook-Exception strukturiert), `flow_complete`. Mikrofon: temporärer Notfall-Bypass (`emergency_bypass_begin/end` an `MicMuteController`) mit garantierter Wiederherstellung im `finally`, normale Mute-Logik außerhalb unberührt.
  - `core/modem_manager.py`: `ModemManager` (injizierbare `probe_fn`/`sim_read_fn`/`signal_fn`/`wlan_probe`/`call_hook`), SIM-FSM (`no_sim→sim_pin_required→sim_ready→registered/roaming/denied`, unbekannte States → no_sim), `rssm_to_bars()` (0–5 aus RSSI ≤ -100 = 0 Balken), `place_call()` mit strukturiertem Ergebnis-Contract (kein Modem/SIM nicht registriert/kein Hook/Hook-Crash = strukturierte Ergebnisse, nie Exceptions), `status()` inkl. Notfallpfad (`cellular > wlan > local_card`). `DiagnosticsSnapshot.modem_view()` liefert die Diagnose-Zeilen (Modem/SIM/Registered/Signal/Emergency-path).
  - `modules/i18n.py`: 15 neue Keys (`emergency.count_feedback/reset/reset_touch_lock/goal_proposal/goal_confirm_prompt/goal_saved/goal_read/alarm_active/no_network/no_goal/target_unreachable/flow_complete/mic_emergency_bypass`, `modem.detected/not_detected/sim_status/signal/emergency_path`) — alle mit Core-7-Direkteinträgen (de/en/en-GB/ar/fr/es/tr) + Arabisch in echter arabischer Schrift.
  - **Bug-Isolation korrigiert:** `tests/test_phase2_brain.py::TestContextGuard` (alt: nutzte die ECHTE liveflow.db → 452 geleakte Checkpoint-Zeilen) läuft jetzt auf schema-copies; Geleakte Testzeilen aus `session_checkpoints` entfernt (0 Rest, quick_check ok).
  - UI: 9 Routen (`/api/emergency/press|reset|status|goal/propose|goal/confirm|goal|feedback`, `/api/modem/status`, Diagnostics erweitert um `modem`-Block) — validiert, 503-degradiert, 404 ohne Ziel.
