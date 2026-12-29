// Change-set 8 widget tests: the caption bar during speech, the
// blind-first mode's visible + spoken effects, the senior start
// screen (start depends on the setting; medication confirmation is
// the real flow), the composed briefing screen, and the settings
// backup export/import round trip through the real UI.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liveflow/app.dart';
import 'package:liveflow/core/device/device_probe.dart';
import 'package:liveflow/core/runtime/voice_pipeline.dart';
import 'package:liveflow/core/services/app_services.dart';
import 'package:liveflow/core/services/senior_mode.dart';
import 'package:liveflow/core/update/update_engine.dart';
import 'package:liveflow/features/home/home_screen.dart';
import 'package:liveflow/features/senior/senior_home_screen.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_helpers.dart';

/// A TTS backend whose speak() parks until the test releases it, so
/// the caption bar can be observed mid-utterance. Implements the
/// utterance-reporter surface exactly like the production backends.
class GatedTtsBackend implements TtsBackend, TtsUtteranceReporter {
  final List<String> spoken = [];
  Completer<void>? _gate;

  @override
  void Function(String text)? onSpeakStart;

  @override
  void Function(String text)? onSpeakEnd;

  @override
  Future<void> speak(String text, {String? lang}) async {
    spoken.add(text);
    onSpeakStart?.call(text);
    _gate = Completer<void>();
    try {
      await _gate!.future;
    } finally {
      onSpeakEnd?.call(text);
    }
  }

  void release() {
    final gate = _gate;
    if (gate != null && !gate.isCompleted) gate.complete();
  }

  @override
  Future<void> stop() async => release();

  @override
  void setRateFactor(double factor) {}
}

/// File picker double for the backup flow: captures the export bytes
/// and serves them back as the import file.
class BackupFilePicker extends FilePicker {
  Uint8List? savedBytes;
  String? savedName;
  PlatformFile? importFile;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    final file = importFile;
    return file == null ? null : FilePickerResult([file]);
  }

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async {
    savedBytes = bytes;
    savedName = fileName;
    return '/tmp/$fileName';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_cs8_widget_');
  });

  tearDown(() async {
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {}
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
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)));
      await pumpFrames(tester, frames: 4);
    }
  }

  Future<AppServices> pumpApp(
    WidgetTester tester, {
    TtsBackend? tts,
    bool seniorMode = false,
    Future<void> Function(AppServices services)? seed,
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
    await tester.runAsync(() async {
      await services.settingsController.update(services.settings.copyWith(
        onboardingDone: true,
        seniorMode: seniorMode,
      ));
      if (seed != null) await seed(services);
    });
    await tester.pumpWidget(LiveFlowApp(services: services));
    await pumpFrames(tester, frames: 3);
    await settleReal(tester);
    return services;
  }

  Future<void> shutdownApp(WidgetTester tester, AppServices services) async {
    await tester.runAsync(() => services.mushafPlayer.stop());
    await tester.runAsync(() => services.lifecycle.unloadAll());
    await tester.runAsync(() => services.db.checkpoint());
    await tester.runAsync(() => services.db.close());
  }

  testWidgets('captions on: the spoken text is visible while speaking '
      'and clears when the utterance ends', (tester) async {
    final tts = GatedTtsBackend();
    final services = await pumpApp(tester, tts: tts);
    expect(services.settings.captionsEnabled, isTrue);

    final speaking = services.tts.speak('Caption probe line', lang: 'en');
    await pumpFrames(tester);
    expect(find.text('Caption probe line'), findsOneWidget);
    expect(find.byType(CaptionBar), findsOneWidget);

    tts.release();
    await speaking;
    await pumpFrames(tester);
    expect(find.text('Caption probe line'), findsNothing);
    await shutdownApp(tester, services);
  });

  testWidgets('captions off: no caption bar during speech', (tester) async {
    final tts = GatedTtsBackend();
    final services = await pumpApp(tester, tts: tts);
    await tester.runAsync(
        () => services.settingsController.setCaptions(false));
    await pumpFrames(tester);

    final speaking = services.tts.speak('Untitled speech', lang: 'en');
    await pumpFrames(tester);
    expect(find.byType(CaptionBar), findsNothing);
    expect(find.text('Untitled speech'), findsNothing);

    tts.release();
    await speaking;
    await shutdownApp(tester, services);
  });

  testWidgets('blind mode: larger text scale, larger targets and '
      'spoken module announcements', (tester) async {
    final tts = FakeTtsBackend();
    final services = await pumpApp(tester, tts: tts);
    String t(String key) => services.i18n.resolve(key, 'en');

    double scaleOf() {
      final element = tester.element(find.byType(HomeScreen));
      return MediaQuery.of(element).textScaler.scale(16);
    }

    ThemeData themeOf() =>
        Theme.of(tester.element(find.byType(HomeScreen)));

    expect(scaleOf(), 16.0);
    await tester.runAsync(
        () => services.settingsController.setBlindMode(true));
    await pumpFrames(tester);
    expect(scaleOf(), closeTo(19.2, 0.01),
        reason: 'font scale x blind boost 1.2');
    final iconButtonMin = themeOf()
        .iconButtonTheme
        .style
        ?.minimumSize
        ?.resolve(<WidgetState>{});
    expect(iconButtonMin, const Size(56, 56));

    // Opening a module announces its title through the shared TTS.
    await tester.scrollUntilVisible(
      find.text(t('recipes.title')).first,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await pumpFrames(tester);
    await tester.tap(find.text(t('recipes.title')).first);
    await pumpFrames(tester);
    await settleReal(tester);
    expect(tts.spoken, contains(t('recipes.title')));
    await shutdownApp(tester, services);
  });

  testWidgets('blind mode off: module openings stay silent', (tester) async {
    final tts = FakeTtsBackend();
    final services = await pumpApp(tester, tts: tts);
    String t(String key) => services.i18n.resolve(key, 'en');

    await tester.scrollUntilVisible(
      find.text(t('recipes.title')).first,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await pumpFrames(tester);
    await tester.tap(find.text(t('recipes.title')).first);
    await pumpFrames(tester);
    await settleReal(tester);
    expect(tts.spoken, isEmpty);
    await shutdownApp(tester, services);
  });

  testWidgets('senior mode on: the app starts on the senior home',
      (tester) async {
    final services = await pumpApp(tester, seniorMode: true);
    expect(find.byType(SeniorHomeScreen), findsOneWidget);
    expect(find.byType(HomeScreen), findsNothing);
    await shutdownApp(tester, services);
  });

  testWidgets('senior mode off: the app starts on the normal home',
      (tester) async {
    final services = await pumpApp(tester);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.byType(SeniorHomeScreen), findsNothing);
    await shutdownApp(tester, services);
  });

  testWidgets('senior home: a due medication is confirmed through the '
      'real flow (plan + health log)', (tester) async {
    final services = await pumpApp(
      tester,
      seniorMode: true,
      seed: (services) async {
        final senior = SeniorModeService(
          read: services.db.getUpdateState,
          write: services.db.setUpdateState,
        );
        await senior.load();
        await senior.addMedication('Aspirin', 0);
      },
    );
    String t(String key, [Map<String, String>? args]) =>
        services.i18n.resolve(key, 'en', args: args);

    expect(find.textContaining('Aspirin'), findsWidgets);
    final confirm = find.widgetWithText(FilledButton, t('senior.med_confirm'));
    expect(confirm, findsOneWidget);
    await tester.tap(confirm);
    await pumpFrames(tester);
    await settleReal(tester);

    // The confirmation snackbar names the med...
    expect(
      find.text(t('senior.med_confirmed', {'name': 'Aspirin'})),
      findsOneWidget,
    );
    // ...the plan persisted the confirmation for today...
    final check = await tester.runAsync(() async {
      final senior = SeniorModeService(
        read: services.db.getUpdateState,
        write: services.db.setUpdateState,
      );
      await senior.load();
      final logs = await services.db.db.query(
        'health_logs',
        where: 'log_type = ?',
        whereArgs: ['medication'],
      );
      return (senior.medications.single.lastConfirmedDay, logs.length);
    });
    expect(check!.$1, SeniorModeService.dayKey(DateTime.now()));
    expect(check.$2, 1);
    // ...and the card switched to the confirmed state.
    expect(find.text(t('senior.med_confirmed_today')), findsOneWidget);
    await shutdownApp(tester, services);
  });

  testWidgets('briefing screen composes the real day: next prayer, '
      'today\u2019s event, open task, due medication — and speaks it',
      (tester) async {
    final fakeTts = FakeTtsBackend();
    final now = DateTime.now();
    final services = await pumpApp(
      tester,
      tts: fakeTts,
      seed: (services) async {
        await services.db.addCalendarEvent(
          title: 'Dentist',
          startAt: DateTime(now.year, now.month, now.day, 9, 15),
        );
        await services.db.addTask(title: 'Buy milk');
        final senior = SeniorModeService(
          read: services.db.getUpdateState,
          write: services.db.setUpdateState,
        );
        await senior.load();
        await senior.addMedication('Aspirin', 0);
      },
    );
    String t(String key) => services.i18n.resolve(key, 'en');

    // The home tile for the briefing carries the 'briefing.today'
    // label ("Today"), not the screen title.
    await tester.scrollUntilVisible(
      find.text(t('briefing.today')).first,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await pumpFrames(tester);
    await tester.tap(find.text(t('briefing.today')).first);
    await pumpFrames(tester);
    await settleReal(tester);

    // The composed summary shows the real facts of the day.
    expect(find.textContaining('Dentist'), findsWidgets);
    expect(find.text('1 open tasks'), findsOneWidget);
    expect(find.text('Medication due: Aspirin'), findsOneWidget);
    // No invented weather, no leftover static placeholder line.
    expect(find.text(t('briefing.weather_offline')), findsNothing);

    // Read-aloud speaks exactly the composed briefing.
    final listen =
        find.widgetWithText(FilledButton, t('briefing.listen'));
    await tester.scrollUntilVisible(
      listen,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await pumpFrames(tester);
    await tester.tap(listen);
    await pumpFrames(tester);
    await settleReal(tester);
    expect(fakeTts.spoken, hasLength(1));
    expect(fakeTts.spoken.single, contains('Dentist'));
    expect(fakeTts.spoken.single, contains('Aspirin'));
    expect(fakeTts.spoken.single, contains('1 open tasks'));
    await shutdownApp(tester, services);
  });

  testWidgets('settings backup: export captures a valid archive and '
      'the import dialog restores a deleted entry via merge',
      (tester) async {
    final picker = BackupFilePicker();
    FilePicker.platform = picker;
    final services = await pumpApp(
      tester,
      seed: (services) async {
        await services.db.db.insert('diary_entries', {
          'lang_code': 'en',
          'content': 'Backup probe entry',
          'created_at': '2026-12-29T08:00:00.000Z',
        });
      },
    );
    String t(String key, [Map<String, String>? args]) =>
        services.i18n.resolve(key, 'en', args: args);

    // Go to the settings tab.
    await tester.tap(find.text(t('nav.settings')));
    await pumpFrames(tester);
    await settleReal(tester);

    // Export.
    final exportButton =
        find.widgetWithText(FilledButton, t('backup.export'));
    await tester.scrollUntilVisible(
      exportButton,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await pumpFrames(tester);
    await tester.tap(exportButton);
    await pumpFrames(tester);
    await settleReal(tester);
    expect(picker.savedBytes, isNotNull);
    expect(picker.savedName, startsWith('liveflow-backup-'));
    expect(find.text(t('backup.export_done')), findsOneWidget);
    final inspection = await tester.runAsync(
        () async => services.inspectUserBackup(picker.savedBytes!));
    expect(inspection!.totalRows, greaterThan(0));

    // Delete the probe entry: the merge import must bring it back.
    await tester.runAsync(() => services.db.db.delete(
          'diary_entries',
          where: 'content = ?',
          whereArgs: ['Backup probe entry'],
        ));
    picker.importFile = PlatformFile(
      name: picker.savedName!,
      size: picker.savedBytes!.length,
      bytes: picker.savedBytes,
    );

    final importButton =
        find.widgetWithText(OutlinedButton, t('backup.import'));
    await tester.scrollUntilVisible(
      importButton,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await pumpFrames(tester);
    await tester.tap(importButton);
    await pumpFrames(tester);
    await settleReal(tester);

    // The choice dialog shows what the file holds; merge is chosen.
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text(t('backup.merge')));
    await pumpFrames(tester);
    await settleReal(tester);

    // The report snackbar names the merge outcome (exact per-table
    // counts are asserted in the unit tests; here the visible result
    // and the restored row are the proof).
    expect(find.textContaining('Import done:'), findsOneWidget);
    final restored = await tester.runAsync(() => services.db.db.query(
          'diary_entries',
          where: 'content = ?',
          whereArgs: ['Backup probe entry'],
        ));
    expect(restored, hasLength(1));
    await shutdownApp(tester, services);
  });
}
