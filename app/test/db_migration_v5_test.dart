import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/app_database.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Schema v5 coverage (change-set 6): the `quran_bookmarks` table —
/// the Python core's bookmark table, mirrored into the user DB because
/// the app's content DBs are read-only — is created fresh, added by
/// the v4 -> v5 migration without touching existing data, and the
/// bookmark accessors round-trip. `page_number` is nullable here (the
/// app navigates by surah/ayah; a stored 0 would be invented data).
void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_db_v5_');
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

  test('fresh open creates quran_bookmarks with the v5 columns and index',
      () async {
    final db = await AppDatabase.open(
      path: p.join(temp.path, 'liveflow.db'),
      factory: factory,
    );
    expect(AppDatabase.schemaVersion, 5);
    expect(await db.db.getVersion(), 5);

    final bookmarks = await tableInfo(db.db, 'quran_bookmarks');
    expect(
      bookmarks.keys,
      containsAll([
        'id',
        'label',
        'surah_number',
        'ayah_number',
        'page_number',
        'reciter_id',
        'updated_at',
      ]),
    );
    expect(bookmarks['id']!['pk'], 1);
    expect(bookmarks['label']!['notnull'], 1);
    expect(bookmarks['label']!['dflt_value'], "'default'");
    expect(bookmarks['surah_number']!['notnull'], 1);
    expect(bookmarks['ayah_number']!['notnull'], 1);
    // Deliberate deviation from the Python DDL: nullable page number.
    expect(bookmarks['page_number']!['notnull'], 0);
    expect(bookmarks['updated_at']!['notnull'], 1);

    final indices = await db.db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'index'",
    );
    expect(
      indices.map((row) => row['name']),
      contains('idx_quran_bookmarks_surah_ayah'),
    );
    await db.close();
  });

  test('v4 -> v5 adds quran_bookmarks and keeps existing data', () async {
    final path = p.join(temp.path, 'v4.db');
    final v4 = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 4,
        singleInstance: false,
        onCreate: (db, version) async {
          await AppDatabase.createV4SchemaForTest(db);
          await db.insert('diary_entries', {
            'content': 'V4 Tagebuch',
            'created_at': '2026-01-01T00:00:00Z',
          });
        },
      ),
    );
    await v4.close();

    final db = await AppDatabase.open(path: path, factory: factory);
    expect(await db.db.getVersion(), 5);

    // Pre-existing data is intact.
    final diary = await db.db.query('diary_entries');
    expect(diary.single['content'], 'V4 Tagebuch');

    // The new table exists and starts empty.
    expect(await db.listQuranBookmarks(), isEmpty);
    final bookmarks = await tableInfo(db.db, 'quran_bookmarks');
    expect(bookmarks.keys, containsAll(['surah_number', 'ayah_number']));
    await db.close();
  });

  test('bookmark accessors add, order, dedupe and remove', () async {
    final db = await AppDatabase.open(
      path: p.join(temp.path, 'liveflow.db'),
      factory: factory,
    );
    await db.addQuranBookmark(surahNumber: 2, ayahNumber: 255, pageNumber: 42);
    await db.addQuranBookmark(surahNumber: 1, ayahNumber: 1);
    await db.addQuranBookmark(surahNumber: 2, ayahNumber: 30);
    // Re-adding the same ayah refreshes instead of duplicating.
    await db.addQuranBookmark(surahNumber: 2, ayahNumber: 255, pageNumber: 42);

    var rows = await db.listQuranBookmarks();
    expect(rows, hasLength(3));
    // Ordered by surah, then ayah.
    expect(rows.map((r) => '${r['surah_number']}:${r['ayah_number']}'), [
      '1:1',
      '2:30',
      '2:255',
    ]);
    expect(rows[2]['page_number'], 42);
    expect(rows[0]['page_number'], isNull);
    expect(rows[0]['label'], 'default');
    expect(DateTime.tryParse(rows[0]['updated_at'] as String), isNotNull);

    // Labels are separate lists.
    expect(await db.listQuranBookmarks(label: 'other'), isEmpty);
    await db.addQuranBookmark(surahNumber: 3, ayahNumber: 1, label: 'other');
    expect(await db.listQuranBookmarks(label: 'other'), hasLength(1));
    expect(await db.listQuranBookmarks(), hasLength(3));

    await db.removeQuranBookmark(surahNumber: 2, ayahNumber: 255);
    rows = await db.listQuranBookmarks();
    expect(rows.map((r) => '${r['surah_number']}:${r['ayah_number']}'), [
      '1:1',
      '2:30',
    ]);
    await db.close();
  });
}
