import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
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
import 'package:liveflow/features/reader/reader_screen.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_helpers.dart';

/// Change-set 7 widget test: the reader's file import — a fake picker
/// hands over a TXT file, the book lands in the library and can be
/// opened for reading (position at the first sentence).
class _FakeFilePicker extends FilePicker {
  _FakeFilePicker(this.result);
  final FilePickerResult? result;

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
  }) async =>
      result;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  late Directory temp;
  late AppServices services;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_reader_widget_');
  });

  tearDown(() async {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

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

  testWidgets('importing a TXT file adds a readable book to the library',
      (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final bytes = Uint8List.fromList(
      utf8.encode('Der Anfang ist hier. Und es geht weiter!'),
    );
    FilePicker.platform = _FakeFilePicker(
      FilePickerResult([
        PlatformFile(name: 'geschichte.txt', size: bytes.length, bytes: bytes),
      ]),
    );

    final dataRoot = Directory(p.join(temp.path, 'data'));
    services = (await tester.runAsync(() => AppServices.bootstrap(
          dataRoot: dataRoot.path,
          dbFactory: factory,
          deviceProbe: FakeDeviceProbe(testDevice()),
          updateService: UpdateService(
            client: MockClient((request) async => http.Response('offline', 503)),
          ),
          tts: FakeTtsBackend(),
          stt: FakeSttBackend(),
        )))!;
    await tester.runAsync(() => services.settingsController.setLanguage('en'));
    addTearDown(() async {
      await tester.runAsync(() => services.shutdown());
    });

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
          home: const ReaderScreen(),
        ),
      ),
    );
    await settleUntil(
      tester,
      () => find.text('Import from file').evaluate().isNotEmpty,
    );

    await tester.tap(
      find.widgetWithText(OutlinedButton, 'Import from file'),
    );
    // The confirmation snack first (it auto-dismisses after 4 s of
    // fake time), then the library entry.
    await settleUntil(
      tester,
      () => find.textContaining('Book imported.').evaluate().isNotEmpty,
    );
    expect(find.textContaining('Book imported.'), findsOneWidget);
    await settleUntil(
      tester,
      () => find.text('geschichte').evaluate().isNotEmpty,
    );

    // The imported book opens for reading at its first sentence.
    await tester.tap(find.text('geschichte'));
    await settleUntil(
      tester,
      () => find.textContaining('Der Anfang ist hier.').evaluate().isNotEmpty,
    );
    expect(find.textContaining('Sentence 1 of 2'), findsOneWidget);
  });
}
