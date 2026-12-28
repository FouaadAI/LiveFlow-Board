import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/app_database.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Schema v4 coverage: the `chat_messages` table (local-model chat
/// history) is created fresh, added by the v3 -> v4 migration without
/// touching existing data, and the chat accessors round-trip.
void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_db_v4_');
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

  test('fresh open creates chat_messages with the v4 columns and index',
      () async {
    final db = await AppDatabase.open(
      path: p.join(temp.path, 'liveflow.db'),
      factory: factory,
    );
    expect(AppDatabase.schemaVersion, 4);
    expect(await db.db.getVersion(), 4);

    final chat = await tableInfo(db.db, 'chat_messages');
    expect(
      chat.keys,
      containsAll(['id', 'role', 'text', 'stopped', 'created_at']),
    );
    expect(chat['id']!['pk'], 1);
    expect(chat['role']!['notnull'], 1);
    expect(chat['text']!['notnull'], 1);
    expect(chat['stopped']!['notnull'], 1);
    expect(chat['stopped']!['dflt_value'], '0');
    expect(chat['created_at']!['notnull'], 1);

    final indices = await db.db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'index'",
    );
    expect(
      indices.map((row) => row['name']),
      contains('idx_chat_messages_id'),
    );
    await db.close();
  });

  test('v3 -> v4 adds chat_messages and keeps existing data', () async {
    final path = p.join(temp.path, 'v3.db');
    final v3 = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 3,
        singleInstance: false,
        onCreate: (db, version) async {
          await AppDatabase.createV3SchemaForTest(db);
          await db.insert('diary_entries', {
            'content': 'V3 Tagebuch',
            'created_at': '2026-01-01T00:00:00Z',
          });
          await db.insert('scribe_notes', {
            'title': 'V3 Notiz',
            'content': 'V3 Inhalt',
            'lang_code': 'de',
            'created_at': '2026-01-01T00:00:00Z',
            'updated_at': '2026-01-01T00:00:00Z',
          });
        },
      ),
    );
    await v3.close();

    final db = await AppDatabase.open(path: path, factory: factory);
    expect(await db.db.getVersion(), 4);

    // Pre-existing data is intact.
    final diary = await db.db.query('diary_entries');
    expect(diary.single['content'], 'V3 Tagebuch');
    final notes = await db.listScribeNotes();
    expect(notes.single['title'], 'V3 Notiz');

    // The new table exists and starts empty.
    expect(await db.db.query('chat_messages'), isEmpty);
    final chat = await tableInfo(db.db, 'chat_messages');
    expect(
      chat.keys,
      containsAll(['id', 'role', 'text', 'stopped', 'created_at']),
    );
    await db.close();
  });

  test('chat accessors append in order, flag stopped and clear', () async {
    final db = await AppDatabase.open(
      path: p.join(temp.path, 'liveflow.db'),
      factory: factory,
    );
    final firstId = await db.addChatMessage(
      role: 'user',
      text: 'Hallo Modell',
      stopped: false,
    );
    final secondId = await db.addChatMessage(
      role: 'assistant',
      text: 'Teilantwort',
      stopped: true,
    );
    expect(secondId, greaterThan(firstId));

    final rows = await db.listChatMessages();
    expect(rows, hasLength(2));
    expect(rows[0]['role'], 'user');
    expect(rows[0]['text'], 'Hallo Modell');
    expect(rows[0]['stopped'], 0);
    expect(rows[1]['role'], 'assistant');
    expect(rows[1]['text'], 'Teilantwort');
    expect(rows[1]['stopped'], 1);
    expect(rows[0]['created_at'], isA<String>());
    expect(
      DateTime.tryParse(rows[0]['created_at'] as String),
      isNotNull,
    );

    await db.clearChatMessages();
    expect(await db.listChatMessages(), isEmpty);
    await db.close();
  });
}
