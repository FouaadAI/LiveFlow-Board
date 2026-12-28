// Scheduler change-set: the planner state, the alert derivations and
// the voice timers — all against a fake notification backend and a
// fake clock, so "what will the OS deliver, and when" is asserted
// exactly, including the honest inexact-alarm record.

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/services/alert_planner.dart';
import 'package:liveflow/core/services/notification_scheduler.dart';
import 'package:liveflow/core/services/prayer_service.dart';
import 'package:liveflow/core/services/senior_mode.dart';
import 'package:liveflow/core/services/timer_service.dart';

class FakeNotificationBackend implements NotificationBackend {
  final Map<String, ScheduledAlert> scheduled = {};
  final Map<String, bool> exactByKey = {};
  bool granted = true;
  bool exactAllowedValue = true;
  int requestNotificationsCalls = 0;
  int requestExactCalls = 0;

  @override
  Future<void> initialize() async {}

  @override
  Future<bool> notificationsGranted() async => granted;

  @override
  Future<bool> requestNotifications() async {
    requestNotificationsCalls++;
    granted = true;
    return true;
  }

  @override
  Future<bool> exactAlarmsAllowed() async => exactAllowedValue;

  @override
  Future<void> requestExactAlarms() async {
    requestExactCalls++;
    exactAllowedValue = true;
  }

  @override
  Future<void> schedule(ScheduledAlert alert, {required bool exact}) async {
    scheduled[alert.key] = alert;
    exactByKey[alert.key] = exact;
  }

  @override
  Future<void> cancel(String key) async {
    scheduled.remove(key);
    exactByKey.remove(key);
  }
}

class MemoryKv {
  final Map<String, String> store = {};

  Future<String?> read(String key) async => store[key];

  Future<void> write(String key, String value) async {
    store[key] = value;
  }
}

void main() {
  late MemoryKv kv;
  late FakeNotificationBackend backend;
  late DateTime now;
  late ReminderScheduler scheduler;

  ReminderScheduler buildScheduler() => ReminderScheduler(
        backend: backend,
        read: kv.read,
        write: kv.write,
        clock: () => now,
      );

  setUp(() {
    kv = MemoryKv();
    backend = FakeNotificationBackend();
    now = DateTime(2026, 12, 29, 10, 0);
    scheduler = buildScheduler();
  });

  ScheduledAlert alert(String key, DateTime at, {String kind = 'timer'}) =>
      ScheduledAlert(key: key, kind: kind, title: 'T', body: 'B', at: at);

  group('ReminderScheduler', () {
    test('scheduleOnce delivers and records the alert as exact when allowed',
        () async {
      await scheduler.initialize();
      final at = now.add(const Duration(hours: 2));
      final recorded = await scheduler.scheduleOnce(alert('a', at));
      expect(recorded, isNotNull);
      expect(recorded!.exact, isTrue);
      expect(backend.scheduled.keys, contains('a'));
      expect(backend.exactByKey['a'], isTrue);
      expect(scheduler.pending.single.key, 'a');
    });

    test('without exact-alarm access the record honestly says inexact',
        () async {
      backend.exactAllowedValue = false;
      await scheduler.initialize();
      final at = now.add(const Duration(hours: 2));
      final recorded = await scheduler.scheduleOnce(alert('a', at));
      expect(recorded!.exact, isFalse);
      expect(backend.exactByKey['a'], isFalse);
      expect(scheduler.exactAllowed, isFalse);
      // The alert is still delivered — inexactly, not silently dropped.
      expect(backend.scheduled.keys, contains('a'));
    });

    test('requestExactAlarms upgrades already-planned alerts to exact',
        () async {
      backend.exactAllowedValue = false;
      await scheduler.initialize();
      await scheduler.scheduleOnce(alert('a', now.add(const Duration(hours: 1))));
      expect(scheduler.byKey('a')!.exact, isFalse);
      await scheduler.requestExactAlarms();
      expect(backend.requestExactCalls, 1);
      expect(scheduler.exactAllowed, isTrue);
      expect(scheduler.byKey('a')!.exact, isTrue);
      expect(backend.exactByKey['a'], isTrue);
    });

    test('a past alert is refused, never planned', () async {
      await scheduler.initialize();
      final recorded =
          await scheduler.scheduleOnce(alert('a', now.subtract(const Duration(minutes: 1))));
      expect(recorded, isNull);
      expect(backend.scheduled, isEmpty);
      expect(scheduler.pending, isEmpty);
    });

    test('cancel removes the alert at the backend and in the records',
        () async {
      await scheduler.initialize();
      await scheduler.scheduleOnce(alert('a', now.add(const Duration(hours: 1))));
      await scheduler.cancel('a');
      expect(backend.scheduled, isEmpty);
      expect(scheduler.pending, isEmpty);
    });

    test('replaceDerived swaps a kind plan and leaves other kinds alone',
        () async {
      await scheduler.initialize();
      final t1 = now.add(const Duration(hours: 1));
      final t2 = now.add(const Duration(hours: 2));
      await scheduler.replaceDerived('prayer', [alert('p1', t1, kind: 'prayer')]);
      await scheduler.scheduleOnce(alert('timer.countdown', t2));
      await scheduler.replaceDerived('prayer', [alert('p2', t2, kind: 'prayer')]);
      expect(backend.scheduled.keys, containsAll(['p2', 'timer.countdown']));
      expect(backend.scheduled.keys, isNot(contains('p1')));
      expect(scheduler.pendingOfKind('prayer').single.key, 'p2');
    });

    test('the plan persists and a fresh scheduler restores future alerts',
        () async {
      await scheduler.initialize();
      final future = now.add(const Duration(hours: 3));
      await scheduler.scheduleOnce(alert('keep', future));
      await scheduler.scheduleOnce(alert('soon', now.add(const Duration(minutes: 30))));

      // Time passes beyond 'soon'; a new scheduler over the same store
      // restores only what is still in the future and re-registers it.
      now = now.add(const Duration(hours: 1));
      backend.scheduled.clear();
      final restored = buildScheduler();
      await restored.initialize();
      expect(restored.pending.map((a) => a.key), ['keep']);
      expect(backend.scheduled.keys, ['keep']);

      final persisted = jsonDecode(kv.store[ReminderScheduler.kvKey]!)
          as Map<String, dynamic>;
      expect((persisted['alerts'] as List).length, 1);
    });
  });

  group('PrayerAlertPlanner', () {
    const service = PrayerService();

    EffectivePrayerSettings settings({UserPrayerSettings? user}) =>
        EffectivePrayerSettings.resolve(content: null, user: user);

    test('derives one alert per alerted prayer per day from the settings',
        () {
      final early = DateTime(2026, 6, 15, 0, 30);
      final plan = PrayerAlertPlanner.plan(
        service: service,
        settings: settings(),
        now: early,
        tzOffsetHours: 2,
        titleFor: (name) => 'title-$name',
        bodyFor: (name, times) => times.clockForLang(name, 'en'),
      );
      // Two days × five alerted prayers; sunrise has no alert.
      expect(plan, hasLength(10));
      expect(plan.map((a) => a.kind).toSet(), {'prayer'});
      expect(
        plan.where((a) => a.at.day == 15).map((a) => a.key),
        containsAll([
          'prayer.fajr.2026-06-15',
          'prayer.dhuhr.2026-06-15',
          'prayer.asr.2026-06-15',
          'prayer.maghrib.2026-06-15',
          'prayer.isha.2026-06-15',
        ]),
      );
      // Times match the prayer service exactly (no second computation).
      final times = service.prayerTimes(
        date: DateTime(2026, 6, 15),
        latitude: 52.52,
        longitude: 13.405,
        method: PrayerMethod.mwl,
        asr: AsrJuristic.standard,
        tzOffsetHours: 2,
      );
      final fajr = plan.firstWhere((a) => a.key == 'prayer.fajr.2026-06-15');
      expect(
        fajr.at,
        DateTime(2026, 6, 15).add(Duration(minutes: times.fajr)),
      );
    });

    test('past prayers today are skipped; a silent type stays silent',
        () {
      // Late evening in winter: every prayer of the day is past (the
      // June case would keep a Berlin isha after 23:30 — checked
      // against the service, not assumed).
      final late = DateTime(2026, 12, 29, 23, 59);
      final plan = PrayerAlertPlanner.plan(
        service: service,
        settings: settings(
          user: const UserPrayerSettings(fajrAlert: 'silent'),
        ),
        now: late,
        tzOffsetHours: 1,
        titleFor: (name) => name,
        bodyFor: (name, times) => '',
      );
      // Only tomorrow remains.
      expect(plan, hasLength(5));
      expect(plan.every((a) => a.at.day == 30), isTrue);
      final fajr = plan.firstWhere((a) => a.key.contains('fajr'));
      expect(fajr.silent, isTrue);
      final dhuhr = plan.firstWhere((a) => a.key.contains('dhuhr'));
      expect(dhuhr.silent, isFalse);
    });
  });

  group('MedicationAlertPlanner', () {
    SeniorMedication med(String name, int hour, {String? confirmed}) =>
        SeniorMedication(name: name, atHour: hour, lastConfirmedDay: confirmed);

    test('plans daily reminders, skipping a medication confirmed today',
        () {
      final plan = MedicationAlertPlanner.plan(
        medications: [
          med('Aspirin', 18),
          med('Vitamin D', 18, confirmed: '2026-12-29'),
        ],
        now: now, // 2026-12-29 10:00
        title: 'Medication',
        bodyFor: (name) => 'Take $name',
      );
      final today = plan.where((a) => a.at.day == 29).toList();
      expect(today, hasLength(1));
      expect(today.single.body, 'Take Aspirin');
      expect(today.single.at, DateTime(2026, 12, 29, 18));
      // Seven days of Aspirin + six remaining days of Vitamin D.
      expect(plan, hasLength(7 + 6));
    });

    test('a medication whose hour already passed starts tomorrow', () {
      final plan = MedicationAlertPlanner.plan(
        medications: [med('Early', 8)],
        now: now,
        title: 'Medication',
        bodyFor: (name) => name,
      );
      expect(plan.first.at, DateTime(2026, 12, 30, 8));
    });
  });

  group('CalendarAlertPlanner', () {
    Map<String, Object?> event({
      required int id,
      required DateTime start,
      int? reminder,
      int active = 1,
    }) =>
        {
          'id': id,
          'title': 'Dentist',
          'start_at': start.toUtc().toIso8601String(),
          'reminder_minutes': reminder,
          'is_active': active,
        };

    test('derives the reminder at start minus the offset', () {
      final start = now.add(const Duration(days: 1, hours: 2));
      final plan = CalendarAlertPlanner.plan(
        events: [event(id: 7, start: start, reminder: 30)],
        now: now,
        title: 'Reminder',
        bodyFor: (title, at) => title,
      );
      expect(plan, hasLength(1));
      expect(plan.single.key, 'event.7');
      expect(plan.single.at, start.subtract(const Duration(minutes: 30)));
    });

    test('events without a reminder or with a past reminder are skipped',
        () {
      final start = now.add(const Duration(hours: 1));
      final plan = CalendarAlertPlanner.plan(
        events: [
          event(id: 1, start: start),
          // Reminder moment (start − 2h) is already past.
          event(id: 2, start: start, reminder: 120),
          event(id: 3, start: start, reminder: 15, active: 0),
        ],
        now: now,
        title: 'Reminder',
        bodyFor: (title, at) => title,
      );
      expect(plan, isEmpty);
    });
  });

  group('TimerService', () {
    late TimerService timers;
    late int sleepFired;
    late Completer<void> sleepCompleter;

    setUp(() async {
      await scheduler.initialize();
      sleepFired = 0;
      sleepCompleter = Completer<void>();
      timers = TimerService(
        scheduler: scheduler,
        readState: kv.read,
        writeState: kv.write,
        clock: () => now,
        onSleepExpired: () async {
          sleepFired++;
          if (!sleepCompleter.isCompleted) sleepCompleter.complete();
        },
      );
    });

    tearDown(() => timers.dispose());

    test('the countdown is an OS-scheduled alert plus a display mirror',
        () async {
      await timers.startCountdown(
        const Duration(minutes: 5),
        title: 'Timer',
        body: 'Done',
      );
      expect(timers.countdownActive, isTrue);
      expect(timers.countdownRemaining, const Duration(minutes: 5));
      final scheduled = backend.scheduled[TimerService.countdownKey];
      expect(scheduled, isNotNull);
      expect(scheduled!.at, now.add(const Duration(minutes: 5)));
      expect(scheduled.kind, 'timer');

      await timers.cancelCountdown();
      expect(timers.countdownActive, isFalse);
      expect(backend.scheduled.keys, isNot(contains(TimerService.countdownKey)));
    });

    test('the sleep timer fires its stop callback at expiry', () async {
      await timers.startSleepTimer(const Duration(milliseconds: 60));
      expect(timers.sleepActive, isTrue);
      await sleepCompleter.future.timeout(const Duration(seconds: 2));
      expect(sleepFired, 1);
      expect(timers.sleepActive, isFalse);
      expect(kv.store[TimerService.sleepKvKey], '');
    });

    test('a cancelled sleep timer never fires', () async {
      await timers.startSleepTimer(const Duration(milliseconds: 60));
      await timers.cancelSleepTimer();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(sleepFired, 0);
    });

    test('an expired sleep timer in the store fires on restore', () async {
      kv.store[TimerService.sleepKvKey] = jsonEncode({
        'ends_at': now.subtract(const Duration(minutes: 5)).toIso8601String(),
      });
      await timers.restore();
      expect(sleepFired, 1);
      expect(timers.sleepActive, isFalse);
    });

    test('restore re-adopts a still-running countdown for display', () async {
      await scheduler.scheduleOnce(ScheduledAlert(
        key: TimerService.countdownKey,
        kind: 'timer',
        title: 'Timer',
        body: 'Done',
        at: now.add(const Duration(minutes: 3)),
      ));
      await timers.restore();
      expect(timers.countdownActive, isTrue);
      expect(timers.countdownEndsAt, now.add(const Duration(minutes: 3)));
    });
  });

  group('notification ids', () {
    test('ids are stable and distinct per key', () {
      expect(notificationIdForKey('prayer.fajr.2026-12-29'),
          notificationIdForKey('prayer.fajr.2026-12-29'));
      expect(notificationIdForKey('prayer.fajr.2026-12-29'),
          isNot(notificationIdForKey('prayer.isha.2026-12-29')));
      expect(notificationIdForKey('x'), greaterThanOrEqualTo(0));
    });
  });
}
