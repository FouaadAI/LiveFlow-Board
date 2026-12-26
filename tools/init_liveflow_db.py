"""LiveFlow OS - tools/init_liveflow_db.py

Initialize storage/liveflow.db (the central user/data system DB) exactly per
workflow.md step 1.1: all 16 tables with verbatim constraints, WAL mode,
language pack catalog (all Piper/whisper languages incl. LTR/RTL metadata),
default health routines and starter flashcard decks.
"""

from __future__ import annotations

import json
import sqlite3
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
OUT_DB = REPO_ROOT / "storage" / "liveflow.db"

# ---------------------------------------------------------------------------
# Piper TTS voices (available offline voice models) + whisper support matrix
# language_packs: BCP-47 code, native name, english name, text_dir, font family,
# approx voice file size. piper_installed=0 means downloadable via package_manager.
# ---------------------------------------------------------------------------
LANGUAGE_PACKS: list[tuple] = [
    # lang_code, native_name, english_name, text_dir, piper_voice_id, font_family, size_mb
    ("en", "English", "English", "ltr", "en_US-amy-medium", "Noto Sans", 63),
    ("en-GB", "English (UK)", "English (United Kingdom)", "ltr", "en_GB-alba-medium", "Noto Sans", 62),
    ("de", "Deutsch", "German", "ltr", "de_DE-thorsten-medium", "Noto Sans", 61),
    ("fr", "Français", "French", "ltr", "fr_FR-upmc-medium", "Noto Sans", 63),
    ("es", "Español", "Spanish", "ltr", "es_ES-carlfm-x_low", "Noto Sans", 26),
    ("it", "Italiano", "Italian", "ltr", "it_IT-riccardo-x_low", "Noto Sans", 31),
    ("pt", "Português", "Portuguese", "ltr", "pt_PT-tugao-medium", "Noto Sans", 64),
    ("nl", "Nederlands", "Dutch", "ltr", "nl_NL-ronnie-x_low", "Noto Sans", 25),
    ("tr", "Türkçe", "Turkish", "ltr", "tr_TR-fahrettin-medium", "Noto Sans", 55),
    ("ru", "Русский", "Russian", "ltr", "ru_RU-irina-medium", "Noto Sans", 63),
    ("uk", "Українська", "Ukrainian", "ltr", "uk_UA-lada-x_low", "Noto Sans", 25),
    ("pl", "Polski", "Polish", "ltr", "pl_PL-darkman-medium", "Noto Sans", 62),
    ("ar", "العربية", "Arabic", "rtl", "ar_JO-kareem-medium", "Noto Naskh Arabic", 63),
    ("fa", "فارسی", "Persian", "rtl", "fa_IR-amir-medium", "Noto Naskh Arabic", 60),
    ("ur", "اردو", "Urdu", "rtl", None, "Noto Naskh Arabic", 0),
    ("he", "עברית", "Hebrew", "rtl", None, "Noto Sans Hebrew", 0),
    ("hi", "हिन्दी", "Hindi", "ltr", "hi_IN-pratham-medium", "Noto Sans Devanagari", 63),
    ("zh", "中文", "Chinese", "ltr", "zh_CN-huayan-medium", "Noto Sans CJK", 68),
    ("ja", "日本語", "Japanese", "ltr", "ja_JP-tatsuya-x_low", "Noto Sans CJK", 26),
    ("ko", "한국어", "Korean", "ltr", None, "Noto Sans CJK", 0),
    ("sv", "Svenska", "Swedish", "ltr", "sv_SE-nilst-medium", "Noto Sans", 60),
    ("no", "Norsk", "Norwegian", "ltr", "nb_NO-talesyntese-medium", "Noto Sans", 58),
    ("da", "Dansk", "Danish", "ltr", "da_DK-talesyntese-medium", "Noto Sans", 62),
    ("fi", "Suomi", "Finnish", "ltr", "fi_FI-harri-medium", "Noto Sans", 64),
    ("cs", "Čeština", "Czech", "ltr", "cs_CZ-jirka-medium", "Noto Sans", 58),
    ("sk", "Slovenčina", "Slovak", "ltr", "sk_SK-lili-x_low", "Noto Sans", 25),
    ("el", "Ελληνικά", "Greek", "ltr", "el_GR-rapunzelina-x_low", "Noto Sans", 31),
    ("hu", "Magyar", "Hungarian", "ltr", "hu_HU-diana-medium", "Noto Sans", 67),
    ("ro", "Română", "Romanian", "ltr", "ro_RO-mihai-medium", "Noto Sans", 63),
    ("bg", "Български", "Bulgarian", "ltr", "bg_BG-borislav-medium", "Noto Sans", 24),
    ("sr", "Српски", "Serbian", "ltr", "sr_RS-iveta-x_low", "Noto Sans", 26),
    ("hr", "Hrvatski", "Croatian", "ltr", "hr_HR-luka-x_low", "Noto Sans", 25),
    ("sw", "Kiswahili", "Swahili", "ltr", "sw_CD-lanfrica-medium", "Noto Sans", 60),
    ("id", "Bahasa Indonesia", "Indonesian", "ltr", "id_ID-arif-medium", "Noto Sans", 61),
    ("ms", "Bahasa Melayu", "Malay", "ltr", "ms_MY-osman-x_low", "Noto Sans", 25),
    ("bn", "বাংলা", "Bengali", "ltr", None, "Noto Sans Bengali", 0),
    ("ta", "தமிழ்", "Tamil", "ltr", None, "Noto Sans Tamil", 0),
    ("te", "తెలుగు", "Telugu", "ltr", None, "Noto Sans Telugu", 0),
    ("vi", "Tiếng Việt", "Vietnamese", "ltr", "vi_VN-va_naruto_medium", "Noto Sans", 61),
    ("th", "ไทย", "Thai", "ltr", None, "Noto Sans Thai", 0),
]

# whisper.cpp supports all above (multilingual base models); rtl languages flagged
RTL_LANGS = {"ar", "fa", "ur", "he"}


def lang_rows():
    rows = []
    for code, native, english, tdir, voice, font, mb in LANGUAGE_PACKS:
        tdir = "rtl" if code.split("-")[0] in RTL_LANGS else tdir
        rows.append((code, native, english, tdir, voice, 0, 1, font, mb))
    return rows


DEFAULT_HEALTH_ROUTINES: list[tuple] = [
    # slug, title_json, category, duration_sec, steps_json
    ("7-min-workout",
     json.dumps({"en": "7-Minute Workout", "de": "7-Minuten-Workout", "ar": "تمرين ٧ دقائق"}),
     "workout", 420,
     json.dumps([
         {"step": 1, "text_en": "Jumping jacks", "text_de": "Hampelmänner", "timer_sec": 30},
         {"step": 2, "text_en": "Wall sit", "text_de": "Wandsitz", "timer_sec": 30},
         {"step": 3, "text_en": "Push-ups", "text_de": "Liegestütze", "timer_sec": 30},
         {"step": 4, "text_en": "Abdominal crunches", "text_de": "Bauch-Crunches", "timer_sec": 30},
         {"step": 5, "text_en": "Step-ups", "text_de": "Stepper", "timer_sec": 30},
         {"step": 6, "text_en": "Squats", "text_de": "Kniebeugen", "timer_sec": 30},
         {"step": 7, "text_en": "Triceps dips", "text_de": "Trizeps-Dips", "timer_sec": 30},
         {"step": 8, "text_en": "Plank", "text_de": "Unterarmstütz", "timer_sec": 30},
         {"step": 9, "text_en": "High knees", "text_de": "Knieheben", "timer_sec": 30},
         {"step": 10, "text_en": "Lunges", "text_de": "Ausfallschritte", "timer_sec": 30},
         {"step": 11, "text_en": "Push-ups with rotation", "text_de": "Liegestütze mit Drehung", "timer_sec": 30},
         {"step": 12, "text_en": "Side plank", "text_de": "Seitlicher Unterarmstütz", "timer_sec": 30},
     ])),
    ("ruecken-dehnung",
     json.dumps({"en": "Back Stretch", "de": "Rücken-Dehnung", "ar": "تمدد الظهر"}),
     "stretch", 240,
     json.dumps([
         {"step": 1, "text_en": "Cat-cow stretch", "text_de": "Katze-Kuh", "timer_sec": 60},
         {"step": 2, "text_en": "Child's pose", "text_de": "Kind-Haltung", "timer_sec": 60},
         {"step": 3, "text_en": "Seated spinal twist", "text_de": "Drehung im Sitzen", "timer_sec": 60},
         {"step": 4, "text_en": "Standing forward fold", "text_de": "Stehende Vorbeuge", "timer_sec": 60},
     ])),
    ("4-7-8-atmung",
     json.dumps({"en": "4-7-8 Breathing", "de": "4-7-8-Atmung", "ar": "تنفس ٤-٧-٨"}),
     "breathing", 240,
     json.dumps([
         {"step": 1, "text_en": "Inhale through nose (4s)", "text_de": "Einatmen durch die Nase (4s)", "timer_sec": 4},
         {"step": 2, "text_en": "Hold breath (7s)", "text_de": "Atem anhalten (7s)", "timer_sec": 7},
         {"step": 3, "text_en": "Exhale through mouth (8s)", "text_de": "Ausatmen durch den Mund (8s)", "timer_sec": 8},
     ]) + "",  # repeat cycles at runtime
     ),
    ("augen-mikropause",
     json.dumps({"en": "Eye Micro-Break", "de": "Augen-Mikropause", "ar": "استراحة العين"}),
     "focus", 60,
     json.dumps([
         {"step": 1, "text_en": "Look 6 m away for 20 s", "text_de": "6 m weit schauen (20 s)", "timer_sec": 20},
         {"step": 2, "text_en": "Blink slowly 10x", "text_de": "Langsam 10x blinzeln", "timer_sec": 20},
         {"step": 3, "text_en": "Circle eyes gently", "text_de": "Augen sanft kreisen lassen", "timer_sec": 20},
     ])),
]

STARTER_DECKS = [
    ("Everyday Basics 1 (en-de)", "en", "de", "basics", [
        ("cat", "Katze", "The cat sleeps."), ("dog", "Hund", "The dog runs."),
        ("sun", "Sonne", "The sun shines."), ("water", "Wasser", "Drink water."),
        ("house", "Haus", "My house is small."), ("apple", "Apfel", "I eat an apple."),
        ("bread", "Brot", "Fresh bread."), ("book", "Buch", "This is my book."),
        ("tree", "Baum", "The tree is green."), ("day", "Tag", "Have a nice day."),
    ]),
    ("الأرقام والألوان (ar-de)", "ar", "de", "numbers-colors", [
        ("واحد", "eins", ""), ("اثنان", "zwei", ""), ("ثلاثة", "drei", ""),
        ("أحمر", "rot", ""), ("أزرق", "blau", ""), ("أخضر", "grün", ""),
        ("أصفر", "gelb", ""), ("أسود", "schwarz", ""),
        ("نجمة", "Stern", ""), ("قمر", "Mond", ""),
    ]),
]


def main() -> int:
    OUT_DB.parent.mkdir(parents=True, exist_ok=True)
    if OUT_DB.exists():
        OUT_DB.unlink()
    conn = sqlite3.connect(str(OUT_DB))
    conn.execute("PRAGMA foreign_keys=ON")

    # ---- 16 tables, verbatim per workflow.md ----
    conn.executescript("""
CREATE TABLE system_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL, updated_at TEXT NOT NULL);

CREATE TABLE user_profile(
  id INTEGER PRIMARY KEY CHECK (id=1), display_name TEXT, primary_lang TEXT NOT NULL DEFAULT 'en',
  secondary_lang TEXT, timezone TEXT NOT NULL DEFAULT 'UTC', unit_system TEXT NOT NULL DEFAULT 'metric',
  time_format TEXT NOT NULL DEFAULT '24h', pin_hash TEXT, privacy_locked INTEGER NOT NULL DEFAULT 0,
  religion_mode TEXT NOT NULL DEFAULT 'none', morning_hour INTEGER NOT NULL DEFAULT 7,
  evening_hour INTEGER NOT NULL DEFAULT 22, created_at TEXT NOT NULL, updated_at TEXT NOT NULL);

CREATE TABLE language_packs(
  lang_code TEXT PRIMARY KEY, native_name TEXT NOT NULL, english_name TEXT NOT NULL,
  text_dir TEXT NOT NULL DEFAULT 'ltr', piper_voice_id TEXT,
  piper_installed INTEGER NOT NULL DEFAULT 0, whisper_supported INTEGER NOT NULL DEFAULT 1,
  font_family TEXT NOT NULL, file_size_mb REAL DEFAULT 0);

CREATE TABLE session_checkpoints(
  checkpoint_id TEXT PRIMARY KEY, session_id TEXT NOT NULL, step_index INTEGER NOT NULL,
  active_goal TEXT, completed_steps_json TEXT NOT NULL, pending_action TEXT, ui_state_json TEXT,
  token_budget_used INTEGER NOT NULL, created_at TEXT NOT NULL);

CREATE TABLE diary_entries(
  id INTEGER PRIMARY KEY AUTOINCREMENT, lang_code TEXT NOT NULL, text_dir TEXT NOT NULL DEFAULT 'ltr',
  content TEXT NOT NULL, summary TEXT, mood_score INTEGER,
  tags_json TEXT NOT NULL DEFAULT '[]', source_type TEXT NOT NULL DEFAULT 'voice',
  audio_duration_sec REAL, created_at TEXT NOT NULL);

CREATE TABLE diary_embeddings(
  entry_id INTEGER PRIMARY KEY REFERENCES diary_entries(id) ON DELETE CASCADE,
  model_name TEXT NOT NULL, dim INTEGER NOT NULL, vector_blob BLOB NOT NULL, norm REAL NOT NULL);

CREATE TABLE lists_items(
  id INTEGER PRIMARY KEY AUTOINCREMENT, list_type TEXT NOT NULL, title TEXT NOT NULL,
  quantity TEXT, category TEXT, is_done INTEGER NOT NULL DEFAULT 0, due_at TEXT,
  priority INTEGER NOT NULL DEFAULT 0, lang_code TEXT DEFAULT 'en',
  created_at TEXT NOT NULL, updated_at TEXT NOT NULL);

CREATE TABLE calendar_events(
  id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, description TEXT,
  start_at TEXT NOT NULL, end_at TEXT, all_day INTEGER NOT NULL DEFAULT 0,
  recurrence_rule TEXT, reminder_minutes INTEGER DEFAULT 15,
  alarm_tone TEXT DEFAULT 'chime_soft', is_active INTEGER NOT NULL DEFAULT 1,
  external_uid TEXT, created_at TEXT NOT NULL);

CREATE TABLE books_library(
  id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, author TEXT, lang_code TEXT NOT NULL,
  text_dir TEXT NOT NULL DEFAULT 'ltr', file_format TEXT NOT NULL, file_path TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'queued', total_chapters INTEGER NOT NULL DEFAULT 0,
  total_sentences INTEGER NOT NULL DEFAULT 0, current_chapter INTEGER NOT NULL DEFAULT 0,
  current_sentence INTEGER NOT NULL DEFAULT 0, last_read_at TEXT, added_at TEXT NOT NULL);

CREATE TABLE book_sentences(
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  book_id INTEGER NOT NULL REFERENCES books_library(id) ON DELETE CASCADE,
  chapter_index INTEGER NOT NULL, sentence_index INTEGER NOT NULL, text_content TEXT NOT NULL);

CREATE TABLE reading_clips(
  id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, source_label TEXT,
  lang_code TEXT NOT NULL, text_dir TEXT NOT NULL DEFAULT 'ltr', full_text TEXT NOT NULL,
  current_sentence INTEGER NOT NULL DEFAULT 0, is_archived INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL);

CREATE TABLE flashcard_decks(
  id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, front_lang TEXT NOT NULL,
  back_lang TEXT NOT NULL, category TEXT, created_at TEXT NOT NULL);

CREATE TABLE flashcards(
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  deck_id INTEGER NOT NULL REFERENCES flashcard_decks(id) ON DELETE CASCADE,
  front_text TEXT NOT NULL, back_text TEXT NOT NULL, example_text TEXT,
  ease_factor REAL NOT NULL DEFAULT 2.5, interval_days INTEGER NOT NULL DEFAULT 0,
  repetitions INTEGER NOT NULL DEFAULT 0, next_review_at TEXT NOT NULL);

CREATE TABLE health_routines(
  id INTEGER PRIMARY KEY AUTOINCREMENT, slug TEXT UNIQUE NOT NULL, title_json TEXT NOT NULL,
  category TEXT NOT NULL, duration_sec INTEGER NOT NULL, steps_json TEXT NOT NULL);

CREATE TABLE health_logs(
  id INTEGER PRIMARY KEY AUTOINCREMENT, log_type TEXT NOT NULL, numeric_value REAL,
  unit TEXT, note TEXT, routine_id INTEGER REFERENCES health_routines(id), logged_at TEXT NOT NULL);

CREATE TABLE system_telemetry(
  id INTEGER PRIMARY KEY AUTOINCREMENT, cpu_temp_c REAL NOT NULL, ram_used_mb INTEGER NOT NULL,
  ram_free_mb INTEGER NOT NULL, disk_free_mb INTEGER NOT NULL, battery_pct INTEGER,
  is_charging INTEGER, recorded_at TEXT NOT NULL);
""")

    # ---- useful indexes ----
    conn.executescript("""
CREATE INDEX idx_diary_created ON diary_entries(created_at);
CREATE INDEX idx_diary_lang ON diary_entries(lang_code);
CREATE INDEX idx_lists_type_done ON lists_items(list_type, is_done);
CREATE INDEX idx_cal_start ON calendar_events(start_at);
CREATE INDEX idx_flash_next_review ON flashcards(next_review_at);
CREATE INDEX idx_health_logs_type ON health_logs(log_type, logged_at);
CREATE INDEX idx_telemetry_recorded ON system_telemetry(recorded_at);
""")

    # ---- prefill language packs ----
    now = "2026-12-06T00:00:00Z"
    conn.executemany(
        "INSERT INTO language_packs(lang_code, native_name, english_name, text_dir, piper_voice_id, "
        "piper_installed, whisper_supported, font_family, file_size_mb) VALUES(?,?,?,?,?,?,?,?,?)",
        lang_rows())

    # ---- user_profile row 1 ----
    conn.execute(
        "INSERT INTO user_profile(id, created_at, updated_at) VALUES(1, ?, ?)", (now, now))

    # ---- default health routines ----
    for slug, title, cat, dur, steps in DEFAULT_HEALTH_ROUTINES:
        conn.execute(
            "INSERT INTO health_routines(slug, title_json, category, duration_sec, steps_json) VALUES(?,?,?,?,?)",
            (slug, title, cat, dur, steps))

    # ---- starter flashcard decks ----
    for name, fl, bl, cat, cards in STARTER_DECKS:
        cur = conn.execute(
            "INSERT INTO flashcard_decks(name, front_lang, back_lang, category, created_at) VALUES(?,?,?,?,?)",
            (name, fl, bl, cat, now))
        deck_id = cur.lastrowid
        for front, back, example in cards:
            conn.execute(
                "INSERT INTO flashcards(deck_id, front_text, back_text, example_text, next_review_at) "
                "VALUES(?,?,?,?,?)", (deck_id, front, back, example, now))

    # ---- system_meta defaults ----
    meta = [("db_version", "1.0.0"), ("schema_version", "1"),
            ("first_boot_completed", "0"), ("built_with", "tools/init_liveflow_db.py"),
            ("built_at", now)]
    conn.executemany("INSERT INTO system_meta(key, value, updated_at) VALUES(?,?,?)",
                     [(k, v, now) for k, v in meta])

    conn.commit()
    conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    conn.execute("PRAGMA journal_mode=WAL")
    conn.commit()

    tables = [r[0] for r in conn.execute(
        "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'")]
    stats = {
        "tables": len(tables),
        "language_packs": conn.execute("SELECT COUNT(*) FROM language_packs").fetchone()[0],
        "health_routines": conn.execute("SELECT COUNT(*) FROM health_routines").fetchone()[0],
        "decks": conn.execute("SELECT COUNT(*) FROM flashcard_decks").fetchone()[0],
        "flashcards": conn.execute("SELECT COUNT(*) FROM flashcards").fetchone()[0],
        "size_bytes": OUT_DB.stat().st_size,
    }
    print("liveflow.db initialized:", stats)
    conn.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
