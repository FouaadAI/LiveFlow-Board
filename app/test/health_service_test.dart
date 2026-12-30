import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/app_database.dart';
import 'package:liveflow/core/services/health_service.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;
  late AppDatabase db;
  late HealthService health;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_health_');
    db = await AppDatabase.open(
      path: p.join(temp.path, 'liveflow.db'),
      factory: factory,
    );
    health = HealthService(db.db);
  });

  tearDown(() async {
    await db.close();
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {
      // A failed test may leave the database open; never mask the real error.
    }
  });

  group('seed', () {
    test('seeds the Python routines and is idempotent per slug', () async {
      await health.ensureSeeded();
      await health.ensureSeeded();
      final routines = await health.routines();
      // Calling routines() seeds again internally; still no duplicates.
      expect(routines, hasLength(5));
      expect(
        routines.map((r) => r.slug).toSet(),
        {
          'mobilisation_50',
          'low_impact_strength_50',
          'balance_50',
          'stretch_50',
          '4-7-8-atmung',
        },
      );
      final rows = await db.db.query('health_routines');
      expect(rows, hasLength(5));
    });

    test('senior seed content matches the Python definitions', () async {
      final routines = await health.routines(lang: 'de');
      final mobilisation =
          routines.firstWhere((r) => r.slug == 'mobilisation_50');
      expect(mobilisation.title, 'Sanfte Mobilisation 50+');
      expect(mobilisation.category, 'senior50_mobilisation');
      expect(mobilisation.durationSec, 8 * 60);
      expect(mobilisation.stepCount, 8);
      expect(mobilisation.steps.first.text,
          startsWith('Aufrecht sitzen oder stehen'));
      expect(mobilisation.steps.first.timerSec, 60);
      expect(mobilisation.isSenior, isTrue);

      final strength =
          routines.firstWhere((r) => r.slug == 'low_impact_strength_50');
      expect(strength.stepCount, 9);
      final balance = routines.firstWhere((r) => r.slug == 'balance_50');
      expect(balance.stepCount, 7);
      final stretch = routines.firstWhere((r) => r.slug == 'stretch_50');
      expect(stretch.stepCount, 7);
    });

    test('steps parse language-dependent like Python _parse_steps', () async {
      final de = await health.routines(lang: 'de');
      final en = await health.routines(lang: 'en');
      final deFirst =
          de.firstWhere((r) => r.slug == 'stretch_50').steps.first.text;
      final enFirst =
          en.firstWhere((r) => r.slug == 'stretch_50').steps.first.text;
      expect(deFirst, startsWith('Warm-up: Schulterkreisen'));
      expect(enFirst, startsWith('Warm-up: small shoulder'));
      expect(deFirst, isNot(enFirst));

      // Malformed JSON parses to no steps, plain text wins over translations.
      expect(HealthService.parseSteps('not json'), isEmpty);
      final plain = HealthService.parseSteps(
          '[{"text": "plain", "text_de": "deutsch", "timer_sec": 30}]');
      expect(plain.single.text, 'plain');
      expect(plain.single.timerSec, 30);
      expect(plain.single.step, 1);
    });
  });

  group('routine sessions', () {
    test('step completion updates progress and writes a health_logs row',
        () async {
      final session = await health.startRoutine('stretch_50');
      expect(session.steps, hasLength(7));

      final progress = await health.logStepCompletion(session.routineId, 0);
      expect(progress.completed, [0]);
      expect(progress.failed, isEmpty);
      expect(progress.pct, closeTo(14.3, 0.01));

      final progress2 =
          await health.logStepCompletion(session.routineId, 1, ok: false);
      expect(progress2.completed, [0]);
      expect(progress2.failed, [1]);

      final rows = await db.db.query(
        'health_logs',
        where: 'routine_id = ?',
        whereArgs: [session.routineId],
      );
      expect(rows, hasLength(2));
      expect(rows.first['log_type'], 'other');
      expect(rows.first['note'], 'routine_step:stretch_50:0:ok');
      expect(rows.last['note'], 'routine_step:stretch_50:1:failed');
    });

    test('step completion without a session throws', () async {
      expect(
        () => health.logStepCompletion(999, 0),
        throwsStateError,
      );
    });

    test('unknown routine slug throws', () async {
      expect(() => health.startRoutine('nope'), throwsArgumentError);
      expect(() => health.startRoutine('  '), throwsArgumentError);
    });
  });

  group('check-ins and history', () {
    test('log + logs filter by type and sinceDays', () async {
      await health.log(logType: 'water', numericValue: 0.5, unit: 'L');
      await health.log(logType: 'mood', numericValue: 4);
      final tenDaysAgo = HealthService.isoUtc(
          DateTime.now().subtract(const Duration(days: 10)));
      await health.log(
          logType: 'weight',
          numericValue: 81.0,
          unit: 'kg',
          loggedAt: tenDaysAgo);

      final all = await health.logs(sinceDays: 7);
      expect(all.map((e) => e.logType).toSet(), {'water', 'mood'});

      final waterOnly = await health.logs(logType: 'water', sinceDays: 7);
      expect(waterOnly, hasLength(1));
      expect(waterOnly.single.numericValue, 0.5);
      expect(waterOnly.single.unit, 'L');

      final wide = await health.logs(sinceDays: 30);
      expect(wide.map((e) => e.logType).toSet(),
          {'water', 'mood', 'weight'});
      // Newest first.
      expect(wide.first.logType, isNot('weight'));
    });

    test('invalid log type and sinceDays are rejected', () async {
      expect(() => health.log(logType: 'blood_pressure'),
          throwsArgumentError);
      expect(() => health.logs(sinceDays: 0), throwsArgumentError);
      expect(() => health.logs(logType: 'nope'), throwsArgumentError);
    });

    test(
        'phase 4: medication is a registered extension type on the one '
        'write/read path (senior confirmations no longer bypass it)',
        () async {
      // The registry keeps Python parity and the extension apart.
      expect(HealthService.logTypes, isNot(contains('medication')));
      expect(HealthService.extensionLogTypes, contains('medication'));
      expect(
        HealthService.allLogTypes,
        containsAll([...HealthService.logTypes, 'medication']),
      );
      // Writing and filtering by 'medication' works through the
      // service (this threw before the unification).
      await health.log(logType: 'medication', note: 'Metformin');
      final meds = await health.logs(logType: 'medication', sinceDays: 7);
      expect(meds, hasLength(1));
      expect(meds.single.note, 'Metformin');
      // Unfiltered history carries it alongside the Python types.
      await health.log(logType: 'water', numericValue: 0.3, unit: 'L');
      final all = await health.logs(sinceDays: 7);
      expect(all.map((e) => e.logType).toSet(), {'medication', 'water'});
    });
  });

  group('weekly summary', () {
    test('aggregates workouts, water and weight delta over 7 days', () async {
      await health.log(logType: 'workout', numericValue: 30, unit: 'min');
      await health.log(logType: 'workout', numericValue: 20, unit: 'min');
      await health.log(logType: 'water', numericValue: 1.5, unit: 'L');
      await health.log(logType: 'water', numericValue: 0.5, unit: 'L');
      await health.log(logType: 'weight', numericValue: 80.0, unit: 'kg');
      await health.log(logType: 'weight', numericValue: 79.5, unit: 'kg');
      final old = HealthService.isoUtc(
          DateTime.now().subtract(const Duration(days: 30)));
      await health.log(
          logType: 'workout', numericValue: 99, unit: 'min', loggedAt: old);

      final summary = await health.weeklySummary();
      expect(summary.workouts, 2);
      expect(summary.workoutMinutes, 50.0);
      expect(summary.waterTotal, 2.0);
      expect(summary.weightEntries, 2);
      expect(summary.weightDelta, -0.5);
    });

    test('weight delta is null with fewer than two weight entries', () async {
      await health.log(logType: 'weight', numericValue: 80.0, unit: 'kg');
      final summary = await health.weeklySummary();
      expect(summary.weightEntries, 1);
      expect(summary.weightDelta, isNull);
      expect(summary.workouts, 0);
      expect(summary.waterTotal, 0.0);
    });
  });

  group('pomodoro schedule (Python values)', () {
    test('one cycle is a single work block', () {
      final blocks = HealthService.pomodoroSchedule(1);
      expect(blocks, hasLength(1));
      expect(blocks.single.phase, 'work');
      expect(blocks.single.startMin, 0);
      expect(blocks.single.durationMin, 25);
    });

    test('four cycles end with the 15-minute long break', () {
      final blocks = HealthService.pomodoroSchedule(4);
      expect(blocks.map((b) => b.phase).toList(), [
        'work', 'break', 'work', 'break', 'work', 'break', 'work', 'long_break',
      ]);
      expect(blocks.map((b) => b.startMin).toList(),
          [0, 25, 30, 55, 60, 85, 90, 115]);
      expect(blocks.map((b) => b.durationMin).toList(),
          [25, 5, 25, 5, 25, 5, 25, 15]);
      expect(blocks.fold<int>(0, (s, b) => s + b.durationMin), 130);
    });

    test('cycles outside 1..12 are rejected', () {
      expect(() => HealthService.pomodoroSchedule(0), throwsArgumentError);
      expect(() => HealthService.pomodoroSchedule(13), throwsArgumentError);
    });
  });

  group('breathing 4-7-8 (Python values)', () {
    test('uses the seeded routine timings 4/7/8', () async {
      final plan = await health.breathing478(cycles: 2);
      expect(plan.inhaleSec, 4);
      expect(plan.holdSec, 7);
      expect(plan.exhaleSec, 8);
      expect(plan.sequence, hasLength(6));
      expect(plan.sequence.map((s) => s.phase).toList(),
          ['inhale', 'hold', 'exhale', 'inhale', 'hold', 'exhale']);
      expect(plan.sequence.map((s) => s.timerSec).toList(),
          [4, 7, 8, 4, 7, 8]);
      expect(plan.totalSec, 38);
    });

    test('default is 4 cycles / 76 seconds', () async {
      final plan = await health.breathing478();
      expect(plan.cycles, 4);
      expect(plan.totalSec, 76);
    });

    test('cycles outside 1..10 are rejected', () async {
      expect(() => health.breathing478(cycles: 0), throwsArgumentError);
      expect(() => health.breathing478(cycles: 11), throwsArgumentError);
    });
  });
}
