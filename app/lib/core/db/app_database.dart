import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../settings/app_settings.dart';

/// Writable user database (`liveflow.db`).
///
/// Content databases (`recipes.db`, `sacred_islam.db`, `kids_learn.db`) are
/// opened read-only by [ContentRepository] and never touched here.
class AppDatabase {
  AppDatabase._(this.db, this.path);

  final Database db;
  final String path;

  static const int schemaVersion = 7;

  static Future<AppDatabase> open({
    required String path,
    DatabaseFactory? factory,
    bool enableWal = true,
  }) async {
    final f = factory ?? databaseFactory;
    final db = await f.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: schemaVersion,
        singleInstance: false,
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
        },
        onCreate: (db, version) async {
          await _createV7Schema(db);
          await _seed(db);
        },
        onUpgrade: (db, oldVersion, newVersion) async {
          if (oldVersion < 2) {
            await _migrateV1ToV2(db);
          }
          if (oldVersion < 3) {
            await _migrateV2ToV3(db);
          }
          if (oldVersion < 4) {
            await _migrateV3ToV4(db);
          }
          if (oldVersion < 5) {
            await _migrateV4ToV5(db);
          }
          if (oldVersion < 6) {
            await _migrateV5ToV6(db);
          }
          if (oldVersion < 7) {
            await _migrateV6ToV7(db);
          }
        },
      ),
    );
    if (enableWal) {
      try {
        await db.rawQuery('PRAGMA journal_mode=WAL');
        await db.execute('PRAGMA synchronous=NORMAL');
      } catch (_) {
        // Some test/desktop filesystems do not support WAL; the app still works.
      }
    }
    return AppDatabase._(db, path);
  }

  static Future<void> _seed(DatabaseExecutor db) async {
    final now = DateTime.now().toUtc().toIso8601String();
    await db.insert(
      'user_profile',
      {
        'id': 1,
        'primary_lang': 'en',
        'unit_system': 'metric',
        'time_format': '24h',
        'religion_mode': 'none',
        'morning_hour': 7,
        'evening_hour': 21,
        'created_at': now,
        'updated_at': now,
      },
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
    await db.insert(
      'system_meta',
      {'key': 'schema_version', 'value': '$schemaVersion', 'updated_at': now},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  static Future<void> _createV2Schema(DatabaseExecutor db) async {
    // --- Python-compatible core tables -------------------------------------
    await db.execute('''
      CREATE TABLE IF NOT EXISTS system_meta (
        key TEXT PRIMARY KEY, value TEXT, updated_at TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS user_profile (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        display_name TEXT, primary_lang TEXT DEFAULT 'en', secondary_lang TEXT,
        timezone TEXT, unit_system TEXT DEFAULT 'metric', time_format TEXT DEFAULT '24h',
        pin_hash TEXT, privacy_locked INTEGER DEFAULT 0, religion_mode TEXT DEFAULT 'none',
        morning_hour INTEGER DEFAULT 7, evening_hour INTEGER DEFAULT 21,
        created_at TEXT, updated_at TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS language_packs (
        lang_code TEXT PRIMARY KEY, native_name TEXT, english_name TEXT, text_dir TEXT,
        piper_voice_id TEXT, piper_installed INTEGER DEFAULT 0,
        whisper_supported INTEGER DEFAULT 0, font_family TEXT, file_size_mb REAL DEFAULT 0
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS diary_entries (
        id INTEGER PRIMARY KEY AUTOINCREMENT, lang_code TEXT DEFAULT 'en', text_dir TEXT DEFAULT 'ltr',
        content TEXT NOT NULL, summary TEXT, mood_score INTEGER, tags_json TEXT,
        source_type TEXT DEFAULT 'text', audio_duration_sec REAL, created_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS diary_embeddings (
        entry_id INTEGER PRIMARY KEY, model_name TEXT, dim INTEGER, vector_blob BLOB, norm REAL,
        FOREIGN KEY (entry_id) REFERENCES diary_entries(id) ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS calendar_events (
        id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, description TEXT,
        start_at TEXT NOT NULL, end_at TEXT, all_day INTEGER DEFAULT 0, recurrence_rule TEXT,
        reminder_minutes INTEGER, alarm_tone TEXT, is_active INTEGER DEFAULT 1,
        external_uid TEXT, created_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS lists_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT, list_type TEXT DEFAULT 'shopping', title TEXT NOT NULL,
        quantity TEXT, category TEXT, is_done INTEGER DEFAULT 0, due_at TEXT, priority INTEGER DEFAULT 0,
        lang_code TEXT DEFAULT 'en', created_at TEXT NOT NULL, updated_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS flashcard_decks (
        id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, front_lang TEXT, back_lang TEXT,
        category TEXT, created_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS flashcards (
        id INTEGER PRIMARY KEY AUTOINCREMENT, deck_id INTEGER, front_text TEXT NOT NULL,
        back_text TEXT NOT NULL, example_text TEXT, ease_factor REAL DEFAULT 2.5,
        interval_days INTEGER DEFAULT 0, repetitions INTEGER DEFAULT 0, next_review_at TEXT,
        FOREIGN KEY (deck_id) REFERENCES flashcard_decks(id) ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS books_library (
        id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, author TEXT, lang_code TEXT,
        text_dir TEXT, file_format TEXT, file_path TEXT, status TEXT DEFAULT 'new',
        total_chapters INTEGER DEFAULT 0, total_sentences INTEGER DEFAULT 0,
        current_chapter INTEGER DEFAULT 0, current_sentence INTEGER DEFAULT 0,
        last_read_at TEXT, added_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS book_sentences (
        id INTEGER PRIMARY KEY AUTOINCREMENT, book_id INTEGER NOT NULL, chapter_index INTEGER,
        sentence_index INTEGER, text_content TEXT NOT NULL,
        FOREIGN KEY (book_id) REFERENCES books_library(id) ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS reading_clips (
        id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT, source_label TEXT, lang_code TEXT,
        text_dir TEXT, full_text TEXT NOT NULL, current_sentence INTEGER DEFAULT 0,
        is_archived INTEGER DEFAULT 0, created_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS health_routines (
        id INTEGER PRIMARY KEY AUTOINCREMENT, slug TEXT UNIQUE, title_json TEXT, category TEXT,
        duration_sec INTEGER, steps_json TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS health_logs (
        id INTEGER PRIMARY KEY AUTOINCREMENT, log_type TEXT NOT NULL, numeric_value REAL, unit TEXT,
        note TEXT, routine_id INTEGER, logged_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS session_checkpoints (
        checkpoint_id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT NOT NULL, step_index INTEGER DEFAULT 0,
        active_goal TEXT, completed_steps_json TEXT, pending_action TEXT, ui_state_json TEXT,
        token_budget_used INTEGER DEFAULT 0, created_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS system_telemetry (
        id INTEGER PRIMARY KEY AUTOINCREMENT, cpu_temp_c REAL, ram_used_mb REAL, ram_free_mb REAL,
        disk_free_mb REAL, battery_pct REAL, is_charging INTEGER, recorded_at TEXT NOT NULL
      )
    ''');

    // --- App-specific tables (schema v2) -----------------------------------
    await _createV2AppTables(db);
  }

  static Future<void> _createV2AppTables(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS app_settings (
        key TEXT PRIMARY KEY, value TEXT NOT NULL, updated_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS installed_packs (
        pack_id TEXT PRIMARY KEY, version TEXT NOT NULL, channel TEXT NOT NULL,
        installed_at TEXT NOT NULL, size_bytes INTEGER NOT NULL DEFAULT 0, manifest_json TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS download_tasks (
        id TEXT PRIMARY KEY, pack_id TEXT, url TEXT, temp_path TEXT,
        downloaded_bytes INTEGER NOT NULL DEFAULT 0, total_bytes INTEGER NOT NULL DEFAULT 0,
        status TEXT NOT NULL, updated_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS scribe_notes (
        id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, content TEXT NOT NULL,
        lang_code TEXT NOT NULL DEFAULT 'en', created_at TEXT NOT NULL, updated_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS emergency_card (
        id INTEGER PRIMARY KEY CHECK (id = 1), blood_group TEXT, allergies TEXT,
        medications TEXT, conditions TEXT, emergency_contact_name TEXT,
        emergency_contact_phone TEXT, emergency_goal TEXT, updated_at TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS update_state (
        key TEXT PRIMARY KEY, value TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS runtime_events (
        id INTEGER PRIMARY KEY AUTOINCREMENT, event_type TEXT NOT NULL, detail TEXT,
        created_at TEXT NOT NULL
      )
    ''');
  }

  /// Migration 1 -> 2: add app-specific tables without touching user data.
  static Future<void> _migrateV1ToV2(DatabaseExecutor db) async {
    await _createV2AppTables(db);
  }

  /// Fresh-create path for schema v3: the complete v2 schema plus the v3
  /// additions, so a fresh database and a migrated one are identical.
  static Future<void> _createV3Schema(DatabaseExecutor db) async {
    await _createV2Schema(db);
    await _createV3Additions(db);
  }

  /// Schema v3 additions: the `kids_progress` and `scribe_pins` tables plus
  /// all v3 indices. Every statement is IF NOT EXISTS, so this is safe to
  /// run on both the fresh-create path and the v2 -> v3 migration.
  static Future<void> _createV3Additions(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS kids_progress (
        kid_profile_id INTEGER NOT NULL,
        activity_type TEXT NOT NULL,
        item_key TEXT NOT NULL,
        stars INTEGER NOT NULL DEFAULT 0,
        attempts INTEGER NOT NULL DEFAULT 0,
        last_practice_at TEXT,
        PRIMARY KEY (kid_profile_id, activity_type, item_key)
      )
    ''');
    // DDL mirrors `scribe_pins` in the Python reference
    // (modules/live_scribe_board.py) verbatim, plus ONE app extension:
    // `sort_order` (the Python board orders pins by `id` only; the app
    // supports manual pin reordering, which needs a persisted order).
    await db.execute('''
      CREATE TABLE IF NOT EXISTS scribe_pins (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        content TEXT NOT NULL,
        sub_content TEXT,
        text_dir TEXT NOT NULL DEFAULT 'ltr',
        sub_text_dir TEXT,
        kind TEXT NOT NULL DEFAULT 'text',
        mode TEXT NOT NULL DEFAULT 'handwriting',
        design TEXT NOT NULL DEFAULT 'quran_calligraphy',
        source TEXT NOT NULL DEFAULT '',
        display_dim INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL,
        sort_order INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await _createV3Indices(db);
  }

  static Future<void> _createV3Indices(DatabaseExecutor db) async {
    // (target table, CREATE INDEX statement) pairs. An index is only
    // created when its table exists: a v1-derived database (see
    // createV1SchemaForTest) carries only a subset of the core tables,
    // and CREATE INDEX on a missing table would abort the upgrade.
    const indices = <(String, String)>[
      (
        'flashcards',
        'CREATE INDEX IF NOT EXISTS idx_flashcards_deck_id '
            'ON flashcards(deck_id)',
      ),
      (
        'flashcards',
        'CREATE INDEX IF NOT EXISTS idx_flashcards_next_review_at '
            'ON flashcards(next_review_at)',
      ),
      (
        'book_sentences',
        'CREATE INDEX IF NOT EXISTS idx_book_sentences_book_chapter_sentence '
            'ON book_sentences(book_id, chapter_index, sentence_index)',
      ),
      (
        'health_logs',
        'CREATE INDEX IF NOT EXISTS idx_health_logs_routine_id '
            'ON health_logs(routine_id)',
      ),
      (
        'health_logs',
        'CREATE INDEX IF NOT EXISTS idx_health_logs_logged_at '
            'ON health_logs(logged_at)',
      ),
      (
        'diary_entries',
        'CREATE INDEX IF NOT EXISTS idx_diary_entries_created_at '
            'ON diary_entries(created_at DESC)',
      ),
      (
        'reading_clips',
        'CREATE INDEX IF NOT EXISTS idx_reading_clips_created_at '
            'ON reading_clips(created_at DESC)',
      ),
      (
        'scribe_pins',
        'CREATE INDEX IF NOT EXISTS idx_scribe_pins_sort_order_id '
            'ON scribe_pins(sort_order, id)',
      ),
    ];
    for (final (table, sql) in indices) {
      if (await _tableExists(db, table)) {
        await db.execute(sql);
      }
    }
  }

  static Future<bool> _tableExists(DatabaseExecutor db, String table) async {
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
      [table],
    );
    return rows.isNotEmpty;
  }

  static Future<bool> _columnExists(
    DatabaseExecutor db,
    String table,
    String column,
  ) async {
    final rows = await db.rawQuery('PRAGMA table_info($table)');
    return rows.any((row) => row['name'] == column);
  }

  /// Runs [alterSql] only when [table] exists and [column] does not —
  /// keeps column-adding migrations idempotent and tolerant of the
  /// partial historical schemas (see _createV7Additions).
  static Future<void> _addColumnIfMissing(
    DatabaseExecutor db,
    String table,
    String column,
    String alterSql,
  ) async {
    if (!await _tableExists(db, table)) return;
    if (await _columnExists(db, table, column)) return;
    await db.execute(alterSql);
  }

  /// Migration 2 -> 3: add the v3 tables and indices, then migrate the
  /// kids-progress JSON document (KV key `kids_progress_v1`, see
  /// core/services/kids_progress.dart) into the `kids_progress` table.
  ///
  /// sqflite runs onUpgrade inside a transaction, so a thrown error would
  /// abort the whole open (rollback); the steps are ordered tables ->
  /// indices -> data, and the JSON migration below never throws, so the
  /// upgrade cannot be left half-applied beyond that guarantee.
  /// All statements are idempotent: re-running this migration is a no-op.
  static Future<void> _migrateV2ToV3(DatabaseExecutor db) async {
    await _createV3Additions(db);
    await _migrateKidsProgressJson(db);
  }

  /// Copies the `kids_progress_v1` JSON document from `update_state` into
  /// the `kids_progress` table. JSON shape (see decodeKidsProgress):
  /// a map of profile-id strings to maps of `activity|itemKey` strings to
  /// entry objects with activity_type, item_key, stars, attempts and
  /// last_practice_at fields.
  ///
  /// Lossless for well-formed documents: rows are written with
  /// INSERT OR REPLACE keyed by the table's primary key, so re-running
  /// the migration changes nothing. Non-numeric profile keys and
  /// non-object entries are skipped defensively. A malformed/corrupt
  /// document must NOT abort the upgrade: it is skipped and the rest of
  /// the migration continues. The KV key is deliberately NOT deleted
  /// afterwards (rollback safety — older builds still read it).
  static Future<void> _migrateKidsProgressJson(DatabaseExecutor db) async {
    // kidsProgressKvKey in core/services/kids_progress.dart.
    const kvKey = 'kids_progress_v1';
    final rows = await db.query(
      'update_state',
      where: 'key = ?',
      whereArgs: [kvKey],
      limit: 1,
    );
    if (rows.isEmpty) return;
    final raw = rows.first['value'] as String?;
    if (raw == null || raw.isEmpty) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      // Corrupt JSON document: skip its migration, keep upgrading.
      return;
    }
    if (decoded is! Map) return;
    for (final profileEntry in decoded.entries) {
      final profileId = int.tryParse(profileEntry.key.toString());
      if (profileId == null) continue; // defensive: skip non-numeric ids
      final entries = profileEntry.value;
      if (entries is! Map) continue;
      for (final item in entries.entries) {
        final entry = item.value;
        if (entry is! Map) continue;
        var activityType = (entry['activity_type'] ?? '').toString();
        var itemKey = (entry['item_key'] ?? '').toString();
        if (activityType.isEmpty || itemKey.isEmpty) {
          // Fall back to the "<activity>|<itemKey>" map key.
          final parts = item.key.toString().split('|');
          if (parts.length == 2) {
            if (activityType.isEmpty) activityType = parts[0];
            if (itemKey.isEmpty) itemKey = parts[1];
          }
        }
        if (activityType.isEmpty || itemKey.isEmpty) continue;
        final starsRaw = entry['stars'];
        final attemptsRaw = entry['attempts'];
        final lastPractice = entry['last_practice_at'];
        await db.insert(
          'kids_progress',
          {
            'kid_profile_id': profileId,
            'activity_type': activityType,
            'item_key': itemKey,
            'stars': starsRaw is num
                ? starsRaw.toInt()
                : int.tryParse('${starsRaw ?? ''}') ?? 0,
            'attempts': attemptsRaw is num
                ? attemptsRaw.toInt()
                : int.tryParse('${attemptsRaw ?? ''}') ?? 0,
            'last_practice_at': lastPractice?.toString(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    }
  }

  /// Test helper: creates the complete v2 schema (core + app tables,
  /// WITHOUT the v3 tables/indices) so migration tests can build a
  /// genuine v2 database file.
  static Future<void> createV2SchemaForTest(DatabaseExecutor db) async {
    await _createV2Schema(db);
  }

  /// Test helper: creates the complete v3 schema (WITHOUT the v4
  /// additions) so migration tests can build a genuine v3 database file.
  static Future<void> createV3SchemaForTest(DatabaseExecutor db) async {
    await _createV3Schema(db);
  }

  /// Fresh-create path for schema v4: the complete v3 schema plus the v4
  /// additions, so a fresh database and a migrated one are identical.
  static Future<void> _createV4Schema(DatabaseExecutor db) async {
    await _createV3Schema(db);
    await _createV4Additions(db);
  }

  /// Schema v4 additions: the `chat_messages` table for the local-model
  /// chat (one ongoing conversation; "new conversation" clears the rows).
  /// IF NOT EXISTS throughout, so the fresh-create path and the v3 -> v4
  /// migration can share it.
  static Future<void> _createV4Additions(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS chat_messages (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        role TEXT NOT NULL,
        text TEXT NOT NULL,
        stopped INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_chat_messages_id
        ON chat_messages(id)
    ''');
  }

  /// Migration 3 -> 4: add the chat table. Purely additive; no existing
  /// user data is touched.
  static Future<void> _migrateV3ToV4(DatabaseExecutor db) async {
    await _createV4Additions(db);
  }

  /// Test helper: creates the complete v4 schema (WITHOUT the v5
  /// additions) so migration tests can build a genuine v4 database file.
  static Future<void> createV4SchemaForTest(DatabaseExecutor db) async {
    await _createV4Schema(db);
  }

  /// Fresh-create path for schema v5: the complete v4 schema plus the v5
  /// additions, so a fresh database and a migrated one are identical.
  static Future<void> _createV5Schema(DatabaseExecutor db) async {
    await _createV4Schema(db);
    await _createV5Additions(db);
  }

  /// Schema v5 additions: the `quran_bookmarks` table. The Python core
  /// keeps bookmarks inside the sacred content DB (its only writable
  /// table there); the app's content DBs are strictly read-only, so the
  /// table lives in the user DB instead — same columns as the Python
  /// DDL (`modules/sacred_islam.py`), with two deliberate deviations:
  /// `page_number` is nullable (the app navigates by surah/ayah, and a
  /// stored 0 would be invented data) and a (surah, ayah) index backs
  /// the per-ayah toggle lookup. IF NOT EXISTS throughout, so the
  /// fresh-create path and the v4 -> v5 migration can share it.
  static Future<void> _createV5Additions(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS quran_bookmarks (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        label TEXT NOT NULL DEFAULT 'default',
        surah_number INTEGER NOT NULL,
        ayah_number INTEGER NOT NULL,
        page_number INTEGER,
        reciter_id TEXT,
        updated_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_quran_bookmarks_surah_ayah
        ON quran_bookmarks(surah_number, ayah_number)
    ''');
  }

  /// Migration 4 -> 5: add the bookmarks table. Purely additive; no
  /// existing user data is touched.
  static Future<void> _migrateV4ToV5(DatabaseExecutor db) async {
    await _createV5Additions(db);
  }

  /// Test helper: creates the complete v5 schema (WITHOUT the v6
  /// additions) so migration tests can build a genuine v5 database file.
  static Future<void> createV5SchemaForTest(DatabaseExecutor db) async {
    await _createV5Schema(db);
  }

  /// Fresh-create path for schema v6: the complete v5 schema plus the v6
  /// additions, so a fresh database and a migrated one are identical.
  static Future<void> _createV6Schema(DatabaseExecutor db) async {
    await _createV5Schema(db);
    await _createV6Additions(db);
  }

  /// Schema v6 additions (change-set 9): the two Phase-8 core modules
  /// that still had no app storage.
  ///
  /// * `finder_items` — the QuickFinder's remembered locations (Python:
  ///   the module's own `quickfinder.db`). `item_key` is the normalized
  ///   lookup key (casefolded, article-stripped); its UNIQUE index is
  ///   what makes `remember` an upsert: one row per item.
  /// * `quick_notes` — the dictation quick notes of `quick_notes_calc`
  ///   (Python: the module's own `quick_notes.db`), strictly separate
  ///   from `diary_entries` and from the Scribe board's `scribe_notes`.
  ///   `read_count` is the core's read-aloud counter (Vorlese-Zähler).
  ///
  /// Both live in the user DB (the app's established pattern for
  /// module-owned runtime tables, cf. `quran_bookmarks` in v5) and are
  /// covered by the user-data backup like every non-excluded table.
  /// IF NOT EXISTS throughout, so the fresh-create path and the
  /// v5 -> v6 migration can share it.
  static Future<void> _createV6Additions(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS finder_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        item TEXT NOT NULL,
        place TEXT NOT NULL,
        item_key TEXT NOT NULL,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_finder_items_item_key
        ON finder_items(item_key)
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS quick_notes (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        text TEXT NOT NULL,
        lang_code TEXT NOT NULL DEFAULT 'en',
        read_count INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_quick_notes_id
        ON quick_notes(id)
    ''');
  }

  /// Migration 5 -> 6: add the finder and quick-notes tables. Purely
  /// additive; no existing user data is touched.
  static Future<void> _migrateV5ToV6(DatabaseExecutor db) async {
    await _createV6Additions(db);
  }

  /// Test helper: creates the complete v6 schema (WITHOUT the v7
  /// additions) so migration tests can build a genuine v6 database file.
  static Future<void> createV6SchemaForTest(DatabaseExecutor db) async {
    await _createV6Schema(db);
  }

  /// Fresh-create path for schema v7: the complete v6 schema plus the v7
  /// additions, so a fresh database and a migrated one are identical.
  static Future<void> _createV7Schema(DatabaseExecutor db) async {
    await _createV6Schema(db);
    await _createV7Additions(db);
  }

  /// Schema v7 additions (Phase 4, module depth):
  ///
  /// * `finder_items.lang_code` — the language tag of a remembered item
  ///   (the language its remember-utterance was spoken in; '' when the
  ///   entry predates v7 or no language could be attributed). The
  ///   QuickFinder list shows it as a tag; it never filters silently.
  /// * `reading_clips.chapter_title` — the title of the book chapter a
  ///   clip was taken from (null for pasted/free clips).
  /// * `book_chapters` — the chapter titles the importer extracts from
  ///   the document's own headings (`ImportedChapter.title`) but used to
  ///   drop, because no table carried them. One row per (book, chapter).
  /// * `flashcards.card_kind` — 'text' (default) or 'audio': an audio
  ///   card is reviewed by listening (its front is spoken, not shown).
  /// * `flashcard_daily_progress` — one row per local day counting the
  ///   reviews done that day; backs the flashcards daily goal.
  ///
  /// Like the v3 additions, every ALTER is guarded (table exists +
  /// column missing): the migration chain must stay idempotent and
  /// must tolerate the partial historical schemas the migration tests
  /// build (a v1-era database legitimately has no `reading_clips`
  /// table until the v2 core schema exists).
  static Future<void> _createV7Additions(DatabaseExecutor db) async {
    await _addColumnIfMissing(
      db,
      'finder_items',
      'lang_code',
      "ALTER TABLE finder_items ADD COLUMN lang_code TEXT NOT NULL DEFAULT ''",
    );
    await _addColumnIfMissing(
      db,
      'reading_clips',
      'chapter_title',
      'ALTER TABLE reading_clips ADD COLUMN chapter_title TEXT',
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS book_chapters (
        book_id INTEGER NOT NULL,
        chapter_index INTEGER NOT NULL,
        title TEXT NOT NULL DEFAULT '',
        PRIMARY KEY (book_id, chapter_index),
        FOREIGN KEY (book_id) REFERENCES books_library(id) ON DELETE CASCADE
      )
    ''');
    await _addColumnIfMissing(
      db,
      'flashcards',
      'card_kind',
      "ALTER TABLE flashcards ADD COLUMN card_kind TEXT NOT NULL DEFAULT 'text'",
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS flashcard_daily_progress (
        day TEXT PRIMARY KEY,
        reviewed INTEGER NOT NULL DEFAULT 0
      )
    ''');
  }

  /// Migration 6 -> 7: Phase-4 additions. Purely additive; no existing
  /// user data is touched.
  static Future<void> _migrateV6ToV7(DatabaseExecutor db) async {
    await _createV7Additions(db);
  }

  /// Test helper: creates the v1 baseline schema (core tables only).
  static Future<void> createV1SchemaForTest(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS system_meta (
        key TEXT PRIMARY KEY, value TEXT, updated_at TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS user_profile (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        display_name TEXT, primary_lang TEXT DEFAULT 'en', secondary_lang TEXT,
        timezone TEXT, unit_system TEXT DEFAULT 'metric', time_format TEXT DEFAULT '24h',
        pin_hash TEXT, privacy_locked INTEGER DEFAULT 0, religion_mode TEXT DEFAULT 'none',
        morning_hour INTEGER DEFAULT 7, evening_hour INTEGER DEFAULT 21,
        created_at TEXT, updated_at TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS diary_entries (
        id INTEGER PRIMARY KEY AUTOINCREMENT, lang_code TEXT DEFAULT 'en', text_dir TEXT DEFAULT 'ltr',
        content TEXT NOT NULL, summary TEXT, mood_score INTEGER, tags_json TEXT,
        source_type TEXT DEFAULT 'text', audio_duration_sec REAL, created_at TEXT NOT NULL
      )
    ''');
  }

  Future<void> checkpoint() async {
    try {
      await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    } catch (_) {
      // Non-WAL databases simply ignore this.
    }
  }

  Future<void> close() async {
    await checkpoint();
    await db.close();
  }

  // --- settings ------------------------------------------------------------
  Future<Map<String, String>> loadSettings() async {
    final rows = await db.query('app_settings');
    return {
      for (final row in rows) row['key'] as String: row['value'] as String,
    };
  }

  /// Replaces the whole persisted settings map. Keys that are absent from
  /// [values] (for example a cleared `active_model_id`) are deleted so that
  /// nullable settings really round-trip as `null`.
  Future<void> saveSettings(Map<String, String> values) async {
    final now = DateTime.now().toUtc().toIso8601String();
    await db.transaction((txn) async {
      final batch = txn.batch();
      if (values.isEmpty) {
        batch.delete('app_settings');
      } else {
        final placeholders = List.filled(values.length, '?').join(', ');
        batch.delete(
          'app_settings',
          where: 'key NOT IN ($placeholders)',
          whereArgs: values.keys.toList(),
        );
      }
      values.forEach((key, value) {
        batch.insert(
          'app_settings',
          {'key': key, 'value': value, 'updated_at': now},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      });
      await batch.commit(noResult: true);
    });
  }

  // --- installed packs -----------------------------------------------------
  Future<List<Map<String, Object?>>> listInstalledPacks() =>
      db.query('installed_packs', orderBy: 'pack_id');

  Future<Map<String, Object?>?> getInstalledPack(String packId) async {
    final rows = await db.query(
      'installed_packs',
      where: 'pack_id = ?',
      whereArgs: [packId],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  Future<void> upsertInstalledPack({
    required String packId,
    required String version,
    required String channel,
    required int sizeBytes,
    String? manifestJson,
  }) async {
    await db.insert(
      'installed_packs',
      {
        'pack_id': packId,
        'version': version,
        'channel': channel,
        'installed_at': DateTime.now().toUtc().toIso8601String(),
        'size_bytes': sizeBytes,
        'manifest_json': manifestJson,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> deleteInstalledPack(String packId) async {
    await db.delete('installed_packs', where: 'pack_id = ?', whereArgs: [packId]);
  }

  // --- download tasks ------------------------------------------------------
  Future<void> upsertDownloadTask({
    required String id,
    String? packId,
    String? url,
    String? tempPath,
    required int downloadedBytes,
    required int totalBytes,
    required String status,
  }) async {
    await db.insert(
      'download_tasks',
      {
        'id': id,
        'pack_id': packId,
        'url': url,
        'temp_path': tempPath,
        'downloaded_bytes': downloadedBytes,
        'total_bytes': totalBytes,
        'status': status,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<Map<String, Object?>>> listDownloadTasks() =>
      db.query('download_tasks', orderBy: 'updated_at DESC');

  Future<void> deleteDownloadTask(String id) async {
    await db.delete('download_tasks', where: 'id = ?', whereArgs: [id]);
  }

  // --- update state --------------------------------------------------------
  Future<String?> getUpdateState(String key) async {
    final rows = await db.query(
      'update_state',
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }

  Future<void> setUpdateState(String key, String value) async {
    await db.insert(
      'update_state',
      {'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  // --- session checkpoints -------------------------------------------------
  Future<void> saveCheckpoint({
    required String sessionId,
    int stepIndex = 0,
    String? activeGoal,
    String? pendingAction,
    String? uiStateJson,
  }) async {
    await db.insert('session_checkpoints', {
      'session_id': sessionId,
      'step_index': stepIndex,
      'active_goal': activeGoal,
      'pending_action': pendingAction,
      'ui_state_json': uiStateJson,
      'created_at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  Future<Map<String, Object?>?> latestCheckpoint() async {
    final rows = await db.query(
      'session_checkpoints',
      orderBy: 'checkpoint_id DESC',
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  // --- scribe notes --------------------------------------------------------
  Future<List<Map<String, Object?>>> listScribeNotes() =>
      db.query('scribe_notes', orderBy: 'updated_at DESC');

  Future<int> addScribeNote({
    required String title,
    required String content,
    required String langCode,
  }) async {
    final now = DateTime.now().toUtc().toIso8601String();
    return db.insert('scribe_notes', {
      'title': title,
      'content': content,
      'lang_code': langCode,
      'created_at': now,
      'updated_at': now,
    });
  }

  Future<void> deleteScribeNote(int id) async {
    await db.delete('scribe_notes', where: 'id = ?', whereArgs: [id]);
  }

  // --- emergency card ------------------------------------------------------
  Future<Map<String, Object?>?> getEmergencyCard() async {
    final rows = await db.query('emergency_card', where: 'id = 1', limit: 1);
    return rows.isEmpty ? null : rows.first;
  }

  Future<void> saveEmergencyCard(Map<String, Object?> card) async {
    await db.insert(
      'emergency_card',
      {
        'id': 1,
        'blood_group': card['blood_group'],
        'allergies': card['allergies'],
        'medications': card['medications'],
        'conditions': card['conditions'],
        'emergency_contact_name': card['emergency_contact_name'],
        'emergency_contact_phone': card['emergency_contact_phone'],
        'emergency_goal': card['emergency_goal'],
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  // --- briefing data -------------------------------------------------------
  Future<List<Map<String, Object?>>> listUpcomingEvents({int limit = 10}) =>
      db.query(
        'calendar_events',
        where: 'is_active = 1',
        orderBy: 'start_at ASC',
        limit: limit,
      );

  Future<int> addCalendarEvent({
    required String title,
    required DateTime startAt,
    String? description,
    int? reminderMinutes,
  }) {
    return db.insert('calendar_events', {
      'title': title,
      'description': description,
      'start_at': startAt.toUtc().toIso8601String(),
      'reminder_minutes': reminderMinutes,
      'is_active': 1,
      'created_at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  /// Rewrites an existing calendar event (the briefing editor's edit
  /// path — until the final screen audit events could only be created,
  /// never corrected). Returns false for an unknown id.
  Future<bool> updateCalendarEvent({
    required int id,
    required String title,
    required DateTime startAt,
    String? description,
    int? reminderMinutes,
  }) async {
    final changed = await db.update(
      'calendar_events',
      {
        'title': title,
        'description': description,
        'start_at': startAt.toUtc().toIso8601String(),
        'reminder_minutes': reminderMinutes,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    return changed > 0;
  }

  /// Deletes a calendar event outright (hard delete, like diary
  /// entries and reader clips). Returns false for an unknown id.
  Future<bool> deleteCalendarEvent(int id) async {
    final deleted = await db.delete(
      'calendar_events',
      where: 'id = ?',
      whereArgs: [id],
    );
    return deleted > 0;
  }

  Future<List<Map<String, Object?>>> listOpenTasks({int limit = 20}) =>
      db.query(
        'lists_items',
        where: 'is_done = 0',
        orderBy: 'priority DESC, created_at DESC',
        limit: limit,
      );

  /// The exact number of open (not-done) list items — the briefing's
  /// task line must state the real count, not the length of a
  /// display-limited list.
  Future<int> countOpenTasks() async {
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM lists_items WHERE is_done = 0',
    );
    return (rows.first['c'] as num).toInt();
  }

  Future<int> addTask({
    required String title,
    String listType = 'todo',
    String? quantity,
    String langCode = 'en',
    String? category,
  }) {
    final now = DateTime.now().toUtc().toIso8601String();
    return db.insert('lists_items', {
      'list_type': listType,
      'title': title,
      'quantity': ?quantity,
      'is_done': 0,
      'priority': 0,
      'lang_code': langCode,
      'category': ?category,
      'created_at': now,
      'updated_at': now,
    });
  }

  /// Open (not-done) shopping-list rows, oldest first — the merge base
  /// for the recipe → shopping list transfer (change-set 7).
  Future<List<Map<String, Object?>>> listOpenShoppingItems() => db.query(
        'lists_items',
        where: "list_type = 'shopping' AND is_done = 0",
        orderBy: 'id ASC',
      );

  /// Rewrites the quantity text of one list row (used when a recipe
  /// transfer merges into an existing shopping item: the amounts are
  /// summed into the row, never silently overwritten by the new value).
  Future<void> updateListItemQuantity(int id, String? quantity) async {
    await db.update(
      'lists_items',
      {
        'quantity': quantity,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> setTaskDone(int id, bool done) async {
    await db.update(
      'lists_items',
      {
        'is_done': done ? 1 : 0,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// Every list item (open and done) for the dedicated lists view,
  /// optionally restricted to one [listType] ('todo' / 'shopping').
  /// Open items first, newest first within a group — and unlike
  /// [listOpenTasks] the rows keep their `quantity` and `list_type`,
  /// because the view must show the amounts the voice assistant and
  /// the recipe transfer wrote into them.
  Future<List<Map<String, Object?>>> listListItems({String? listType}) =>
      db.query(
        'lists_items',
        where: listType == null ? null : 'list_type = ?',
        whereArgs: listType == null ? null : [listType],
        orderBy: 'is_done ASC, list_type ASC, created_at DESC',
      );

  /// Rewrites a list item's title, quantity text and supermarket
  /// category (the lists view's edit path; Phase 4 — [category] is one
  /// of the `shoppingCategoryKeys` or null for uncategorized, and is
  /// always rewritten by this path). Returns false for an unknown id.
  Future<bool> updateListItem({
    required int id,
    required String title,
    String? quantity,
    String? category,
  }) async {
    final changed = await db.update(
      'lists_items',
      {
        'title': title,
        'quantity': quantity,
        'category': category,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    return changed > 0;
  }

  /// Deletes one list item. Returns false for an unknown id.
  Future<bool> deleteListItem(int id) async {
    final deleted = await db.delete(
      'lists_items',
      where: 'id = ?',
      whereArgs: [id],
    );
    return deleted > 0;
  }

  // --- chat messages -----------------------------------------------------
  /// The single ongoing local-model conversation, oldest first.
  Future<List<Map<String, Object?>>> listChatMessages() =>
      db.query('chat_messages', orderBy: 'id ASC');

  Future<int> addChatMessage({
    required String role,
    required String text,
    bool stopped = false,
  }) {
    return db.insert('chat_messages', {
      'role': role,
      'text': text,
      'stopped': stopped ? 1 : 0,
      'created_at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  /// "New conversation": removes every chat message.
  Future<void> clearChatMessages() async {
    await db.delete('chat_messages');
  }

  // --- quran bookmarks -----------------------------------------------------
  /// All bookmarks under [label], ordered by surah then ayah — the
  /// Mushaf's bookmark list. Rows are the raw table shape
  /// (surah_number / ayah_number / page_number / updated_at).
  Future<List<Map<String, Object?>>> listQuranBookmarks({
    String label = 'default',
  }) =>
      db.query(
        'quran_bookmarks',
        where: 'label = ?',
        whereArgs: [label],
        orderBy: 'surah_number ASC, ayah_number ASC',
      );

  /// Adds the bookmark for (surah, ayah) under [label]; re-adding an
  /// existing bookmark just refreshes its row (one row per ayah).
  Future<void> addQuranBookmark({
    required int surahNumber,
    required int ayahNumber,
    int? pageNumber,
    String label = 'default',
  }) async {
    await db.transaction((txn) async {
      await txn.delete(
        'quran_bookmarks',
        where: 'label = ? AND surah_number = ? AND ayah_number = ?',
        whereArgs: [label, surahNumber, ayahNumber],
      );
      await txn.insert('quran_bookmarks', {
        'label': label,
        'surah_number': surahNumber,
        'ayah_number': ayahNumber,
        'page_number': pageNumber,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      });
    });
  }

  Future<void> removeQuranBookmark({
    required int surahNumber,
    required int ayahNumber,
    String label = 'default',
  }) async {
    await db.delete(
      'quran_bookmarks',
      where: 'label = ? AND surah_number = ? AND ayah_number = ?',
      whereArgs: [label, surahNumber, ayahNumber],
    );
  }

  // --- runtime events ------------------------------------------------------
  Future<void> recordRuntimeEvent(String eventType, [String? detail]) async {
    await db.insert('runtime_events', {
      'event_type': eventType,
      'detail': detail,
      'created_at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  Future<List<Map<String, Object?>>> listRuntimeEvents({int limit = 50}) =>
      db.query('runtime_events', orderBy: 'id DESC', limit: limit);
}

/// SettingsStore backed by the writable user DB.
class DbSettingsStore implements SettingsStore {
  DbSettingsStore(this._db);

  final AppDatabase _db;

  @override
  Future<Map<String, String>> loadAll() => _db.loadSettings();

  @override
  Future<void> putAll(Map<String, String> values) => _db.saveSettings(values);
}
