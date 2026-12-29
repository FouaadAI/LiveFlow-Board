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
import 'package:liveflow/core/services/scribe_pins.dart';
import 'package:liveflow/core/update/update_engine.dart';
import 'package:liveflow/features/diary/diary_screen.dart';
import 'package:liveflow/features/kids/kids_screen.dart';
import 'package:liveflow/features/scribe/scribe_screen.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_helpers.dart';

/// Abschluss-Set widget coverage: the Scribe dim rendering + mode UI
/// (A3), the diary dictation and honest similarity label (A8) and the
/// kids-lock back interception (A9). Screens are pumped directly under
/// the app's scopes with the real FFI database.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_abschluss_w_');
  });

  tearDown(() async {
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {
      // Never mask the real test error with a cleanup failure.
    }
  });

  Future<void> pumpFrames(
    WidgetTester tester, {
    int frames = 8,
    Duration step = const Duration(milliseconds: 120),
  }) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(step);
    }
  }

  Future<void> settleReal(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await tester
          .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await pumpFrames(tester, frames: 4);
    }
  }

  /// Condition-based waiting (the widget_test.dart pattern): fixed
  /// frame budgets elapse before async dialog/snackbar chains resolve
  /// on slow runners.
  Future<void> settleUntil(
    WidgetTester tester,
    bool Function() condition, {
    int maxRounds = 100,
  }) async {
    for (var i = 0; i < maxRounds; i++) {
      if (condition()) return;
      await tester
          .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await pumpFrames(tester, frames: 2);
    }
  }

  Future<AppServices> pumpScreen(
    WidgetTester tester,
    Widget screen, {
    FakeSttBackend? stt,
    void Function(AppServices services)? beforePump,
  }) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final services = (await tester.runAsync(() => AppServices.bootstrap(
          dataRoot: p.join(temp.path, 'data'),
          dbFactory: factory,
          deviceProbe: FakeDeviceProbe(testDevice()),
          updateService: UpdateService(
            client:
                MockClient((request) async => http.Response('offline', 503)),
          ),
          tts: FakeTtsBackend(),
          stt: stt ?? FakeSttBackend(),
        )))!;
    if (beforePump != null) {
      await tester.runAsync(() async => beforePump(services));
    }
    await tester.pumpWidget(
      I18nScope(
        i18n: services.i18n,
        lang: services.settings.lang,
        child: MaterialApp(
          home: AppScope(
            services: services,
            settings: services.settings,
            child: screen,
          ),
        ),
      ),
    );
    await pumpFrames(tester, frames: 3);
    await settleReal(tester);
    return services;
  }

  testWidgets('A3 scribe: dimmed pin renders faded, mode is shown and selectable',
      (tester) async {
    late ScribePin dimmed;
    final services = await pumpScreen(
      tester,
      const ScribeScreen(),
      beforePump: (s) async {
        final pins = ScribePinsService(s.db.db);
        dimmed = await pins.pinText(
          content: 'Dimmed note',
          kind: 'text',
          lang: 'en',
        );
        await pins.updateDisplayDim(dimmed.id, true);
        await pins.pinText(content: 'Bright note', kind: 'text', lang: 'en');
      },
    );
    String t(String key) => services.i18n.resolve(key, 'en');

    expect(find.text('Dimmed note'), findsOneWidget);
    expect(find.text('Bright note'), findsOneWidget);

    // The dimmed pin's text sits under an Opacity of 0.55; the bright
    // pin's does not.
    final dimOpacity = find.ancestor(
      of: find.text('Dimmed note'),
      matching: find.byWidgetPredicate(
        (w) => w is Opacity && w.opacity == 0.55,
      ),
    );
    expect(dimOpacity, findsOneWidget);
    final brightOpacity = find.ancestor(
      of: find.text('Bright note'),
      matching: find.byWidgetPredicate(
        (w) => w is Opacity && w.opacity == 0.55,
      ),
    );
    expect(brightOpacity, findsNothing);

    // The pin card names its render mode, and the editor offers the
    // mode selection plus the honestly labelled dictate button.
    expect(find.textContaining(t('scribe.mode_handwriting')), findsWidgets);
    expect(find.text(t('scribe.dictate')), findsOneWidget);
    expect(find.text(t('scribe.mode_computer')), findsOneWidget);

    await tester.runAsync(() => services.shutdown());
  });

  testWidgets('A8 diary: dictation appends STT text; similarity mode is labelled honestly',
      (tester) async {
    final stt = FakeSttBackend(nextText: 'Dictated entry');
    final services = await pumpScreen(
      tester,
      const DiaryScreen(),
      stt: stt,
    );
    String t(String key) => services.i18n.resolve(key, 'en');

    // The dictate button exists and appends the recognized text.
    expect(find.text(t('diary.dictate')), findsOneWidget);
    await tester.tap(find.text(t('diary.dictate')));
    await pumpFrames(tester);
    await settleReal(tester);
    expect(stt.listenCount, 1);
    final editor = tester.widget<TextField>(find.byType(TextField).first);
    expect(editor.controller!.text, contains('Dictated entry'));

    // The search mode is called "Similarity" (not "semantic") and the
    // hint explains the local word-part matching when selected.
    expect(find.text(t('diary.mode_similarity')), findsOneWidget);
    await tester.tap(find.text(t('diary.mode_similarity')));
    await pumpFrames(tester);
    expect(find.text(t('diary.similarity_hint')), findsOneWidget);

    await tester.runAsync(() => services.shutdown());
  });

  testWidgets('A9 kids lock: back is intercepted, wrong PIN keeps the lock, right PIN opens',
      (tester) async {
    // Engage BEFORE the pump: the PopScope reads the lock state at
    // build time (in the app, engaging happens via the screen's own
    // button, which rebuilds it the same way).
    final services = await pumpScreen(
      tester,
      const KidsScreen(),
      beforePump: (s) async {
        await s.kidsLock.setPin('1234');
        s.kidsLock.engage();
      },
    );
    String t(String key) => services.i18n.resolve(key, 'en');
    final lock = services.kidsLock;
    expect(lock.locked, isTrue);

    final dialogOk = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text(t('common.ok')),
    );
    final dialogField = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );

    // A system back press is intercepted and asks for the PIN.
    await tester.binding.handlePopRoute();
    await settleUntil(
      tester,
      () => find.text(t('kids.lock_enter_pin')).evaluate().isNotEmpty,
    );
    expect(find.text(t('kids.lock_enter_pin')), findsOneWidget);

    // Wrong PIN: dialog closes with the honest message, lock stays.
    await tester.enterText(dialogField, '0000');
    await tester.tap(dialogOk);
    await settleUntil(
      tester,
      () => find.text(t('kids.lock_wrong')).evaluate().isNotEmpty,
    );
    expect(find.text(t('kids.lock_wrong')), findsOneWidget);
    expect(lock.locked, isTrue);
    await settleUntil(
      tester,
      () => find.byType(AlertDialog).evaluate().isEmpty,
    );

    // Right PIN: the lock opens.
    await tester.binding.handlePopRoute();
    await settleUntil(
      tester,
      () => find.text(t('kids.lock_enter_pin')).evaluate().isNotEmpty,
    );
    await tester.enterText(dialogField, '1234');
    await tester.tap(dialogOk);
    await settleUntil(tester, () => !lock.locked);
    expect(lock.locked, isFalse);

    await tester.runAsync(() => services.shutdown());
  });
}
