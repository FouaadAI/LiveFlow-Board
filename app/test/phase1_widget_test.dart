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
import 'package:liveflow/features/kids/kids_screen.dart';
import 'package:liveflow/features/onboarding/onboarding_screen.dart';
import 'package:liveflow/features/settings/settings_screen.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_helpers.dart';

/// TTS backend recording every utterance with its language, so the
/// kids alphabet test can prove WHAT was spoken (sound value vs.
/// glyph), not just that something was.
class RecordingTtsBackend implements TtsBackend {
  final List<({String text, String? lang})> spoken = [];

  @override
  Future<void> speak(String text, {String? lang}) async {
    spoken.add((text: text, lang: lang));
  }

  @override
  void setRateFactor(double factor) {}

  @override
  Future<void> stop() async {}
}

/// Phase 1 widget coverage: the kids alphabet speaks the letter's
/// sound value (with the learning language visibly badged), the
/// settings voice list shows the honest per-language engine states
/// and stores a choice, the language picker carries coverage badges,
/// and the onboarding language step shows the selected language's
/// coverage panel.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_phase1_w_');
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

  /// Condition-based waiting (the established pattern of this suite):
  /// fixed frame budgets elapse before async loads finish on slow
  /// runners.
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

  /// Lets fire-and-forget real-async chains (the kids progress DB
  /// writes after a letter tap) run to completion: their sqflite
  /// lock-timeout timers are cancelled when the writes land — left
  /// unfinished, the fake-async zone reports them as pending timers
  /// at teardown (a harness artefact, not app behaviour).
  Future<void> drainAsync(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester
          .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
    }
  }

  Future<AppServices> pumpScreen(
    WidgetTester tester,
    Widget screen, {
    TtsBackend? tts,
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
    // Mirror LiveFlowApp: the scopes are rebuilt from the settings
    // controller, so a language switch re-renders the screen in the
    // new language (and with the new settings snapshot).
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
              child: screen,
            ),
          ),
        ),
      ),
    );
    return services;
  }

  /// Seeds `<dataRoot>/databases/kids_learn.db`: English vocabulary
  /// plus an alphabet whose letters carry a real sound value (A), no
  /// sound value (B) and a whitespace-only sound value (C).
  Future<void> seedKidsDb() async {
    final dir = p.join(temp.path, 'data', 'databases');
    Directory(dir).createSync(recursive: true);
    final kids = await factory.openDatabase(
      p.join(dir, 'kids_learn.db'),
      options: OpenDatabaseOptions(singleInstance: false),
    );
    await kids.execute('''
      CREATE TABLE kids_vocabulary (
        id INTEGER PRIMARY KEY, concept_key TEXT, category TEXT,
        lang_code TEXT, word TEXT, article TEXT, syllabified TEXT,
        tts_text TEXT, emoji_char TEXT
      )
    ''');
    await kids.execute('''
      CREATE TABLE kids_alphabet (
        id INTEGER PRIMARY KEY, lang_code TEXT, letter TEXT,
        letter_order INTEGER, example_word TEXT, sound_value TEXT
      )
    ''');
    await kids.insert('kids_vocabulary', {
      'id': 1, 'concept_key': 'apple', 'category': 'fruit',
      'lang_code': 'en', 'word': 'apple', 'emoji_char': '🍎',
    });
    // A second vocabulary language so the learning-language selector
    // renders (it only shows when there is a choice to make).
    await kids.insert('kids_vocabulary', {
      'id': 2, 'concept_key': 'apple', 'category': 'fruit',
      'lang_code': 'de', 'word': 'Apfel', 'emoji_char': '🍎',
    });
    await kids.insert('kids_alphabet', {
      'id': 1, 'lang_code': 'en', 'letter': 'A', 'letter_order': 1,
      'example_word': 'apple', 'sound_value': 'ay',
    });
    await kids.insert('kids_alphabet', {
      'id': 2, 'lang_code': 'en', 'letter': 'B', 'letter_order': 2,
      'example_word': 'ball', 'sound_value': null,
    });
    await kids.insert('kids_alphabet', {
      'id': 3, 'lang_code': 'en', 'letter': 'C', 'letter_order': 3,
      'example_word': 'cat', 'sound_value': '  ',
    });
    await kids.close();
  }

  /// Seeds a sacred DB with one German Quran translation so the
  /// coverage derivation has real data to badge.
  Future<void> seedSacredDb() async {
    final dir = p.join(temp.path, 'data', 'databases');
    Directory(dir).createSync(recursive: true);
    final sacred = await factory.openDatabase(
      p.join(dir, 'sacred_islam.db'),
      options: OpenDatabaseOptions(singleInstance: false),
    );
    await sacred.execute('''
      CREATE TABLE quran_translations (
        ayah_key TEXT, lang_code TEXT, text_translated TEXT
      )
    ''');
    await sacred.insert('quran_translations', {
      'ayah_key': '2:255', 'lang_code': 'de',
      'text_translated': 'Allah – kein Gott außer Ihm',
    });
    await sacred.close();
  }

  testWidgets(
      'kids alphabet speaks the sound value, falls back to the glyph, '
      'and badges the learning language', (tester) async {
    await tester.runAsync(seedKidsDb);
    final tts = RecordingTtsBackend();
    await pumpScreen(tester, const KidsScreen(), tts: tts);
    await settleUntil(
      tester,
      () => find.text('A').evaluate().isNotEmpty,
    );
    expect(find.text('A'), findsOneWidget);
    // The learning language is badged at the practice area — the UI
    // language and the learning language can never be confused here.
    expect(find.text('Learning language: English'), findsOneWidget);
    expect(find.text('Learning language'), findsOneWidget,
        reason: 'the selector card is titled as the learning language');

    await tester.tap(find.text('A'));
    await settleUntil(tester, () => tts.spoken.isNotEmpty);
    expect(tts.spoken.last, (text: 'ay', lang: 'en'),
        reason: 'the sound value is spoken, not the raw glyph');

    await tester.tap(find.text('B'));
    await settleUntil(tester, () => tts.spoken.length >= 2);
    expect(tts.spoken.last, (text: 'B', lang: 'en'),
        reason: 'no sound value -> the glyph itself is spoken');

    await tester.tap(find.text('C'));
    await settleUntil(tester, () => tts.spoken.length >= 3);
    expect(tts.spoken.last, (text: 'C', lang: 'en'),
        reason: 'a whitespace-only sound value counts as empty');
    await drainAsync(tester);
  });

  testWidgets(
      'settings voice list: honest states for pinned and voiceless '
      'languages, a stored choice for the rest', (tester) async {
    final services = await pumpScreen(tester, const SettingsScreen());
    await settleUntil(
      tester,
      () => find
          .widgetWithText(OutlinedButton, 'Voice per language')
          .evaluate()
          .isNotEmpty,
    );
    await tester.tap(
      find.widgetWithText(OutlinedButton, 'Voice per language'),
    );
    await settleUntil(
      tester,
      () => find.text('Deutsch').evaluate().isNotEmpty,
    );
    // The dialog list is lazy: rows further down (the endonym order
    // puts ja/zh near the end) only exist once scrolled into view.
    // Scroll each honest state into view and assert it renders.
    final dialogScrollable = find.byType(Scrollable).last;
    await tester.scrollUntilVisible(
      find.text('No offline voice in the pack — device voice only'),
      120,
      scrollable: dialogScrollable,
    );
    expect(
      find.text('No offline voice in the pack — device voice only'),
      findsWidgets,
      reason: 'hr/ms rows state that no offline voice exists',
    );
    await tester.scrollUntilVisible(
      find.text('Device voice — no pronunciation dictionary included'),
      120,
      scrollable: dialogScrollable,
    );
    expect(
      find.text('Device voice — no pronunciation dictionary included'),
      findsWidgets,
      reason: 'ja/zh rows state the pin and its reason',
    );
    // German has a voice and defaults to the offline voice.
    await tester.scrollUntilVisible(
      find.text('Deutsch'),
      -120,
      scrollable: dialogScrollable,
    );
    expect(find.text('Offline voice (Piper)'), findsWidgets);

    // Choose the device voice for German; the choice is stored and
    // the row reflects it. ensureVisible puts the row fully inside
    // the dialog before the tap (a half-scrolled row's center can
    // sit under the dialog's title area and miss the hit test).
    await tester.ensureVisible(find.widgetWithText(ListTile, 'Deutsch'));
    await pumpFrames(tester);
    await tester.tap(find.widgetWithText(ListTile, 'Deutsch'));
    await settleUntil(
      tester,
      () => find.text('Device voice').evaluate().isNotEmpty,
    );
    await tester.tap(find.text('Device voice'));
    await settleUntil(
      tester,
      () => services.settings.ttsEngineOverrides['de'] == 'device',
    );
    expect(services.settings.ttsEngineOverrides, {'de': 'device'});
  });

  testWidgets('settings language picker shows coverage badges',
      (tester) async {
    await tester.runAsync(seedSacredDb);
    await pumpScreen(tester, const SettingsScreen());
    await settleUntil(
      tester,
      () => find.text('English').evaluate().isNotEmpty,
    );
    // The language button in the language card (trailing) opens the
    // picker.
    await tester.tap(find.text('English').first);
    await settleUntil(
      tester,
      () => find.text('Quran').evaluate().isNotEmpty,
    );
    // Every row carries the five badges (filled or muted by the real
    // coverage) — the badge labels render inside the dialog.
    for (final label in ['UI', 'Quran', 'Adhkar', 'Kids', 'Recipes']) {
      expect(find.text(label), findsWidgets, reason: 'badge $label');
    }
  });

  testWidgets(
      'onboarding language step shows the selected language coverage',
      (tester) async {
    await tester.runAsync(seedSacredDb);
    await pumpScreen(tester, const OnboardingScreen());
    await settleUntil(
      tester,
      () => find
          .text('Included in this language: English')
          .evaluate()
          .isNotEmpty,
    );
    expect(find.text('Included in this language: English'), findsOneWidget);
    for (final label in ['UI', 'Quran', 'Adhkar', 'Kids', 'Recipes']) {
      expect(find.text(label), findsWidgets, reason: 'badge $label');
    }
    // Switching the language chip switches the panel with it — and
    // the whole UI switches language with the chip, so the panel
    // title is the German string for the now-German UI.
    await tester.tap(find.text('Deutsch'));
    await settleUntil(
      tester,
      () => find
          .text('In dieser Sprache enthalten: Deutsch')
          .evaluate()
          .isNotEmpty,
    );
    expect(find.text('In dieser Sprache enthalten: Deutsch'), findsOneWidget);
  });
}
