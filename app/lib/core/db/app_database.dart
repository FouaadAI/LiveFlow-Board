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

  static const int schemaVersion = 2;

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
          await _createV2Schema(db);
          await _seed(db);
        },
        onUpgrade: (db, oldVersion, newVersion) async {
          if (oldVersion < 2) {
            await _migrateV1ToV2(db);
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
  }) {
    return db.insert('calendar_events', {
      'title': title,
      'description': description,
      'start_at': startAt.toUtc().toIso8601String(),
      'is_active': 1,
      'created_at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  Future<List<Map<String, Object?>>> listOpenTasks({int limit = 20}) =>
      db.query(
        'lists_items',
        where: 'is_done = 0',
        orderBy: 'priority DESC, created_at DESC',
        limit: limit,
      );

  Future<int> addTask({required String title, String listType = 'todo'}) {
    final now = DateTime.now().toUtc().toIso8601String();
    return db.insert('lists_items', {
      'list_type': listType,
      'title': title,
      'is_done': 0,
      'priority': 0,
      'lang_code': 'en',
      'created_at': now,
      'updated_at': now,
    });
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
