import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/app_database.dart';
import 'package:liveflow/core/services/kids_progress.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_db_v3_');
  });

  tearDown(() async {
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {
      // A failed test may leave the database open; never mask the real error.
    }
  });

  const expectedIndices = [
    'idx_flashcards_deck_id',
    'idx_flashcards_next_review_at',
    'idx_book_sentences_book_chapter_sentence',
    'idx_health_logs_routine_id',
    'idx_health_logs_logged_at',
    'idx_diary_entries_created_at',
    'idx_reading_clips_created_at',
    'idx_scribe_pins_sort_order_id',
  ];

  Future<Set<String>> indexNames(Database db) async {
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'index'",
    );
    return rows.map((row) => row['name'] as String).toSet();
  }

  Future<Map<String, Map<String, Object?>>> tableInfo(
    Database db,
    String table,
  ) async {
    final rows = await db.rawQuery('PRAGMA table_info($table)');
    return {for (final row in rows) row['name'] as String: row};
  }

  /// Builds a genuine v2 database file at [path] using the v2 test schema,
  /// then runs [seed] against it before closing.
  Future<void> buildV2File(
    String path, {
    Future<void> Function(Database db)? seed,
  }) async {
    final v2 = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 2,
        singleInstance: false,
        onCreate: (db, version) async {
          await AppDatabase.createV2SchemaForTest(db);
          if (seed != null) await seed(db);
        },
      ),
    );
    await v2.close();
  }

  test('fresh open creates the current schema with the v3 tables, columns and indices',
      () async {
    final db = await AppDatabase.open(
      path: p.join(temp.path, 'liveflow.db'),
      factory: factory,
    );
    expect(AppDatabase.schemaVersion, 6);
    expect(await db.db.getVersion(), 6);

    final kids = await tableInfo(db.db, 'kids_progress');
    expect(
      kids.keys,
      containsAll([
        'kid_profile_id',
        'activity_type',
        'item_key',
        'stars',
        'attempts',
        'last_practice_at',
      ]),
    );
    // Composite primary key in declaration order.
    expect(kids['kid_profile_id']!['pk'], 1);
    expect(kids['activity_type']!['pk'], 2);
    expect(kids['item_key']!['pk'], 3);
    expect(kids['stars']!['notnull'], 1);
    expect(kids['stars']!['dflt_value'], '0');
    expect(kids['attempts']!['notnull'], 1);
    expect(kids['attempts']!['dflt_value'], '0');
    expect(kids['last_practice_at']!['notnull'], 0);

    final pins = await tableInfo(db.db, 'scribe_pins');
    expect(
      pins.keys,
      containsAll([
        'id',
        'content',
        'sub_content',
        'text_dir',
        'sub_text_dir',
        'kind',
        'mode',
        'design',
        'source',
        'display_dim',
        'created_at',
        'sort_order', // app extension column (pin reordering)
      ]),
    );
    expect(pins['text_dir']!['dflt_value'], "'ltr'");
    expect(pins['kind']!['dflt_value'], "'text'");
    expect(pins['mode']!['dflt_value'], "'handwriting'");
    expect(pins['design']!['dflt_value'], "'quran_calligraphy'");
    expect(pins['source']!['dflt_value'], "''");
    expect(pins['display_dim']!['dflt_value'], '0');
    expect(pins['sort_order']!['dflt_value'], '0');
    expect(pins['content']!['notnull'], 1);
    expect(pins['created_at']!['notnull'], 1);

    expect(await indexNames(db.db), containsAll(expectedIndices));

    // Seed still records the current schema version.
    final meta = await db.db.query(
      'system_meta',
      where: 'key = ?',
      whereArgs: ['schema_version'],
    );
    expect(meta.single['value'], '6');
    await db.close();
  });

  test(
      'v2 -> v3 keeps existing data and migrates the kids_progress JSON '
      'document losslessly', () async {
    final path = p.join(temp.path, 'v2.db');
    final kidsJson = jsonEncode({
      '1': {
        'vocab_picture|apple': {
          'activity_type': 'vocab_picture',
          'item_key': 'apple',
          'stars': 2,
          'attempts': 3,
          'last_practice_at': '2026-01-02T03:04:05Z',
        },
        'quiz_picture|cat': {
          'activity_type': 'quiz_picture',
          'item_key': 'cat',
          'stars': 3,
          'attempts': 1,
          'last_practice_at': null,
        },
      },
      '2': {
        'alphabet_trace|a': {
          'activity_type': 'alphabet_trace',
          'item_key': 'a',
          'stars': 1,
          'attempts': 5,
          'last_practice_at': '2026-02-03T04:05:06Z',
        },
      },
      // Defensive case: non-numeric profile keys are skipped.
      'not-a-number': {
        'syllable|ba': {
          'activity_type': 'syllable',
          'item_key': 'ba',
          'stars': 3,
          'attempts': 9,
          'last_practice_at': '2026-03-04T05:06:07Z',
        },
      },
    });
    await buildV2File(
      path,
      seed: (db) async {
        await db.insert('diary_entries', {
          'content': 'V2 Tagebuch',
          'created_at': '2026-01-01T00:00:00Z',
        });
        await db.insert('scribe_notes', {
          'title': 'V2 Notiz',
          'content': 'V2 Inhalt',
          'lang_code': 'de',
          'created_at': '2026-01-01T00:00:00Z',
          'updated_at': '2026-01-01T00:00:00Z',
        });
        await db.insert('update_state', {
          'key': kidsProgressKvKey,
          'value': kidsJson,
        });
      },
    );

    final db = await AppDatabase.open(path: path, factory: factory);
    expect(await db.db.getVersion(), 6);

    // Pre-existing data is intact.
    final diary = await db.db.query('diary_entries');
    expect(diary.single['content'], 'V2 Tagebuch');
    final notes = await db.listScribeNotes();
    expect(notes.single['title'], 'V2 Notiz');

    // Kids progress rows exactly match the JSON document.
    final rows = await db.db.query(
      'kids_progress',
      orderBy: 'kid_profile_id, activity_type, item_key',
    );
    expect(rows, [
      {
        'kid_profile_id': 1,
        'activity_type': 'quiz_picture',
        'item_key': 'cat',
        'stars': 3,
        'attempts': 1,
        'last_practice_at': null,
      },
      {
        'kid_profile_id': 1,
        'activity_type': 'vocab_picture',
        'item_key': 'apple',
        'stars': 2,
        'attempts': 3,
        'last_practice_at': '2026-01-02T03:04:05Z',
      },
      {
        'kid_profile_id': 2,
        'activity_type': 'alphabet_trace',
        'item_key': 'a',
        'stars': 1,
        'attempts': 5,
        'last_practice_at': '2026-02-03T04:05:06Z',
      },
    ]);

    // The KV document is NOT deleted (rollback safety).
    expect(await db.getUpdateState(kidsProgressKvKey), kidsJson);

    expect(await indexNames(db.db), containsAll(expectedIndices));
    await db.close();
  });

  test('v1 file upgrades through the chain to v3', () async {
    final path = p.join(temp.path, 'v1.db');
    final v1 = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
        singleInstance: false,
        onCreate: (db, version) async {
          await AppDatabase.createV1SchemaForTest(db);
          await db.insert('diary_entries', {
            'content': 'V1 Eintrag',
            'created_at': '2026-01-01T00:00:00Z',
          });
        },
      ),
    );
    await v1.close();

    final db = await AppDatabase.open(path: path, factory: factory);
    expect(await db.db.getVersion(), 6);
    final tables = await db.db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table'",
    );
    final names = tables.map((row) => row['name'] as String).toSet();
    expect(
      names,
      containsAll([
        'kids_progress',
        'scribe_pins',
        // v2 app tables from the 1 -> 2 step
        'app_settings',
        'update_state',
      ]),
    );
    final diary = await db.db.query('diary_entries');
    expect(diary.single['content'], 'V1 Eintrag');
    expect(await db.db.query('kids_progress'), isEmpty);
    await db.close();
  });

  test('v2 -> v3 migration is idempotent when run twice', () async {
    final path = p.join(temp.path, 'v2-twice.db');
    final kidsJson = jsonEncode({
      '7': {
        'syllable|ba': {
          'activity_type': 'syllable',
          'item_key': 'ba',
          'stars': 2,
          'attempts': 4,
          'last_practice_at': '2026-04-05T06:07:08Z',
        },
      },
    });
    await buildV2File(
      path,
      seed: (db) async {
        await db.insert('update_state', {
          'key': kidsProgressKvKey,
          'value': kidsJson,
        });
      },
    );

    final first = await AppDatabase.open(path: path, factory: factory);
    final firstRows = await first.db.query('kids_progress');
    expect(firstRows, hasLength(1));
    await first.close();

    // Simulate a second upgrade run: rewind the file's user_version to 2
    // (raw open without version options runs no upgrade logic) and open
    // through AppDatabase again, which re-runs the v2 -> v3 step.
    final raw = await factory.openDatabase(path);
    await raw.execute('PRAGMA user_version = 2');
    await raw.close();

    final second = await AppDatabase.open(path: path, factory: factory);
    expect(await second.db.getVersion(), 6);
    final secondRows = await second.db.query('kids_progress');
    expect(secondRows, firstRows);
    expect(await second.getUpdateState(kidsProgressKvKey), kidsJson);
    await second.close();
  });

  test('corrupt kids_progress JSON does not abort the v2 -> v3 upgrade',
      () async {
    final path = p.join(temp.path, 'v2-corrupt.db');
    await buildV2File(
      path,
      seed: (db) async {
        await db.insert('update_state', {
          'key': kidsProgressKvKey,
          'value': '{{{',
        });
        await db.insert('diary_entries', {
          'content': 'Bleibt erhalten',
          'created_at': '2026-01-01T00:00:00Z',
        });
      },
    );

    final db = await AppDatabase.open(path: path, factory: factory);
    expect(await db.db.getVersion(), 6);
    expect(await db.db.query('kids_progress'), isEmpty);
    final diary = await db.db.query('diary_entries');
    expect(diary.single['content'], 'Bleibt erhalten');
    // The corrupt KV document is left untouched.
    expect(await db.getUpdateState(kidsProgressKvKey), '{{{');
    await db.close();
  });

  test('absent kids_progress JSON upgrades cleanly', () async {
    final path = p.join(temp.path, 'v2-empty.db');
    await buildV2File(path);

    final db = await AppDatabase.open(path: path, factory: factory);
    expect(await db.db.getVersion(), 6);
    expect(await db.db.query('kids_progress'), isEmpty);
    expect(await db.db.query('scribe_pins'), isEmpty);
    expect(await indexNames(db.db), containsAll(expectedIndices));
    await db.close();
  });
}
