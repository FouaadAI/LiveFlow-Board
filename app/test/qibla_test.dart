import 'dart:async';
import 'dart:convert';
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
import 'package:liveflow/core/services/prayer_service.dart';
import 'package:liveflow/core/services/qibla.dart';
import 'package:liveflow/core/update/update_engine.dart';
import 'package:liveflow/features/prayer/qibla_screen.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_helpers.dart';

/// Recording TTS (language matters: the Qibla state sentence must be
/// spoken in the app language).
class _RecordingTtsBackend implements TtsBackend {
  final List<({String text, String? lang})> calls = [];

  @override
  Future<void> speak(String text, {String? lang}) async {
    calls.add((text: text, lang: lang));
  }

  @override
  Future<void> stop() async {}

  @override
  void setRateFactor(double factor) {}
}

/// Scriptable compass port: permission, fix, sensor and the heading
/// stream are set per test.
class _FakeCompassPort implements CompassPort {
  bool permission = false;
  bool sensor = false;
  LocationFix? fix;
  Stream<CompassReading>? stream;
  bool grantOnRequest = false;

  @override
  Future<bool> compassAvailable() async => sensor;

  @override
  Future<bool> hasLocationPermission() async => permission;

  @override
  Future<bool> requestLocationPermission() async {
    if (grantOnRequest) permission = true;
    return permission;
  }

  @override
  Future<LocationFix?> lastKnownFix() async => fix;

  @override
  Stream<CompassReading> headings({double? latitude, double? longitude}) =>
      stream ?? const Stream.empty();
}

void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;
  late _RecordingTtsBackend tts;
  late _FakeCompassPort compass;
  late AppServices services;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_qibla_');
    tts = _RecordingTtsBackend();
    compass = _FakeCompassPort();
  });

  tearDown(() async {
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<void> settleUntil(
    WidgetTester tester,
    bool Function() condition,
  ) async {
    for (var i = 0; i < 30; i++) {
      if (condition()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> bootstrapAndPump(
    WidgetTester tester, {
    String lang = 'en',
    bool savedBerlin = false,
  }) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final dataRoot = Directory(p.join(temp.path, 'data'));
    services = (await tester.runAsync(() => AppServices.bootstrap(
          dataRoot: dataRoot.path,
          dbFactory: factory,
          deviceProbe: FakeDeviceProbe(testDevice()),
          updateService: UpdateService(
            client: MockClient((request) async => http.Response('x', 503)),
          ),
          tts: tts,
          stt: FakeSttBackend(),
          compass: compass,
        )))!;
    if (savedBerlin) {
      await tester.runAsync(() => services.db.setUpdateState(
            'prayer.settings',
            jsonEncode(const UserPrayerSettings(
              latitude: 52.5244,
              longitude: 13.4105,
              cityName: 'Berlin',
            ).toJson()),
          ));
    }
    await tester.runAsync(() => services.settingsController.setLanguage(lang));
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
            child: const QiblaScreen(),
          ),
        ),
      ),
    );
  }

  group('QiblaCalculator (golden values)', () {
    test('Berlin, Damascus, New York, Jakarta match the reference '
        'Great-Circle computation', () {
      final berlin = QiblaCalculator.compute(52.5244, 13.4105);
      expect(berlin.bearingDeg, closeTo(136.70, 0.15));
      expect(berlin.distanceKm, closeTo(4130.3, 2));
      final damascus = QiblaCalculator.compute(33.5102, 36.2913);
      expect(damascus.bearingDeg, closeTo(164.60, 0.15));
      expect(damascus.distanceKm, closeTo(1388.3, 2));
      final newYork = QiblaCalculator.compute(40.7128, -74.0060);
      expect(newYork.bearingDeg, closeTo(58.48, 0.15));
      expect(newYork.distanceKm, closeTo(10306.3, 3));
      final jakarta = QiblaCalculator.compute(-6.2, 106.8);
      expect(jakarta.bearingDeg, closeTo(295.16, 0.15));
      expect(jakarta.distanceKm, closeTo(7915.1, 3));
    });

    test('bearing is always normalized to 0..360', () {
      for (final (lat, lon) in [(0.0, 0.0), (-33.8, 151.2), (64.1, -21.9)]) {
        final result = QiblaCalculator.compute(lat, lon);
        expect(result.bearingDeg, inInclusiveRange(0, 360));
        expect(result.distanceKm, greaterThan(0));
      }
    });
  });

  testWidgets('no permission and no saved place: honest empty state, '
      'no preset direction is shown', (tester) async {
    await bootstrapAndPump(tester);
    await settleUntil(
      tester,
      () => find.textContaining('No location is set').evaluate().isNotEmpty,
    );
    expect(find.text('No location set'), findsOneWidget);
    expect(find.text('Allow location'), findsOneWidget);
    // The Berlin preset bearing must NOT appear as the user's Qibla.
    expect(find.textContaining('Qibla direction:'), findsNothing);
  });

  testWidgets('saved coordinates without a sensor: static guide value '
      'with the honest notice, spoken in the app language', (tester) async {
    compass.sensor = false;
    await bootstrapAndPump(tester, savedBerlin: true);
    await settleUntil(
      tester,
      () => find.textContaining('Qibla direction:').evaluate().isNotEmpty,
    );
    expect(find.text('Qibla direction: 137°'), findsOneWidget);
    expect(find.textContaining('Static guide value'), findsOneWidget);
    await tester.tap(find.text('Read aloud'));
    await tester.pump();
    expect(tts.calls, isNotEmpty);
    expect(tts.calls.last.lang, 'en');
    expect(tts.calls.last.text, contains('137'));
    expect(tts.calls.last.text, contains('No live location or compass'));
  });

  testWidgets('live compass: heading stream drives the needle, aligned '
      'state is shown, disturbance shows the calibration notice',
      (tester) async {
    compass.sensor = true;
    final controller = StreamController<CompassReading>();
    compass.stream = controller.stream;
    addTearDown(controller.close);
    await bootstrapAndPump(tester, savedBerlin: true);
    await settleUntil(
      tester,
      () => find.textContaining('Live compass').evaluate().isNotEmpty,
    );
    expect(find.textContaining('saved coordinates'), findsWidgets);
    await tester.runAsync(() async {
      controller.add(CompassReading(
        headingDeg: 136.7,
        trueNorth: true,
        accuracy: CompassAccuracy.high,
        at: DateTime.now(),
      ));
    });
    await settleUntil(
      tester,
      () => find.text('You are facing the Qibla.').evaluate().isNotEmpty,
    );
    expect(find.text('Your heading: 137°'), findsOneWidget);
    await tester.runAsync(() async {
      controller.add(CompassReading(
        headingDeg: 90,
        trueNorth: true,
        accuracy: CompassAccuracy.low,
        at: DateTime.now(),
      ));
    });
    await settleUntil(
      tester,
      () => find.textContaining('figure eight').evaluate().isNotEmpty,
    );
    expect(find.textContaining('Compass disturbed'), findsOneWidget);
  });

  testWidgets('GPS fix without a sensor: static value with the fix age',
      (tester) async {
    compass.permission = true;
    compass.sensor = false;
    compass.fix = LocationFix(
      latitude: 52.5244,
      longitude: 13.4105,
      accuracyMeters: 12,
      at: DateTime.now().subtract(const Duration(minutes: 25)),
    );
    await bootstrapAndPump(tester);
    await settleUntil(
      tester,
      () => find.textContaining('Qibla direction:').evaluate().isNotEmpty,
    );
    expect(find.textContaining('Compass sensor not available'),
        findsOneWidget);
    expect(find.textContaining('25 min ago'), findsOneWidget);
  });

  testWidgets('German UI: the static notice and the spoken sentence are '
      'German (no English fallback)', (tester) async {
    compass.sensor = false;
    await bootstrapAndPump(tester, lang: 'de', savedBerlin: true);
    await settleUntil(
      tester,
      () => find.textContaining('Statischer Richtwert').evaluate().isNotEmpty,
    );
    await tester.tap(find.text('Vorlesen'));
    await tester.pump();
    expect(tts.calls.last.lang, 'de');
    expect(tts.calls.last.text, contains('Grad'));
    expect(tts.calls.last.text, contains('Kein Live-Standort'));
  });
}
