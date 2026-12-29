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
import 'package:liveflow/features/models/models_screen.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_helpers.dart';

/// Phase 2 widget coverage: the models screen shows the measured
/// device profile (thermal status, battery, total storage) and the
/// honest device warnings on the 8B card — below the recommended
/// 12 GB class and thermally elevated — derived from the fake probe.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_phase2_w_');
  });

  tearDown(() async {
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {}
  });

  testWidgets(
      'models screen: measured device card + 8B warnings from the probe',
      (tester) async {
    tester.view.physicalSize = const Size(900, 4200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final services = (await tester.runAsync(() => AppServices.bootstrap(
          dataRoot: p.join(temp.path, 'data'),
          dbFactory: factory,
          // 8 GB total RAM (below the 8B's 12 GB class) and a severe
          // thermal status: both warnings must show on the 8B card.
          deviceProbe: FakeDeviceProbe(testDevice(
            totalRamMb: 8192,
            availableRamMb: 5000,
            thermalStatus: 3,
          )),
          updateService: UpdateService(
            client:
                MockClient((request) async => http.Response('offline', 503)),
          ),
          tts: FakeTtsBackend(),
          stt: FakeSttBackend(),
        )))!;

    await tester.pumpWidget(
      ListenableBuilder(
        listenable: services.settingsController,
        builder: (context, _) => I18nScope(
          i18n: services.i18n,
          lang: services.settings.lang,
          child: MaterialApp(
            home: AppScope(
              services: services,
              settings: services.settings,
              child: const ModelsScreen(),
            ),
          ),
        ),
      ),
    );
    // Condition-based waiting: pump until the optional 8B card (and
    // its warnings) is built, with a hard round cap.
    final warningFinder =
        find.textContaining('less total RAM than the 12 GB class');
    for (var round = 0; round < 100 && warningFinder.evaluate().isEmpty;
        round++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(warningFinder, findsOneWidget);

    // Measured device profile on the device card.
    expect(find.text('Thermal status'), findsWidgets);
    expect(find.text('Severe'), findsWidgets);
    expect(find.text('Battery'), findsWidgets);
    expect(find.text('Total storage'), findsWidgets);
    expect(
      find.textContaining('Measured on this device just now'),
      findsWidgets,
    );

    // The 8B card carries both honest warnings; the 12 GB warning is
    // unique to it (every other model recommends less than the
    // device's 8 GB), while the thermal warning honestly applies to
    // every model on this warm device.
    expect(
      find.textContaining('less total RAM than the 12 GB class'),
      findsOneWidget,
    );
    expect(find.textContaining('already warm'), findsWidgets);

    await tester.runAsync(() => services.shutdown());
  });
}
