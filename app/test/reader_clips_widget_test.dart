import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liveflow/app.dart';
import 'package:liveflow/core/device/device_probe.dart';
import 'package:liveflow/core/runtime/voice_pipeline.dart';
import 'package:liveflow/core/services/app_services.dart';
import 'package:liveflow/core/services/diary_service.dart';
import 'package:liveflow/core/services/reader_service.dart';
import 'package:liveflow/core/update/update_engine.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_helpers.dart';

/// Widget coverage for the Reader clips UI + read-aloud TTS wiring and
/// the Diary summarize -> spokenSummary TTS wiring, using the same
/// bootstrap harness as `widget_test.dart` (real FFI database, fake TTS).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_reader_widget_');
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

  Future<AppServices> pumpApp(
    WidgetTester tester, {
    FakeTtsBackend? tts,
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
          tts: tts ?? FakeTtsBackend(),
          stt: FakeSttBackend(),
        )))!;
    if (beforePump != null) {
      await tester.runAsync(() async => beforePump(services));
    }
    await tester.pumpWidget(LiveFlowApp(services: services));
    await pumpFrames(tester, frames: 3);
    await settleReal(tester);
    return services;
  }

  Future<void> shutdownApp(WidgetTester tester, AppServices services) async {
    await tester.runAsync(() => services.shutdown());
  }

  testWidgets('clips list renders, opening a clip shows its sentence and '
      'read-aloud speaks it via TTS', (tester) async {
    final tts = FakeTtsBackend();
    late int clipId;
    final services = await pumpApp(
      tester,
      tts: tts,
      beforePump: (s) async {
        await s.settingsController
            .update(s.settings.copyWith(onboardingDone: true));
        clipId = await ReaderService(s.db).addClip(
          title: 'Widget Clip',
          fullText: 'First clip sentence. Second clip sentence!',
          sourceLabel: 'paste',
        );
      },
    );
    String t(String key, [Map<String, String>? args]) =>
        services.i18n.resolve(key, 'en', args: args);

    // Home -> Reader module (the tile sits below the fold: scroll first).
    await tester.scrollUntilVisible(
      find.text(t('reader.title')).first,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await pumpFrames(tester);
    await tester.tap(find.text(t('reader.title')).first);
    await pumpFrames(tester);
    await settleReal(tester);

    // The clips section lists the stored clip.
    expect(find.text(t('reader.clips')), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Widget Clip'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await pumpFrames(tester);
    expect(find.text('Widget Clip'), findsOneWidget);

    // Opening the clip shows its current (first) sentence.
    await tester.tap(find.text('Widget Clip'));
    await pumpFrames(tester);
    await settleReal(tester);
    expect(find.text('First clip sentence.'), findsWidgets);
    expect(
      find.text(t('reader.sentence_of', {'current': '1', 'total': '2'})),
      findsWidgets,
    );

    // Read-aloud stops current speech, then speaks the current sentence.
    await tester.tap(find.text(t('reader.read_aloud')));
    await pumpFrames(tester);
    await settleReal(tester);
    expect(tts.stopCount, greaterThanOrEqualTo(1));
    expect(tts.spoken, ['First clip sentence.']);

    // Tapping a sentence in the expandable list jumps and persists.
    await tester.tap(find.text(t('reader.sentences')));
    await pumpFrames(tester);
    await tester.tap(find.text('Second clip sentence!'));
    await pumpFrames(tester);
    await settleReal(tester);
    final clip =
        await tester.runAsync(() => ReaderService(services.db).getClip(clipId));
    expect(clip!.currentSentence, 1);
    expect(
      find.text(t('reader.sentence_of', {'current': '2', 'total': '2'})),
      findsWidgets,
    );

    await shutdownApp(tester, services);
  });

  testWidgets('book reading view read-aloud speaks the current sentence',
      (tester) async {
    final tts = FakeTtsBackend();
    final services = await pumpApp(
      tester,
      tts: tts,
      beforePump: (s) async {
        await s.settingsController
            .update(s.settings.copyWith(onboardingDone: true));
        final reader = ReaderService(s.db);
        final bookId =
            await reader.addBook(title: 'Widget Book', author: 'Author');
        await reader.importSentences(
          bookId,
          0,
          'Alpha sentence. Beta sentence.',
        );
      },
    );
    String t(String key, [Map<String, String>? args]) =>
        services.i18n.resolve(key, 'en', args: args);

    await tester.scrollUntilVisible(
      find.text(t('reader.title')).first,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await pumpFrames(tester);
    await tester.tap(find.text(t('reader.title')).first);
    await pumpFrames(tester);
    await settleReal(tester);
    await tester.scrollUntilVisible(
      find.text('Widget Book'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await pumpFrames(tester);
    await tester.tap(find.text('Widget Book'));
    await pumpFrames(tester);
    await settleReal(tester);
    expect(find.text('Alpha sentence.'), findsOneWidget);

    await tester.tap(find.text(t('reader.read_aloud')));
    await pumpFrames(tester);
    await settleReal(tester);
    expect(tts.spoken, ['Alpha sentence.']);

    await shutdownApp(tester, services);
  });

  testWidgets('diary summarize speaks the spokenSummary via TTS',
      (tester) async {
    final tts = FakeTtsBackend();
    const content =
        'First short sentence. A much longer second sentence with many '
        'words inside it here.';
    final services = await pumpApp(
      tester,
      tts: tts,
      beforePump: (s) async {
        await s.settingsController
            .update(s.settings.copyWith(onboardingDone: true));
        await DiaryService(s.db.db).addEntry(
          langCode: 'en',
          textDir: 'ltr',
          content: content,
          sourceType: 'keyboard',
        );
      },
    );
    String t(String key, [Map<String, String>? args]) =>
        services.i18n.resolve(key, 'en', args: args);

    await tester.tap(find.text(t('diary.title')).first);
    await pumpFrames(tester);
    await settleReal(tester);

    // Open the entry detail sheet and summarize.
    await tester.tap(find.text(content).first);
    await pumpFrames(tester);
    await settleReal(tester);
    final summarize = find.text(t('diary.summarize'));
    await tester.ensureVisible(summarize);
    await pumpFrames(tester);
    await tester.tap(summarize);
    await pumpFrames(tester);
    await settleReal(tester);

    // The spoken summary (DiaryService.summarize's spokenSummary) was
    // announced through the TTS backend, without blocking the UI.
    expect(tts.spoken, hasLength(1));
    expect(
      tts.spoken.single,
      'Zusammenfassung: First short sentence. A much longer second '
      'sentence with many words inside it here.',
    );
    // The listen affordance is now visible on the summary result.
    expect(find.text(t('diary.listen')), findsOneWidget);

    await shutdownApp(tester, services);
  });
}
