import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/app_database.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Schema v6 coverage (change-set 9): the two Phase-8 module tables —
/// `finder_items` (quick_finder) and `quick_notes` (quick_notes_calc) —
/// are created fresh, added by the v5 -> v6 migration without touching
/// existing data, and the finder upsert key is enforced by the UNIQUE
/// index on `item_key`.
void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_db_v6_');
  });

  tearDown(() async {
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {
      // A failed test may leave the database open; never mask the real error.
    }
  });

  Future<Map<String, Map<String, Object?>>> tableInfo(
    Database db,
    String table,
  ) async {
    final rows = await db.rawQuery('PRAGMA table_info($table)');
    return {for (final row in rows) row['name'] as String: row};
  }

  test('fresh open creates the v6 tables with columns and indices', () async {
    final db = await AppDatabase.open(
      path: p.join(temp.path, 'liveflow.db'),
      factory: factory,
    );
    expect(AppDatabase.schemaVersion, 7);
    expect(await db.db.getVersion(), 7);

    final finder = await tableInfo(db.db, 'finder_items');
    expect(
      finder.keys,
      containsAll(
        ['id', 'item', 'place', 'item_key', 'created_at', 'updated_at'],
      ),
    );
    expect(finder['id']!['pk'], 1);
    expect(finder['item']!['notnull'], 1);
    expect(finder['place']!['notnull'], 1);
    expect(finder['item_key']!['notnull'], 1);

    final notes = await tableInfo(db.db, 'quick_notes');
    expect(
      notes.keys,
      containsAll([
        'id',
        'text',
        'lang_code',
        'read_count',
        'created_at',
        'updated_at',
      ]),
    );
    expect(notes['text']!['notnull'], 1);
    expect(notes['lang_code']!['dflt_value'], "'en'");
    expect(notes['read_count']!['notnull'], 1);
    expect(notes['read_count']!['dflt_value'], '0');

    final indices = await db.db.rawQuery(
      "SELECT name, sql FROM sqlite_master WHERE type = 'index'",
    );
    final byName = {for (final row in indices) row['name'] as String: row};
    expect(byName.keys, contains('idx_finder_items_item_key'));
    expect(
      (byName['idx_finder_items_item_key']!['sql'] as String).toUpperCase(),
      contains('UNIQUE'),
    );
    expect(byName.keys, contains('idx_quick_notes_id'));
    await db.close();
  });

  test('v5 -> v6 adds both tables and keeps existing data', () async {
    final path = p.join(temp.path, 'v5.db');
    final v5 = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 5,
        singleInstance: false,
        onCreate: (db, version) async {
          await AppDatabase.createV5SchemaForTest(db);
          await db.insert('diary_entries', {
            'content': 'V5 Tagebuch',
            'created_at': '2026-01-01T00:00:00Z',
          });
          await db.insert('quran_bookmarks', {
            'surah_number': 2,
            'ayah_number': 255,
            'updated_at': '2026-01-01T00:00:00Z',
          });
        },
      ),
    );
    await v5.close();

    final db = await AppDatabase.open(path: path, factory: factory);
    expect(await db.db.getVersion(), 7);

    // Pre-existing data is intact.
    final diary = await db.db.query('diary_entries');
    expect(diary.single['content'], 'V5 Tagebuch');
    expect(await db.listQuranBookmarks(), hasLength(1));

    // The new tables exist and start empty.
    expect(await db.db.query('finder_items'), isEmpty);
    expect(await db.db.query('quick_notes'), isEmpty);
    await db.close();
  });
}
