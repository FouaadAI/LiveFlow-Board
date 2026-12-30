import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/app_database.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Schema v7 coverage (Phase 4, module depth): the additive changes —
/// `finder_items.lang_code`, `reading_clips.chapter_title`, the
/// `book_chapters` table, `flashcards.card_kind` and the
/// `flashcard_daily_progress` table — are created fresh and added by
/// the v6 -> v7 migration without touching existing data.
void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_db_v7_');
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

  test('fresh open creates the v7 additions', () async {
    final db = await AppDatabase.open(
      path: p.join(temp.path, 'liveflow.db'),
      factory: factory,
    );
    expect(AppDatabase.schemaVersion, 7);
    expect(await db.db.getVersion(), 7);

    final finder = await tableInfo(db.db, 'finder_items');
    expect(finder.keys, contains('lang_code'));
    expect(finder['lang_code']!['notnull'], 1);
    expect(finder['lang_code']!['dflt_value'], "''");

    final clips = await tableInfo(db.db, 'reading_clips');
    expect(clips.keys, contains('chapter_title'));
    // Nullable by design: a pasted clip has no chapter.
    expect(clips['chapter_title']!['notnull'], 0);

    final chapters = await tableInfo(db.db, 'book_chapters');
    expect(
      chapters.keys,
      containsAll(['book_id', 'chapter_index', 'title']),
    );
    expect(chapters['book_id']!['pk'], 1);
    expect(chapters['chapter_index']!['pk'], 2);

    final cards = await tableInfo(db.db, 'flashcards');
    expect(cards.keys, contains('card_kind'));
    expect(cards['card_kind']!['notnull'], 1);
    expect(cards['card_kind']!['dflt_value'], "'text'");

    final progress = await tableInfo(db.db, 'flashcard_daily_progress');
    expect(progress.keys, containsAll(['day', 'reviewed']));
    expect(progress['day']!['pk'], 1);
    await db.close();
  });

  test('v6 -> v7 migration adds the additions and keeps existing data',
      () async {
    final path = p.join(temp.path, 'v6.db');
    final v6 = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 6,
        singleInstance: false,
        onCreate: (db, version) async {
          await AppDatabase.createV6SchemaForTest(db);
          await db.insert('finder_items', {
            'item': 'Reisepass',
            'place': 'Blaue Mappe',
            'item_key': 'reisepass',
            'created_at': '2026-01-01T00:00:00Z',
            'updated_at': '2026-01-01T00:00:00Z',
          });
          await db.insert('reading_clips', {
            'title': 'Ausschnitt',
            'full_text': 'Ein Satz. Noch einer.',
            'created_at': '2026-01-01T00:00:00Z',
          });
          await db.insert('flashcard_decks', {
            'name': 'Vokabeln',
            'created_at': '2026-01-01T00:00:00Z',
          });
          await db.insert('flashcards', {
            'deck_id': 1,
            'front_text': 'der Hund',
            'back_text': 'the dog',
          });
        },
      ),
    );
    await v6.close();

    final db = await AppDatabase.open(path: path, factory: factory);
    expect(await db.db.getVersion(), 7);

    // Pre-existing rows survive with the honest defaults: no language
    // is invented for the finder entry, no chapter for the clip, and
    // the existing card stays a text card.
    final finder = await db.db.query('finder_items');
    expect(finder.single['item'], 'Reisepass');
    expect(finder.single['lang_code'], '');
    final clips = await db.db.query('reading_clips');
    expect(clips.single['chapter_title'], isNull);
    final cards = await db.db.query('flashcards');
    expect(cards.single['card_kind'], 'text');
    expect(await db.db.query('book_chapters'), isEmpty);
    expect(await db.db.query('flashcard_daily_progress'), isEmpty);
    await db.close();
  });
}
