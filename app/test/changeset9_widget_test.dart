import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liveflow/app.dart';
import 'package:liveflow/core/device/device_probe.dart';
import 'package:liveflow/core/i18n/i18n.dart';
import 'package:liveflow/core/runtime/voice_pipeline.dart';
import 'package:liveflow/core/services/app_services.dart';
import 'package:liveflow/core/update/update_engine.dart';
import 'package:liveflow/features/finder/finder_screen.dart';
import 'package:liveflow/features/quick_notes_calc/calculator_screen.dart';
import 'package:liveflow/features/quick_notes_calc/quick_notes_screen.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_helpers.dart';

/// Change-set 9 widget coverage: the three new screens work end to end
/// in German — the finder remembers and answers through its sentence
/// forms, the calculator evaluates the core example and shows the
/// honest manual-rates note, and a quick note lands in its own list
/// (with the read-aloud counter), not in the diary.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  late Directory temp;
  late AppServices services;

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

  Future<void> pumpScreen(WidgetTester tester, Widget screen) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    services = (await tester.runAsync(() => AppServices.bootstrap(
          dataRoot: p.join(temp.path, 'data'),
          dbFactory: factory,
          deviceProbe: FakeDeviceProbe(testDevice()),
          updateService: UpdateService(
            client: MockClient((request) async => http.Response('offline', 503)),
          ),
          tts: FakeTtsBackend(),
          stt: FakeSttBackend(),
        )))!;
    await tester.runAsync(() => services.settingsController.setLanguage('de'));
    addTearDown(() async {
      await tester.runAsync(() => services.shutdown());
    });
    await tester.pumpWidget(
      MaterialApp(
        home: AppScope(
          services: services,
          settings: services.settings,
          child: I18nScope(
            i18n: services.i18n,
            lang: services.settings.lang,
            child: screen,
          ),
        ),
      ),
    );
  }

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_cs9_widget_');
  });

  tearDown(() async {
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {}
  });

  testWidgets('finder: sentence in, answer out, entry listed', (tester) async {
    await pumpScreen(tester, const FinderScreen());
    await settleUntil(
      tester,
      () => find.text('Noch nichts gemerkt.').evaluate().isNotEmpty,
    );
    expect(find.text('Schnellmerker'), findsWidgets);

    await tester.enterText(
      find.byType(TextField).first,
      'Merke: Reisepass in der blauen Mappe',
    );
    await tester.tap(find.text('Merken'));
    await settleUntil(
      tester,
      () => find
          .text('Gemerkt: Reisepass ist in der blauen Mappe.')
          .evaluate()
          .isNotEmpty,
    );
    expect(
      find.text('Gemerkt: Reisepass ist in der blauen Mappe.'),
      findsOneWidget,
    );
    // The entry is in the remembered-locations list.
    expect(find.text('Reisepass'), findsOneWidget);
    expect(find.text('der blauen Mappe'), findsOneWidget);

    await tester.enterText(
      find.byType(TextField).first,
      'Wo liegt der Reisepass?',
    );
    await tester.tap(find.text('Wo ist es?'));
    await settleUntil(
      tester,
      () => find
          .text('Reisepass ist in der blauen Mappe.')
          .evaluate()
          .isNotEmpty,
    );
    expect(find.text('Reisepass ist in der blauen Mappe.'), findsOneWidget);
  });

  testWidgets('calculator: core example evaluates, rates note is honest',
      (tester) async {
    await pumpScreen(tester, const CalculatorScreen());
    // Settle on a body element (the AppBar title renders during load).
    await settleUntil(
      tester,
      () => find.text('Rechnung oder Umrechnung').evaluate().isNotEmpty,
    );

    await tester.enterText(
      find.byType(TextField).first,
      '200 g in Tassen',
    );
    await tester.tap(find.text('Rechnen'));
    await settleUntil(
      tester,
      () => find.textContaining('0,833').evaluate().isNotEmpty,
    );
    expect(find.textContaining('200 g = 0,833 Tasse'), findsOneWidget);

    // The rates editor with its honesty lines is part of the screen.
    expect(find.text('Währungskurse (manuell)'), findsOneWidget);
    // Reference/manual rates — no live-trading-rates claim anywhere
    // (Phase 4 rewording: an optional ECB reference refresh exists,
    // but it is still not a live rate feed).
    expect(
      find.text(
        'Referenzkurse (EZB) oder manuelle Werte — keine Live-Handelskurse.',
      ),
      findsOneWidget,
    );
    // Seed state is labelled as default values.
    expect(
      find.text('Standardwerte — bitte prüfen und eigene Werte setzen.'),
      findsOneWidget,
    );
  });

  testWidgets('quick notes: a note lands in its own list, diary untouched',
      (tester) async {
    await pumpScreen(tester, const QuickNotesScreen());
    await settleUntil(
      tester,
      () => find.text('Noch keine Schnellnotizen.').evaluate().isNotEmpty,
    );

    await tester.enterText(find.byType(TextField).first, 'Milch kaufen');
    await tester.tap(find.byIcon(Icons.add));
    // Settle on the list subtitle (the field content alone would match
    // 'Milch kaufen' before the write lands).
    await settleUntil(
      tester,
      () => find.text('0× vorgelesen').evaluate().isNotEmpty,
    );
    expect(find.text('Milch kaufen'), findsWidgets);
    expect(find.text('0× vorgelesen'), findsOneWidget);
    // Nothing leaked into the diary store.
    final diaryRows =
        await tester.runAsync(() => services.db.db.query('diary_entries'));
    expect(diaryRows, isEmpty);
    final noteRows =
        await tester.runAsync(() => services.db.db.query('quick_notes'));
    expect(noteRows, hasLength(1));
  });
}
