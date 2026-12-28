import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/app_database.dart';
import 'package:liveflow/core/services/kids_progress.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Table-backed KidsProgressService over a real ffi database
/// (AppDatabase schema v3 `kids_progress` table), following the
/// diary_service_test.dart pattern.
void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;
  late String dbPath;
  late AppDatabase db;
  late KidsProgressService service;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_kids_progress_');
    dbPath = p.join(temp.path, 'liveflow.db');
    db = await AppDatabase.open(path: dbPath, factory: factory);
    service = KidsProgressService(db.db);
  });

  tearDown(() async {
    await db.close();
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {
      // A failed test may leave the database open; never mask the real error.
    }
  });

  group('recordProgress (Python KidsMode.record_progress)', () {
    test('first record stores starsEarned and attempts = 1', () async {
      final result = await service.recordProgress(
        kidProfileId: 1,
        activityType: 'vocab_repeat',
        itemKey: 'animal_dog',
        starsEarned: 2,
      );
      expect(result.ok, isTrue);
      expect(result.stars, 2);
      expect(result.attempts, 1);
      final progress = await service.getProgress(1);
      expect(progress, hasLength(1));
      final entry = progress.single;
      expect(entry.activityType, 'vocab_repeat');
      expect(entry.itemKey, 'animal_dog');
      expect(entry.stars, 2);
      expect(entry.attempts, 1);
      expect(entry.lastPracticeAt, isNotNull);
    });

    test('stars keep the MAX, attempts increment', () async {
      await service.recordProgress(
        kidProfileId: 1,
        activityType: 'vocab_repeat',
        itemKey: 'animal_dog',
        starsEarned: 3,
      );
      var result = await service.recordProgress(
        kidProfileId: 1,
        activityType: 'vocab_repeat',
        itemKey: 'animal_dog',
        starsEarned: 1,
      );
      expect(result.stars, 3);
      expect(result.attempts, 2);
      result = await service.recordProgress(
        kidProfileId: 1,
        activityType: 'vocab_repeat',
        itemKey: 'animal_dog',
        starsEarned: 2,
      );
      expect(result.stars, 3);
      expect(result.attempts, 3);
    });

    test('zero stars are a valid record (attempt without success)', () async {
      final result = await service.recordProgress(
        kidProfileId: 1,
        activityType: 'quiz_picture',
        itemKey: 'color_red',
        starsEarned: 0,
      );
      expect(result.ok, isTrue);
      expect(result.stars, 0);
      expect(result.attempts, 1);
    });

    test('invalid activity and out-of-range stars are rejected, '
        'nothing is written', () async {
      final badActivity = await service.recordProgress(
        kidProfileId: 1,
        activityType: 'gaming',
        itemKey: 'x',
      );
      expect(badActivity.ok, isFalse);
      expect(badActivity.error, 'invalid_activity_type');
      for (final stars in [-1, 4]) {
        final badStars = await service.recordProgress(
          kidProfileId: 1,
          activityType: 'syllable',
          itemKey: 'x',
          starsEarned: stars,
        );
        expect(badStars.ok, isFalse);
        expect(badStars.error, 'stars_out_of_range');
      }
      expect(await service.getProgress(1), isEmpty);
      expect(await service.totalStars(1), 0);
    });

    test('all five Python activity types are accepted', () async {
      for (final activity in kidsActivityTypes) {
        final result = await service.recordProgress(
          kidProfileId: 1,
          activityType: activity,
          itemKey: 'item',
          starsEarned: 1,
        );
        expect(result.ok, isTrue, reason: activity);
      }
      expect(await service.getProgress(1), hasLength(5));
    });
  });

  group('getProgress / totalStars', () {
    test('items are keyed by activity_type + item_key, profiles separate',
        () async {
      await service.recordProgress(
        kidProfileId: 1,
        activityType: 'vocab_repeat',
        itemKey: 'animal_dog',
        starsEarned: 1,
      );
      await service.recordProgress(
        kidProfileId: 1,
        activityType: 'alphabet_trace',
        itemKey: 'animal_dog',
        starsEarned: 3,
      );
      await service.recordProgress(
        kidProfileId: 2,
        activityType: 'vocab_repeat',
        itemKey: 'animal_dog',
        starsEarned: 2,
      );
      expect(await service.totalStars(1), 4);
      expect(await service.totalStars(2), 2);
      expect(await service.totalStars(99), 0);
      final filtered =
          await service.getProgress(1, activityType: 'alphabet_trace');
      expect(filtered, hasLength(1));
      expect(filtered.single.stars, 3);
      expect(await service.getProgress(2), hasLength(1));
    });
  });

  group('rows written by the v3 migration are read and built on', () {
    test('service reads directly inserted rows, record applies MAX + '
        'attempts on top', () async {
      // Exactly the row shape the v2 -> v3 migration produces from the
      // old kids_progress_v1 JSON document.
      await db.db.insert('kids_progress', {
        'kid_profile_id': 1,
        'activity_type': 'vocab_picture',
        'item_key': 'food_apple',
        'stars': 3,
        'attempts': 2,
        'last_practice_at': '2026-06-02T10:00:00Z',
      });
      final progress = await service.getProgress(1);
      expect(progress, hasLength(1));
      expect(progress.single.stars, 3);
      expect(progress.single.attempts, 2);
      expect(progress.single.lastPracticeAt, '2026-06-02T10:00:00Z');
      expect(await service.totalStars(1), 3);

      final result = await service.recordProgress(
        kidProfileId: 1,
        activityType: 'vocab_picture',
        itemKey: 'food_apple',
        starsEarned: 1,
      );
      expect(result.ok, isTrue);
      expect(result.stars, 3); // MAX wins over the migrated row
      expect(result.attempts, 3); // migrated attempts + 1
    });
  });

  group('persistence across DB close/reopen', () {
    test('progress survives closing and reopening the database', () async {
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
      await db.close();

      db = await AppDatabase.open(path: dbPath, factory: factory);
      final reloaded = KidsProgressService(db.db);
      expect(await reloaded.totalStars(1), 4);
      final progress = await reloaded.getProgress(1);
      expect(progress, hasLength(2));
      final dog = progress.firstWhere((e) => e.itemKey == 'animal_dog');
      expect(dog.stars, 3); // MAX rule persisted
      expect(dog.attempts, 2);
    });
  });
}
