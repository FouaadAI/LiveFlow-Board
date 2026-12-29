import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liveflow/app.dart';
import 'package:liveflow/core/device/device_probe.dart';
import 'package:liveflow/core/download/pack_manifest.dart';
import 'package:liveflow/core/runtime/voice_pipeline.dart';
import 'package:liveflow/core/services/app_services.dart';
import 'package:liveflow/core/services/notification_scheduler.dart';
import 'package:liveflow/core/update/update_engine.dart';
import 'package:liveflow/features/common/widgets.dart';
import 'package:liveflow/features/voice/voice_sheet.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_helpers.dart';

/// In-memory notification backend (scheduler change-set): the real
/// plugin backend cannot initialize in the test environment (no
/// platform implementation is registered), so — like the TTS/STT
/// fakes — widget tests inject this and exercise the real scheduler
/// and timers above it.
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
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_widget_');
  });

  tearDown(() async {
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {
      // A failed test may leave the database open; never mask the real error.
    }
  });

  /// Pumps a fixed number of frames. `pumpAndSettle` cannot be used once the
  /// shell is visible because the offstage storage tab shows a progress
  /// spinner (and other tabs may too) which would schedule frames forever.
  Future<void> pumpFrames(
    WidgetTester tester, {
    int frames = 8,
    Duration step = const Duration(milliseconds: 120),
  }) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(step);
    }
  }

  /// Lets real async work (sqflite FFI / HTTP) finish, then rebuilds frames.
  Future<void> settleReal(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await pumpFrames(tester, frames: 4);
    }
  }

  /// Waits until [condition] holds, letting real async work progress between
  /// frames. Unlike [settleReal]'s fixed time budget this is independent of
  /// machine speed: `SettingsController.update` notifies listeners only after
  /// the settings write has been persisted, and that FFI write takes much
  /// longer on a loaded CI runner than locally — a fixed budget elapsed
  /// before the rebuild there (CI failure at the German onboarding title,
  /// while `services.settings.lang` was already 'de').
  Future<void> settleUntil(
    WidgetTester tester,
    bool Function() condition, {
    int maxRounds = 100,
  }) async {
    for (var i = 0; i < maxRounds; i++) {
      if (condition()) return;
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await pumpFrames(tester, frames: 2);
    }
  }

  Future<AppServices> pumpApp(
    WidgetTester tester, {
    DeviceSpecs? specs,
    FakeTtsBackend? tts,
    FakeSttBackend? stt,
    http.Client? httpClient,
    void Function(AppServices services)? beforePump,
  }) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final services = (await tester.runAsync(() => AppServices.bootstrap(
          dataRoot: p.join(temp.path, 'data'),
          dbFactory: factory,
          deviceProbe: FakeDeviceProbe(specs ?? testDevice()),
          updateService: UpdateService(
            client: httpClient ?? MockClient((request) async => http.Response('offline', 503)),
          ),
          tts: tts ?? FakeTtsBackend(),
          stt: stt ?? FakeSttBackend(),
          notificationBackend: _FakeNotificationBackend(),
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

  testWidgets('onboarding walks through all steps offline and persists completion', (tester) async {
    final services = await pumpApp(tester);
    final i18n = services.i18n;
    String t(String key, [Map<String, String>? args]) =>
        i18n.resolve(key, services.settings.lang, args: args);

    // Step 1: language selection (English default).
    expect(find.text('Welcome to LiveFlow'), findsOneWidget);
    expect(find.text(t('onboarding.step', {'current': '1', 'total': '5'})), findsOneWidget);
    expect(find.text('Deutsch'), findsOneWidget);
    expect(find.text('العربية'), findsOneWidget);

    await tester.tap(find.text('Deutsch'));
    // The UI rebuild waits for the persisted settings change (see
    // settleUntil); a fixed settle budget is too short on slow runners.
    await settleUntil(tester, () => find.text('Willkommen bei LiveFlow').evaluate().isNotEmpty);
    expect(services.settings.lang, 'de');
    expect(find.text('Willkommen bei LiveFlow'), findsOneWidget);
    expect(find.text('Schritt 1 von 5'), findsOneWidget);
    // The selected language is persisted immediately.
    final persisted = await tester.runAsync(() => services.db.loadSettings());
    expect(persisted!['lang'], 'de');

    // Step 2: theme + font scale.
    await tester.tap(find.text('Weiter'));
    await pumpFrames(tester);
    expect(find.text('Wähle Design und Schriftgröße'), findsOneWidget);
    await tester.tap(find.text('Dunkel'));
    await settleReal(tester);
    await tester.tap(find.text('Groß'));
    await settleReal(tester);
    expect(services.settings.themeMode, 'dark');
    expect(services.settings.fontScale, 'large');

    // Step 3: blind-first + accessibility switches.
    await tester.tap(find.text('Weiter'));
    await pumpFrames(tester);
    expect(find.text('Barrierefreiheit'), findsOneWidget);
    await tester.tap(find.text('Blind-First-Modus aktivieren?'));
    await settleReal(tester);
    expect(services.settings.blindMode, isTrue);

    // Back navigation works.
    await tester.tap(find.text('Zurück'));
    await pumpFrames(tester);
    expect(find.text('Wähle Design und Schriftgröße'), findsOneWidget);
    await tester.tap(find.text('Weiter'));
    await pumpFrames(tester);

    // Step 4: the language-pack proposal (A11). Suggestions appear
    // with reasons; nothing is installed without the explicit button,
    // and the walk continues without installing.
    await tester.tap(find.text('Weiter'));
    await pumpFrames(tester);
    await settleUntil(
      tester,
      () => find.text(t('onboarding.packs_title')).evaluate().isNotEmpty,
    );
    expect(find.text(t('onboarding.packs_note')), findsOneWidget);

    // Step 5: finish.
    await tester.tap(find.text('Weiter'));
    await pumpFrames(tester);
    expect(find.text('Einrichtung fertig. Willkommen bei LiveFlow.'), findsOneWidget);
    await tester.tap(find.text('Einrichtung abschließen'));
    // Showing the shell likewise waits for the persisted onboarding flag.
    await settleUntil(tester, () => find.text('Guten Tag').evaluate().isNotEmpty);

    expect(services.settings.onboardingDone, isTrue);
    final saved = await tester.runAsync(() => services.db.loadSettings());
    expect(saved!['onboarding_done'], 'true');
    expect(saved['lang'], 'de');

    // The shell is now visible with localized navigation and home screen.
    expect(find.text('Guten Tag'), findsOneWidget);
    final nav = find.byType(NavigationBar);
    for (final label in ['Start', 'Modelle', 'Updates', 'Speicher', 'Einstellungen']) {
      expect(find.descendant(of: nav, matching: find.text(label)), findsOneWidget);
    }
    expect(find.text('Offline-first. Privat. 40 Sprachen.'), findsOneWidget);

    await shutdownApp(tester, services);
  });

  testWidgets('Arabic renders right-to-left with dark theme and large font scale', (tester) async {
    final services = await pumpApp(
      tester,
      beforePump: (s) async {
        await s.settingsController.update(s.settings.copyWith(
              onboardingDone: true,
              lang: 'ar',
              themeMode: 'dark',
              fontScale: 'large',
            ));
      },
    );
    final scaffold = tester.element(find.byType(Scaffold).first);
    expect(Directionality.of(scaffold), TextDirection.rtl);
    expect(Theme.of(scaffold).brightness, Brightness.dark);
    final media = MediaQuery.of(scaffold);
    expect(media.textScaler.scale(10), closeTo(12, 0.001));
    // Navigation labels are translated to Arabic.
    final nav = find.byType(NavigationBar);
    expect(find.descendant(of: nav, matching: find.text('الرئيسية')), findsOneWidget);
    expect(find.descendant(of: nav, matching: find.text('النماذج')), findsOneWidget);
    // The greeting is translated to Arabic as well (full 40-language table).
    expect(find.text(services.i18n.resolve('home.greeting', 'ar')), findsOneWidget);

    // Language + RTL metadata is shown in Settings.
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await pumpFrames(tester);
    expect(find.textContaining('العربية (ar)'), findsOneWidget);
    expect(find.textContaining(services.i18n.resolve('common.rtl', 'ar')), findsOneWidget);

    await shutdownApp(tester, services);
  });

  testWidgets('models tab shows traffic lights and local fallback suggestions (no cloud path exists)',
      (tester) async {
    final services = await pumpApp(
      tester,
      specs: testDevice(totalRamMb: 8192, availableRamMb: 1300, freeStorageMb: 20000),
      beforePump: (s) async {
        await s.settingsController.update(s.settings.copyWith(onboardingDone: true, lang: 'de'));
      },
    );
    // Fitting models now carry a download action, which makes their cards
    // taller; give the list a taller viewport so all cards stay built for
    // the widget counts below.
    tester.view.physicalSize = const Size(900, 4200);
    await pumpFrames(tester);
    final i18n = services.i18n;
    String t(String key, [Map<String, String>? args]) =>
        i18n.resolve(key, 'de', args: args);

    await tester.tap(find.byIcon(Icons.memory_outlined));
    await pumpFrames(tester);
    expect(find.text('Lokale KI-Modelle'), findsOneWidget);

    // Qwen 0.8B is "tight" (yellow), the larger models are blocked (red) —
    // including the 8B model in the optional section below the line-up.
    expect(find.text(t('models.tight')), findsOneWidget);
    expect(find.text(t('models.blocked')), findsNWidgets(4));
    // The one fitting direct-download model (Qwen 0.8B) offers its download;
    // blocked models and the pack-delivered Gemma do not.
    expect(find.text(t('models.download')), findsOneWidget);
    expect(find.text(t('models.filter_fit')), findsOneWidget);
    expect(find.text('Gemma 4 E2B'), findsOneWidget);
    expect(find.text('Qwen 3.5 4B'), findsOneWidget);
    expect(find.text(t('models.optional_title')), findsOneWidget);
    expect(find.text(t('models.optional_subtitle')), findsOneWidget);
    expect(find.text('Qwen 3 8B'), findsOneWidget);
    // Fallback suggestion: Qwen 0.8B is the largest fitting alternative for Gemma.
    expect(
      find.text(t('models.suggestion_model', {'model': 'Qwen 3.5 0.8B'})),
      findsWidgets,
    );
    // There is no cloud fallback anywhere (A2): pack-delivered models
    // that are not installed route to the Updates/packs flow instead.
    expect(find.text(t('models.install_via_updates')), findsWidgets);

    // "Fits my device" hides the blocked models.
    await tester.tap(find.text(t('models.filter_fit')));
    await pumpFrames(tester);
    expect(find.text('Qwen 3.5 0.8B'), findsOneWidget);
    expect(find.text('Gemma 4 E2B'), findsNothing);
    expect(find.text('Qwen 3.5 4B'), findsNothing);
    expect(find.text('Qwen 3 8B'), findsNothing);
    await tester.tap(find.text(t('models.filter_all')));
    await pumpFrames(tester);
    expect(find.text('Gemma 4 E2B'), findsOneWidget);
    expect(find.text('Qwen 3 8B'), findsOneWidget);

    // RAM breakdown expansion shows the formula components.
    await tester.tap(find.text(t('models.breakdown')).first);
    await pumpFrames(tester);
    expect(find.text(t('models.weights')), findsOneWidget);
    expect(find.text(t('models.kv_cache')), findsOneWidget);
    expect(find.text(t('models.runtime_overhead')), findsOneWidget);
    expect(find.text(t('models.os_audio_buffer')), findsOneWidget);

    await shutdownApp(tester, services);
  });

  testWidgets('models tab shows the 8B model in its own optional section, blocked on a small device',
      (tester) async {
    final services = await pumpApp(
      tester,
      specs: testDevice(totalRamMb: 8192, availableRamMb: 1300, freeStorageMb: 20000),
      beforePump: (s) async {
        await s.settingsController.update(s.settings.copyWith(onboardingDone: true, lang: 'de'));
      },
    );
    final i18n = services.i18n;
    String t(String key, [Map<String, String>? args]) =>
        i18n.resolve(key, 'de', args: args);

    await tester.tap(find.byIcon(Icons.memory_outlined));
    await pumpFrames(tester);

    // The optional section is clearly labelled and lists the 8B model.
    await tester.scrollUntilVisible(
      find.text(t('models.optional_title')),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await pumpFrames(tester);
    expect(find.text(t('models.optional_title')), findsOneWidget);
    expect(find.text('Qwen 3 8B'), findsOneWidget);

    // On this small device the 8B card carries the red "blocked" verdict
    // and honestly suggests the largest fitting standard model instead.
    final card = find.ancestor(
      of: find.text('Qwen 3 8B'),
      matching: find.byType(SectionCard),
    );
    expect(card, findsOneWidget);
    expect(
      find.descendant(of: card, matching: find.text(t('models.blocked'))),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: card,
        matching: find.text(t('models.suggestion_model', {'model': 'Qwen 3.5 0.8B'})),
      ),
      findsOneWidget,
    );

    await shutdownApp(tester, services);
  });

  testWidgets('voice sheet answers fixed intents locally without an LLM', (tester) async {
    final tts = FakeTtsBackend();
    final services = await pumpApp(
      tester,
      tts: tts,
      beforePump: (s) async {
        await s.settingsController.update(s.settings.copyWith(onboardingDone: true, lang: 'de'));
      },
    );
    String t(String key, [Map<String, String>? args]) =>
        services.i18n.resolve(key, 'de', args: args);

    await tester.tap(find.text(t('home.tap_to_speak')));
    await pumpFrames(tester);
    expect(find.text('Sprachassistent'), findsWidgets); // home card + sheet title
    expect(find.text(t('voice.idle')), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Timer 5 Minuten');
    await tester.tap(find.byIcon(Icons.send));
    // Since change-set 5 the timer intent has a real scheduler behind
    // it: the countdown is really started and the answer is the
    // localized confirmation — NOT the old facade that spoke the
    // classification back ("timer_set (duration_sec=300)"), and no
    // longer change-set 1's honest "not available". Starting it writes
    // through the real scheduler/KV chain, so wait condition-based
    // (CS1 pattern) instead of a fixed frame budget.
    final timerLine = t('voice.timer_set', {'duration': '5m'});
    await settleUntil(
      tester,
      () => find.text(timerLine).evaluate().isNotEmpty,
    );

    expect(find.text(t('voice.response')), findsOneWidget);
    expect(find.text('timer_set'), findsOneWidget);
    // Confidence is formatted with two decimals; "Timer 5 Minuten" matches two
    // timer patterns in FastRouter, giving 0.9 (parity with Python).
    expect(find.text('0.90'), findsOneWidget);
    expect(find.text('duration_sec=300'), findsOneWidget);
    expect(find.text(t('voice.router_only')), findsNothing);
    expect(find.text(t('voice.no_model')), findsNothing);
    expect(find.text(timerLine), findsOneWidget);
    expect(find.text(t('voice.executed')), findsOneWidget);
    expect(tts.spoken, [timerLine]);
    // The running countdown is visible in the sheet and stoppable
    // (scoped to the sheet: the home screen behind it shows the same
    // chip — that is the feature working in both places).
    final sheetChip = find.descendant(
      of: find.byType(VoiceSheet),
      matching: find.text(t('timer.countdown')),
    );
    expect(sheetChip, findsOneWidget);
    await tester.tap(find.descendant(
      of: find.byType(VoiceSheet),
      matching: find.byIcon(Icons.stop_circle_outlined),
    ));
    await pumpFrames(tester);
    expect(sheetChip, findsNothing);

    // Unknown utterance without local model: honest message (there is
    // no cloud path the sheet could point to instead).
    await tester.enterText(find.byType(TextField), 'Wie ist das Wetter morgen?');
    await tester.tap(find.byIcon(Icons.send));
    await pumpFrames(tester);
    expect(find.text('unknown'), findsOneWidget);
    expect(find.text(t('voice.no_model')), findsOneWidget);

    await shutdownApp(tester, services);
  });

  testWidgets('updates tab shows remote plan, changelog and offline errors', (tester) async {
    // Real file I/O must run through runAsync, otherwise the fake async zone
    // used by testWidgets never completes the future.
    final v2 = (await tester.runAsync(() => readFixture('manifests/manifest_v2.json')))!;
    var respondOffline = false;
    final client = MockClient((request) async {
      if (respondOffline) return http.Response('offline', 503);
      return http.Response(v2, 200, headers: {'etag': 'W/"v2"'});
    });
    final services = await pumpApp(
      tester,
      httpClient: client,
      beforePump: (s) async {
        await s.settingsController.update(s.settings.copyWith(
              onboardingDone: true,
              lang: 'de',
              manifestUrl: 'https://example.test/manifest.json',
            ));
      },
    );
    String t(String key, [Map<String, String>? args]) =>
        services.i18n.resolve(key, 'de', args: args);

    await tester.tap(find.byIcon(Icons.system_update_alt_outlined));
    await pumpFrames(tester);
    expect(find.text(t('updates.check')), findsOneWidget);
    expect(find.textContaining('example.test/manifest.json'), findsOneWidget);

    await tester.tap(find.text(t('updates.check')));
    await settleReal(tester);
    expect(services.manifest.manifestVersion, '2026.12.26.2');
    expect(services.settings.lastManifestEtag, 'W/"v2"');
    expect(find.text(t('updates.available', {'count': '1'})), findsOneWidget);
    expect(find.text('${t('updates.channel.manifest')}: 0'), findsOneWidget);
    expect(find.text('${t('updates.channel.models')}: 0'), findsOneWidget);
    expect(find.text('${t('updates.channel.databases')}: 0'), findsOneWidget);
    expect(find.text('${t('updates.channel.packs')}: 1'), findsOneWidget);
    expect(find.text('Updated fixture payload.'), findsOneWidget);
    expect(find.text('46 B'), findsWidgets);
    // New pack (no installed version yet): the card shows "Not installed".
    expect(find.text(t('common.not_installed')), findsOneWidget);
    expect(find.text('1.1.0'), findsWidgets);
    expect(find.text('W/"v2"'), findsOneWidget);

    // Offline / HTTP error path.
    respondOffline = true;
    await tester.tap(find.text(t('updates.check')));
    await settleReal(tester);
    expect(find.text('Offline: keine Update-Prüfung möglich.'), findsWidgets);
    expect(find.textContaining('503'), findsOneWidget);

    await shutdownApp(tester, services);
  });

  testWidgets('home screen shows device status, missing content pack hint and all module tiles', (tester) async {
    final services = await pumpApp(
      tester,
      specs: testDevice(totalRamMb: 8192, availableRamMb: 5000, freeStorageMb: 20000),
      beforePump: (s) async {
        await s.settingsController.update(s.settings.copyWith(onboardingDone: true));
      },
    );
    String t(String key, [Map<String, String>? args]) =>
        services.i18n.resolve(key, 'en', args: args);
    expect(find.text('Good day'), findsOneWidget);
    expect(find.text(t('home.ram_free', {'free': '5000', 'total': '8192'})), findsOneWidget);
    expect(find.text(t('home.pack_missing')), findsOneWidget);
    expect(find.text(t('home.no_model')), findsOneWidget);
    expect(find.text(t('recipes.title')), findsOneWidget);
    expect(find.text(t('mushaf.title')), findsOneWidget);
    expect(find.text(t('kids.title')), findsOneWidget);
    expect(find.text(t('scribe.title')), findsOneWidget);
    expect(find.text(t('emergency.title')), findsOneWidget);
    expect(find.text(t('briefing.today')), findsOneWidget);

    // Open the recipes module offline: empty content state with install hint.
    await tester.tap(find.text(t('recipes.title')));
    await pumpFrames(tester);
    await settleReal(tester);
    expect(find.text(t('recipes.title')), findsWidgets);
    expect(find.byType(BackButton), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await pumpFrames(tester);
    expect(find.text('Good day'), findsOneWidget);

    await shutdownApp(tester, services);
  });

  testWidgets('storage tab lists installed packs and clears cache', (tester) async {
    final services = await pumpApp(
      tester,
      beforePump: (s) async {
        await s.settingsController.update(s.settings.copyWith(onboardingDone: true));
        await s.db.upsertInstalledPack(
          packId: 'pack.fixture',
          version: '1.1.0',
          channel: 'packs',
          sizeBytes: 2048,
        );
        final cache = Directory(p.join(s.dataRoot, '.staging', 'tmp'))..createSync(recursive: true);
        File(p.join(cache.path, 'x.bin')).writeAsBytesSync(List<int>.filled(4096, 1));
      },
    );
    String t(String key, [Map<String, String>? args]) =>
        services.i18n.resolve(key, 'en', args: args);

    await tester.tap(find.byIcon(Icons.storage_outlined));
    await settleReal(tester);
    expect(find.text(t('storage.title')), findsWidgets);
    expect(find.text(t('pack.fixture')), findsOneWidget);
    expect(find.textContaining('1.1.0'), findsOneWidget);

    await tester.tap(find.text(t('storage.clear_cache')).first);
    await settleReal(tester);
    expect(Directory(p.join(services.dataRoot, '.staging')).existsSync(), isFalse);

    await shutdownApp(tester, services);
  });

  testWidgets('bundled manifest is available to the UI', (tester) async {
    final services = await pumpApp(tester);
    final manifest = services.manifest;
    expect(manifest, isA<PackManifest>());
    expect(manifest.packById('pack.core')!.bundled, isTrue);
    await shutdownApp(tester, services);
  });
}
