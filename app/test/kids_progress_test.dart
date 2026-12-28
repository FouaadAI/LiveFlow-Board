import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/app_database.dart';
import 'package:liveflow/core/services/kids_progress.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// KV adapter over the real user database, mirroring the wiring used by
/// the kids screen (`AppDatabase.getUpdateState/setUpdateState`).
class _DbKidsProgressKv implements KidsProgressKv {
  _DbKidsProgressKv(this._db);

  final AppDatabase _db;

  @override
  Future<String?> read(String key) => _db.getUpdateState(key);

  @override
  Future<void> write(String key, String value) =>
      _db.setUpdateState(key, value);
}

void main() {
  group('applyKidsRecord (Python KidsMode.record_progress)', () {
    test('first record stores stars and attempts = 1', () {
      final (doc, result) = applyKidsRecord(
        {},
        kidProfileId: 1,
        activityType: 'vocab_repeat',
        itemKey: 'animal_dog',
        starsEarned: 2,
        nowIso: '2026-01-01T00:00:00Z',
      );
      expect(result.ok, isTrue);
      expect(result.stars, 2);
      expect(result.attempts, 1);
      final entry = doc['1']![kidsProgressItemId('vocab_repeat', 'animal_dog')]!;
      expect(entry.stars, 2);
      expect(entry.attempts, 1);
      expect(entry.lastPracticeAt, '2026-01-01T00:00:00Z');
    });

    test('stars keep the MAX, attempts increment', () {
      var (doc, _) = applyKidsRecord(
        {},
        kidProfileId: 1,
        activityType: 'vocab_repeat',
        itemKey: 'animal_dog',
        starsEarned: 3,
      );
      KidsProgressResult result;
      (doc, result) = applyKidsRecord(
        doc,
        kidProfileId: 1,
        activityType: 'vocab_repeat',
        itemKey: 'animal_dog',
        starsEarned: 1,
      );
      expect(result.stars, 3);
      expect(result.attempts, 2);
      (doc, result) = applyKidsRecord(
        doc,
        kidProfileId: 1,
        activityType: 'vocab_repeat',
        itemKey: 'animal_dog',
        starsEarned: 2,
      );
      expect(result.stars, 3);
      expect(result.attempts, 3);
    });

    test('items are keyed by activity_type + item_key, profiles separate', () {
      var (doc, _) = applyKidsRecord(
        {},
        kidProfileId: 1,
        activityType: 'vocab_repeat',
        itemKey: 'animal_dog',
        starsEarned: 1,
      );
      (doc, _) = applyKidsRecord(
        doc,
        kidProfileId: 1,
        activityType: 'alphabet_trace',
        itemKey: 'animal_dog',
        starsEarned: 3,
      );
      (doc, _) = applyKidsRecord(
        doc,
        kidProfileId: 2,
        activityType: 'vocab_repeat',
        itemKey: 'animal_dog',
        starsEarned: 2,
      );
      expect(kidsTotalStars(doc, 1), 4);
      expect(kidsTotalStars(doc, 2), 2);
      expect(kidsProgressFor(doc, 1, activityType: 'alphabet_trace'), hasLength(1));
    });

    test('invalid activity and out-of-range stars are rejected', () {
      final (_, badActivity) = applyKidsRecord(
        {},
        kidProfileId: 1,
        activityType: 'gaming',
        itemKey: 'x',
      );
      expect(badActivity.ok, isFalse);
      expect(badActivity.error, 'invalid_activity_type');
      for (final stars in [-1, 4]) {
        final (_, badStars) = applyKidsRecord(
          {},
          kidProfileId: 1,
          activityType: 'syllable',
          itemKey: 'x',
          starsEarned: stars,
        );
        expect(badStars.ok, isFalse);
        expect(badStars.error, 'stars_out_of_range');
      }
    });

    test('zero stars are a valid record (attempt without success)', () {
      final (_, result) = applyKidsRecord(
        {},
        kidProfileId: 1,
        activityType: 'quiz_picture',
        itemKey: 'color_red',
        starsEarned: 0,
      );
      expect(result.ok, isTrue);
      expect(result.stars, 0);
      expect(result.attempts, 1);
    });
  });

  group('KV roundtrip (update_state JSON document)', () {
    test('encode/decode preserves entries', () {
      var (doc, _) = applyKidsRecord(
        {},
        kidProfileId: 1,
        activityType: 'vocab_picture',
        itemKey: 'food_apple',
        starsEarned: 3,
        nowIso: '2026-06-01T10:00:00Z',
      );
      (doc, _) = applyKidsRecord(
        doc,
        kidProfileId: 1,
        activityType: 'vocab_picture',
        itemKey: 'food_apple',
        starsEarned: 1,
        nowIso: '2026-06-02T10:00:00Z',
      );
      final restored = decodeKidsProgress(encodeKidsProgress(doc));
      final entry =
          restored['1']![kidsProgressItemId('vocab_picture', 'food_apple')]!;
      expect(entry.stars, 3);
      expect(entry.attempts, 2);
      expect(entry.lastPracticeAt, '2026-06-02T10:00:00Z');
    });

    test('corrupt or missing KV values decode to an empty document', () {
      expect(decodeKidsProgress(null), isEmpty);
      expect(decodeKidsProgress(''), isEmpty);
      expect(decodeKidsProgress('{not json'), isEmpty);
      expect(decodeKidsProgress('[]'), isEmpty);
    });

    test('service persists through the KV backend', () async {
      final kv = MemoryKidsProgressKv();
      final service = KidsProgressService(kv);
      await service.recordProgress(
        kidProfileId: 1,
        activityType: 'alphabet_trace',
        itemKey: 'A',
        starsEarned: 1,
      );
      final second = await service.recordProgress(
        kidProfileId: 1,
        activityType: 'alphabet_trace',
        itemKey: 'A',
        starsEarned: 3,
      );
      expect(second.stars, 3);
      expect(second.attempts, 2);
      expect(kv.store.containsKey(kidsProgressKvKey), isTrue);
      // A fresh service over the same KV sees the persisted progress.
      final reloaded = KidsProgressService(kv);
      expect(await reloaded.totalStars(1), 3);
      final progress = await reloaded.getProgress(1);
      expect(progress, hasLength(1));
      expect(progress.single.itemKey, 'A');
    });

    test('rejected records are not persisted', () async {
      final kv = MemoryKidsProgressKv();
      final service = KidsProgressService(kv);
      final result = await service.recordProgress(
        kidProfileId: 1,
        activityType: 'nope',
        itemKey: 'x',
      );
      expect(result.ok, isFalse);
      expect(kv.store, isEmpty);
    });
  });

  group('user-database persistence (update_state in liveflow.db)', () {
    test('progress survives closing and reopening the database', () async {
      sqfliteFfiInit();
      final temp = await Directory.systemTemp.createTemp('liveflow_kids_');
      final path = p.join(temp.path, 'liveflow.db');
      try {
        var db = await AppDatabase.open(
          path: path,
          factory: databaseFactoryFfi,
        );
        final service = KidsProgressService(_DbKidsProgressKv(db));
        await service.recordProgress(
          kidProfileId: 1,
          activityType: 'vocab_repeat',
          itemKey: 'animal_dog',
          starsEarned: 2,
        );
        await service.recordProgress(
          kidProfileId: 1,
          activityType: 'vocab_repeat',
          itemKey: 'animal_dog',
          starsEarned: 3,
        );
        await service.recordProgress(
          kidProfileId: 1,
          activityType: 'alphabet_trace',
          itemKey: 'B',
          starsEarned: 1,
        );
        // The document really landed in the user DB's update_state table.
        final raw = await db.getUpdateState(kidsProgressKvKey);
        expect(raw, isNotNull);
        expect(raw, contains('animal_dog'));
        await db.close();

        // Reopen the same database file: a fresh service over a fresh
        // connection must see the persisted progress (no session state).
        db = await AppDatabase.open(
          path: path,
          factory: databaseFactoryFfi,
        );
        final reloaded = KidsProgressService(_DbKidsProgressKv(db));
        expect(await reloaded.totalStars(1), 4);
        final progress = await reloaded.getProgress(1);
        expect(progress, hasLength(2));
        final dog = progress.firstWhere((e) => e.itemKey == 'animal_dog');
        expect(dog.stars, 3); // MAX rule persisted
        expect(dog.attempts, 2);
        await db.close();
      } finally {
        try {
          if (temp.existsSync()) temp.deleteSync(recursive: true);
        } catch (_) {
          // A failed test may leave the database open; never mask the
          // real error.
        }
      }
    });
  });
}
