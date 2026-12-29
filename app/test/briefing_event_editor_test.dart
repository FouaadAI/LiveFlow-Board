// Scheduler change-set: the briefing event editor — date/time pickers
// and a reminder choice replace the old silent "now + 1 hour" add.
// Asserts what is persisted (picked start, reminder offset) and that a
// chosen reminder really lands in the scheduler's backend plan.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/app.dart';
import 'package:liveflow/core/device/device_probe.dart';
import 'package:liveflow/core/i18n/i18n.dart';
import 'package:liveflow/core/runtime/voice_pipeline.dart';
import 'package:liveflow/core/services/app_services.dart';
import 'package:liveflow/core/services/notification_scheduler.dart';
import 'package:liveflow/features/briefing/briefing_screen.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_helpers.dart';

class _FakeNotificationBackend implements NotificationBackend {
  final Map<String, ScheduledAlert> scheduled = {};

  @override
  Future<void> initialize() async {}

  @override
  Future<bool> notificationsGranted() async => true;

  @override
  Future<bool> requestNotifications() async => true;

  @override
  Future<bool> exactAlarmsAllowed() async => true;

  @override
  Future<void> requestExactAlarms() async {}

  @override
  Future<void> schedule(ScheduledAlert alert, {required bool exact}) async {
    scheduled[alert.key] = alert;
  }

  @override
  Future<void> cancel(String key) async {
    scheduled.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  late AppServices services;
  late _FakeNotificationBackend backend;

  Future<void> settleUntil(
    WidgetTester tester,
    bool Function() condition, {
    int maxRounds = 100,
  }) async {
    for (var i = 0; i < maxRounds; i++) {
      if (condition()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  Future<void> bootstrapAndPump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    backend = _FakeNotificationBackend();
    services = (await tester.runAsync(() => AppServices.bootstrap(
          dataRoot: p.join(temp.path, 'data'),
          dbFactory: databaseFactoryFfi,
          deviceProbe: FakeDeviceProbe(testDevice()),
          tts: FakeTtsBackend(),
          stt: FakeSttBackend(),
          notificationBackend: backend,
          restoreActiveModel: false,
        )))!;
    addTearDown(() async {
      await tester.runAsync(() => services.shutdown());
    });
    // Mirrors the production tree (lib/app.dart): AppScope above the
    // MaterialApp, I18nScope in its builder above the Navigator — so
    // dialogs see the i18n scope exactly like on device.
    await tester.pumpWidget(
      AppScope(
        services: services,
        settings: services.settings,
        child: MaterialApp(
          builder: (context, child) => I18nScope(
            i18n: services.i18n,
            lang: services.settings.lang,
            child: child ?? const SizedBox.shrink(),
          ),
          home: const BriefingScreen(),
        ),
      ),
    );
    await settleUntil(
      tester,
      () => find.text(services.i18n.resolve('briefing.no_events', 'en'))
          .evaluate()
          .isNotEmpty,
    );
    // The no-events text is visible from the first frame, before the
    // screen's load finishes; the load indicators (briefing summary,
    // tasks, prayer cards) animate until then and would starve any
    // pumpAndSettle in the test body. Wait for the load to complete —
    // the interactions below start from a settled screen, like on a
    // real device where the load takes milliseconds.
    await settleUntil(
      tester,
      () => find.byType(LinearProgressIndicator).evaluate().isEmpty,
    );
  }

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_briefing_');
  });

  tearDown(() async {
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {}
  });

  String tr(String key) => services.i18n.resolve(key, 'en');

  testWidgets('the editor offers date/time pickers and persists the picked '
      'start with the chosen reminder', (tester) async {
    await bootstrapAndPump(tester);

    // Type the title, open the editor.
    await tester.enterText(
      find.widgetWithText(TextField, tr('briefing.event_hint')),
      'Dentist',
    );
    await tester.tap(find.byTooltip(tr('briefing.add_event')));
    await settleUntil(
      tester,
      () => find.text(tr('common.date')).evaluate().isNotEmpty,
    );

    // The editor shows a date row, a time row and the reminder choice —
    // no hidden fixed "+1 hour" anymore.
    expect(find.text(tr('common.date')), findsOneWidget);
    expect(find.text(tr('common.time')), findsOneWidget);
    expect(find.text(tr('briefing.reminder')), findsOneWidget);

    // Choose "15 minutes before" as the reminder. (A 60-minute
    // reminder on an event one hour ahead would legitimately already
    // be due; the planner's exact offset arithmetic is unit-tested in
    // scheduler_test.dart.)
    final dropdown = find.byWidgetPredicate(
      (w) => w is DropdownButtonFormField<int?>,
    );
    expect(dropdown, findsOneWidget);
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text(tr('briefing.reminder_15m')).last);
    await tester.pumpAndSettle();

    await tester.tap(find.text(tr('common.save')));
    await settleUntil(
      tester,
      () => find.text(tr('common.date')).evaluate().isEmpty,
    );

    // Persisted: title, a start about an hour ahead (the editor's
    // default, at minute precision) and the 15-minute reminder.
    final events = await tester.runAsync(() => services.db.listUpcomingEvents());
    expect(events, hasLength(1));
    final event = events!.single;
    expect(event['title'], 'Dentist');
    expect(event['reminder_minutes'], 15);
    final start = DateTime.parse(event['start_at'] as String).toLocal();
    final delta = start.difference(DateTime.now());
    expect(delta.inMinutes, inInclusiveRange(50, 70));

    // And the reminder is really planned with the scheduler backend at
    // start − 15 minutes.
    final key = 'event.${event['id']}';
    expect(backend.scheduled.keys, contains(key));
    expect(
      backend.scheduled[key]!.at,
      start.subtract(const Duration(minutes: 15)),
    );
  });

  testWidgets('saving without a reminder stores no reminder and plans none',
      (tester) async {
    await bootstrapAndPump(tester);
    await tester.enterText(
      find.widgetWithText(TextField, tr('briefing.event_hint')),
      'Call',
    );
    await tester.tap(find.byTooltip(tr('briefing.add_event')));
    await settleUntil(
      tester,
      () => find.text(tr('common.date')).evaluate().isNotEmpty,
    );
    await tester.tap(find.text(tr('common.save')));
    await settleUntil(
      tester,
      () => find.text(tr('common.date')).evaluate().isEmpty,
    );
    final events = await tester.runAsync(() => services.db.listUpcomingEvents());
    expect(events, hasLength(1));
    expect(events!.single['reminder_minutes'], isNull);
    expect(
      backend.scheduled.keys.where((k) => k.startsWith('event.')),
      isEmpty,
    );
  });
}
