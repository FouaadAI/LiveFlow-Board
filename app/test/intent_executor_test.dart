import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/audio/audio_playback_backend.dart';
import 'package:liveflow/core/audio/mushaf_audio_controller.dart';
import 'package:liveflow/core/audio/quran_audio_service.dart';
import 'package:liveflow/core/db/content_repository.dart';
import 'package:liveflow/core/device/device_probe.dart';
import 'package:liveflow/core/download/download_manager.dart';
import 'package:liveflow/core/i18n/i18n.dart';
import 'package:liveflow/core/runtime/fast_router.dart';
import 'package:liveflow/core/runtime/intent_executor.dart';
import 'package:liveflow/core/runtime/model_lifecycle_manager.dart';
import 'package:liveflow/core/runtime/resource_arbiter.dart';
import 'package:liveflow/core/runtime/voice_pipeline.dart';
import 'package:liveflow/core/services/app_services.dart';
import 'package:liveflow/core/services/health_service.dart';
import 'package:liveflow/core/services/notification_scheduler.dart';
import 'package:liveflow/core/services/panic_stop.dart';
import 'package:liveflow/core/services/prayer_service.dart';
import 'package:liveflow/core/services/step_session.dart';
import 'package:liveflow/core/services/timer_service.dart';
import 'package:liveflow/core/settings/app_settings.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_helpers.dart';

// ---------------------------------------------------------------------------
// Fakes
// ---------------------------------------------------------------------------

class _FakeAudioBackend implements AudioPlaybackBackend {
  final List<String> played = [];
  int stopCount = 0;

  @override
  Stream<void> get onCompleted => const Stream.empty();

  @override
  Stream<String> get onError => const Stream.empty();

  @override
  Future<void> play(String path) async => played.add(path);

  @override
  Future<void> pause() async {}

  @override
  Future<void> resume() async {}

  @override
  Future<void> stop() async => stopCount++;

  @override
  Future<void> seek(int positionMs) async {}

  @override
  Future<int> positionMs() async => 0;

  @override
  Future<int> durationMs() async => 2000;

  @override
  Future<void> dispose() async {}
}

class _FakeNavigator implements IntentNavigator {
  final List<String> modules = [];
  final List<({int? surah, int? ayah})> mushaf = [];
  final List<String?> recipes = [];
  final List<String?> kids = [];
  final List<RoutineSession> healthSessions = [];
  bool backResult = true;
  int backCalls = 0;
  int homeCalls = 0;

  @override
  Future<void> openModule(String moduleId) async => modules.add(moduleId);

  @override
  Future<void> openMushaf({int? surah, int? ayah}) async =>
      mushaf.add((surah: surah, ayah: ayah));

  @override
  Future<void> openRecipes({String? query}) async => recipes.add(query);

  @override
  Future<void> openKids({String? langCode}) async => kids.add(langCode);

  @override
  Future<void> openHealthSession(
    RoutineSession session,
    HealthService health,
  ) async =>
      healthSessions.add(session);

  @override
  Future<bool> goBack() async {
    backCalls++;
    return backResult;
  }

  @override
  Future<void> goHome() async => homeCalls++;
}

class _FakeActions implements IntentActions {
  _FakeActions({required this.fakeHealth});

  final HealthService fakeHealth;

  // Lists / calendar / diary recording.
  final List<({String title, String? quantity, String listType})> addedItems = [];
  final List<({String title, DateTime startAt})> addedEvents = [];
  final List<({String content, String lang, bool rtl})> diaryEntries = [];

  // Configurable results.
  int Function(String query) recipeCounter = (_) => 0;
  bool throwOnCount = false;
  int flashcardsDue = 0;
  List<HealthRoutine> routinesResult = const [];
  ({String title, String text, String? langCode})? currentSentence;
  final List<({String text, String? lang})> spokenTexts = [];

  // Quran state.
  MushafAudioController? player;
  String? lastPosition;
  final List<String> savedPositions = [];
  ({int installedCount, int segmentCount}) overviewResult = (
    installedCount: 0,
    segmentCount: 0,
  );
  QuranAudioSurahStatus surahStatusResult = const QuranAudioSurahStatus(
    surahNumber: 1,
    reciterId: 'ar.alafasy',
    total: 3,
    installed: 2,
    bytesInstalled: 10,
    bytesTotal: 15,
    sourceConfigured: true,
    hashManifestAvailable: true,
  );

  // Prayer / device / settings state.
  PrayerTimes times = PrayerService().prayerTimes(
    date: DateTime(2026, 12, 28),
    latitude: 52.52,
    longitude: 13.405,
    method: PrayerMethod.mwl,
    asr: AsrJuristic.standard,
    tzOffsetHours: 1,
  );
  DeviceSpecs specs = const DeviceSpecs(
    totalRamMb: 8192,
    availableRamMb: 2048,
    freeStorageMb: 51200,
    totalStorageMb: 102400,
    batteryPercent: 87,
  );
  String? modelName;
  String fontScaleValue = 'normal';
  String themeModeValue = 'light';
  PanicStopReport panicReport = const PanicStopReport(
    stopped: ['tts', 'stt', 'media_player'],
    failed: [],
    errors: {},
  );
  int panicCalls = 0;

  @override
  String tr(String key, String lang, {Map<String, String> args = const {}}) => key;

  @override
  Future<int> addListItem({
    required String title,
    String? quantity,
    required String listType,
  }) async {
    addedItems.add((title: title, quantity: quantity, listType: listType));
    return addedItems.length;
  }

  @override
  Future<int> addCalendarEvent({
    required String title,
    required DateTime startAt,
  }) async {
    addedEvents.add((title: title, startAt: startAt));
    return addedEvents.length;
  }

  @override
  Future<int> addDiaryEntry({
    required String content,
    required String lang,
    required bool rtl,
  }) async {
    diaryEntries.add((content: content, lang: lang, rtl: rtl));
    return diaryEntries.length;
  }

  @override
  Future<int> countRecipes(String query) async {
    if (throwOnCount) throw StateError('content db gone');
    return recipeCounter(query);
  }

  @override
  Future<int> dueFlashcards() async => flashcardsDue;

  @override
  Future<List<HealthRoutine>> routines(String lang) async => routinesResult;

  @override
  Future<({RoutineSession session, HealthService health})?> startSeniorRoutine({
    String? slug,
    required String lang,
  }) async {
    final seniors = routinesResult.where((r) => r.isSenior).toList();
    if (seniors.isEmpty) return null;
    var chosen = seniors.first;
    if (slug != null) {
      for (final routine in seniors) {
        if (routine.slug == slug) {
          chosen = routine;
          break;
        }
      }
    }
    return (
      session: RoutineSession(
        routineId: chosen.id,
        slug: chosen.slug,
        title: chosen.title,
        category: chosen.category,
        steps: chosen.steps,
        startedAt: 'test',
      ),
      health: fakeHealth,
    );
  }

  @override
  Future<({String title, String text, String? langCode})?>
      readCurrentSentence() async => currentSentence;

  @override
  MushafAudioController get mushafPlayer => player!;

  @override
  Future<QuranAudioOverviewLike> audioOverview() async => overviewResult;

  @override
  Future<QuranAudioSurahStatus> audioSurahStatus(int surah) async =>
      surahStatusResult;

  @override
  Future<String?> lastQuranPosition() async => lastPosition;

  @override
  Future<void> saveQuranPosition(int surah, int ayah) async =>
      savedPositions.add('$surah:$ayah');

  @override
  Future<PrayerTimes> prayerTimesToday() async => times;

  @override
  Future<DeviceSpecs> deviceSpecs() async => specs;

  @override
  String? activeModelName() => modelName;

  @override
  String get fontScale => fontScaleValue;

  @override
  Future<void> setFontScale(String scale) async => fontScaleValue = scale;

  @override
  String get themeMode => themeModeValue;

  @override
  Future<void> setThemeMode(String mode) async => themeModeValue = mode;

  @override
  Future<void> speak(String text, {String? lang}) async =>
      spokenTexts.add((text: text, lang: lang));

  // Timer state (scheduler change-set).
  final List<Duration> startedTimers = [];
  final List<Duration> startedSleepTimers = [];

  @override
  Future<void> startTimer(Duration duration) async =>
      startedTimers.add(duration);

  @override
  Future<void> startSleepTimer(Duration duration) async =>
      startedSleepTimers.add(duration);

  @override
  Future<PanicStopReport> panicStopAll() async {
    panicCalls++;
    return panicReport;
  }
}

/// In-memory notification backend for the real-stack test: grants
/// everything, allows exact alarms, records what would be delivered.
class _FakeNotificationBackend implements NotificationBackend {
  final Map<String, ScheduledAlert> scheduled = {};
  bool exactAllowedValue = true;

  @override
  Future<void> initialize() async {}

  @override
  Future<bool> notificationsGranted() async => true;

  @override
  Future<bool> requestNotifications() async => true;

  @override
  Future<bool> exactAlarmsAllowed() async => exactAllowedValue;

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

// ---------------------------------------------------------------------------
// Sacred fixture (surah 1, 3 ayahs, audio files installed) — same shape as
// quran_audio_test.dart, reduced to what the executor needs.
// ---------------------------------------------------------------------------

Future<void> _createSacredDb(String dir) async {
  Directory(dir).createSync(recursive: true);
  final db = await databaseFactoryFfi.openDatabase(
    p.join(dir, 'sacred_islam.db'),
    options: OpenDatabaseOptions(singleInstance: false),
  );
  await db.execute('''
    CREATE TABLE surahs (
      surah_number INTEGER PRIMARY KEY, name_ar TEXT, name_simple TEXT,
      revelation_place TEXT, ayah_count INTEGER, start_page INTEGER
    )
  ''');
  await db.execute('''
    CREATE TABLE quran_ayahs (
      id INTEGER PRIMARY KEY, surah_number INTEGER, ayah_number INTEGER, ayah_key TEXT,
      text_uthmani TEXT, text_simple TEXT, page_number INTEGER, juz_number INTEGER
    )
  ''');
  await db.execute('''
    CREATE TABLE quran_translations (ayah_key TEXT, lang_code TEXT, text_translated TEXT)
  ''');
  await db.execute('''
    CREATE TABLE quran_audio_segments (
      reciter_id TEXT, ayah_key TEXT, file_rel_path TEXT, start_ms INTEGER, end_ms INTEGER
    )
  ''');
  await db.execute('''
    CREATE TABLE reciters (
      reciter_id TEXT PRIMARY KEY, name_ar TEXT, name_en TEXT, style TEXT,
      bitrate_kbps INTEGER, is_downloaded INTEGER
    )
  ''');
  await db.insert('surahs', {
    'surah_number': 1,
    'name_ar': 'الفاتحة',
    'name_simple': 'Al-Fatihah',
    'revelation_place': 'makkah',
    'ayah_count': 3,
    'start_page': 1,
  });
  for (var i = 1; i <= 3; i++) {
    await db.insert('quran_ayahs', {
      'id': i,
      'surah_number': 1,
      'ayah_number': i,
      'ayah_key': '1:$i',
      'text_uthmani': 'آية $i',
      'text_simple': 'ayah $i',
      'page_number': 1,
      'juz_number': 1,
    });
    await db.insert('quran_audio_segments', {
      'reciter_id': 'ar.alafasy',
      'ayah_key': '1:$i',
      'file_rel_path': 'quran/audio/ar.alafasy/1/ayat$i.mp3',
      'start_ms': 0,
      'end_ms': 0,
    });
  }
  await db.insert('reciters', {
    'reciter_id': 'ar.alafasy',
    'name_ar': 'مشاري العفاسي',
    'name_en': 'Alafasy',
    'style': 'audio',
    'bitrate_kbps': 64,
    'is_downloaded': 0,
  });
  await db.close();
}

RouteDecision _decision(String intent, [Map<String, dynamic> params = const {}]) =>
    RouteDecision(intent: intent, confidence: 0.9, params: params, latencyMs: 0);

HealthRoutine _routine({
  required int id,
  required String slug,
  required String title,
  required String category,
}) =>
    HealthRoutine(
      id: id,
      slug: slug,
      title: title,
      category: category,
      durationSec: 300,
      steps: const [
        HealthStep(step: 1, text: 'Step one'),
        HealthStep(step: 2, text: 'Step two'),
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late Directory temp;
  late ContentRepository content;
  late _FakeAudioBackend backend;
  late MushafAudioController player;
  late _FakeActions actions;
  late _FakeNavigator nav;
  late StepSessionControls stepControls;
  late IntentExecutor executor;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_executor_');
    final contentDir = p.join(temp.path, 'data', 'databases');
    await _createSacredDb(contentDir);
    content = await ContentRepository.open(
      contentDir: contentDir,
      factory: databaseFactoryFfi,
    );
    // Install the three ayah audio files so surah 1 can really play.
    for (var i = 1; i <= 3; i++) {
      final file = File(
        p.join(temp.path, 'data', 'quran', 'audio', 'ar.alafasy', '1', 'ayat$i.mp3'),
      );
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(utf8.encode('mp3-ayat-$i'));
    }
    backend = _FakeAudioBackend();
    final audio = QuranAudioService(
      dataRoot: p.join(temp.path, 'data'),
      contentProvider: () => content,
      downloadManager: DownloadManager(),
      settingsProvider: () => const AppSettings(),
    );
    player = MushafAudioController(
      contentProvider: () => content,
      audioService: audio,
      backend: backend,
      positionPolling: false,
    );
    final healthDb = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    actions = _FakeActions(fakeHealth: HealthService(healthDb))..player = player;
    nav = _FakeNavigator();
    stepControls = StepSessionControls();
    executor = IntentExecutor(
      actions: actions,
      stepSessions: stepControls,
      navigatorProvider: () => nav,
    );
  });

  tearDown(() async {
    player.dispose();
    await content.close();
    if (temp.existsSync()) {
      try {
        temp.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  group('coverage and dispatch', () {
    test('every router intent is handled or explicitly unavailable', () {
      final raw = jsonDecode(
        File('assets/data/intents.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final routerIntents = (raw['intents'] as List<dynamic>)
          .map((entry) => (entry as Map<String, dynamic>)['intent'] as String)
          .toSet();
      expect(routerIntents, hasLength(38));
      final handled = executor.handledIntents;
      final unavailable = executor.unavailableIntents;
      expect(handled.intersection(unavailable), isEmpty,
          reason: 'an intent must not be both handled and unavailable');
      expect(handled.union(unavailable), routerIntents,
          reason: 'no intent may fall through the registry');
      expect(handled, hasLength(28));
      expect(unavailable, hasLength(10));
    });

    test('an intent without any registry entry answers honestly', () async {
      final outcome = await executor.execute(
        _decision('does_not_exist'),
        utterance: 'whatever',
        lang: 'en',
      );
      expect(outcome.status, ExecutionStatus.notAvailable);
      expect(outcome.responseKey, 'voice.not_available');
      expect(outcome.data['reason'], 'no_handler');
      expect(outcome.executed, isFalse);
    });

    test('a throwing action becomes an honest failure, never a fake success', () async {
      actions.throwOnCount = true;
      final outcome = await executor.execute(
        _decision('recipes_search', {'query': 'pizza'}),
        utterance: 'recipe pizza',
        lang: 'en',
      );
      expect(outcome.status, ExecutionStatus.failed);
      expect(outcome.responseKey, 'voice.action_failed');
      expect(outcome.executed, isFalse);
    });
  });

  group('honesty: not-available intents never pretend', () {
    test('all 10 unavailable intents answer voice.not_available with their reason', () async {
      for (final entry in IntentExecutor.unavailableReasons.entries) {
        final outcome = await executor.execute(
          _decision(entry.key),
          utterance: 'some command',
          lang: 'en',
        );
        expect(outcome.status, ExecutionStatus.notAvailable, reason: entry.key);
        expect(outcome.responseKey, 'voice.not_available', reason: entry.key);
        expect(outcome.data['reason'], entry.value, reason: entry.key);
        expect(outcome.executed, isFalse, reason: entry.key);
      }
      // And nothing at all was "done" for any of them.
      expect(actions.addedItems, isEmpty);
      expect(actions.addedEvents, isEmpty);
      expect(actions.diaryEntries, isEmpty);
      expect(actions.panicCalls, 0);
      expect(nav.modules, isEmpty);
    });
  });

  group('timers (scheduler change-set)', () {
    test('timer_set starts a real countdown with the router duration', () async {
      final outcome = await executor.execute(
        _decision('timer_set', {'duration_sec': 300}),
        utterance: 'Timer 5 Minuten',
        lang: 'de',
      );
      expect(outcome.executed, isTrue);
      expect(outcome.responseKey, 'voice.timer_set');
      expect(outcome.responseArgs['duration'], '5m');
      expect(outcome.data['seconds'], 300);
      expect(actions.startedTimers, [const Duration(seconds: 300)]);
    });

    test('timer_set without a duration asks back instead of guessing', () async {
      final outcome = await executor.execute(
        _decision('timer_set'),
        utterance: 'Timer',
        lang: 'de',
      );
      expect(outcome.status, ExecutionStatus.failed);
      expect(outcome.responseKey, 'voice.timer_no_duration');
      expect(outcome.executed, isFalse);
      expect(actions.startedTimers, isEmpty);
    });

    test('sleep_timer starts the sleep timer with the router minutes', () async {
      final outcome = await executor.execute(
        _decision('sleep_timer', {'minutes': 20}),
        utterance: 'Sleep timer 20 minutes',
        lang: 'en',
      );
      expect(outcome.executed, isTrue);
      expect(outcome.responseKey, 'voice.sleep_timer_set');
      expect(outcome.responseArgs['minutes'], '20');
      expect(actions.startedSleepTimers, [const Duration(minutes: 20)]);
    });

    test('sleep_timer without minutes fails honestly', () async {
      final outcome = await executor.execute(
        _decision('sleep_timer'),
        utterance: 'Sleep timer',
        lang: 'en',
      );
      expect(outcome.status, ExecutionStatus.failed);
      expect(outcome.responseKey, 'voice.sleep_timer_no_duration');
      expect(actions.startedSleepTimers, isEmpty);
    });
  });

  group('lists and calendar', () {
    test('lists_add really writes the item with quantity and shopping type', () async {
      final outcome = await executor.execute(
        _decision('lists_add', {'title': 'Milch', 'amount': 2.0, 'unit': 'kg'}),
        utterance: 'Füge 2 kg Milch zur Einkaufsliste hinzu',
        lang: 'de',
      );
      expect(outcome.executed, isTrue);
      expect(outcome.responseKey, 'voice.list_added');
      expect(outcome.responseArgs['item'], 'Milch');
      expect(actions.addedItems, hasLength(1));
      expect(actions.addedItems.single.title, 'Milch');
      expect(actions.addedItems.single.quantity, '2 kg');
      expect(actions.addedItems.single.listType, 'shopping');
    });

    test('lists_add without a title fails honestly and writes nothing', () async {
      final outcome = await executor.execute(
        _decision('lists_add'),
        utterance: 'add to the list',
        lang: 'en',
      );
      expect(outcome.status, ExecutionStatus.failed);
      expect(outcome.responseKey, 'voice.list_item_missing');
      expect(actions.addedItems, isEmpty);
    });

    test('calendar_add writes the event one hour ahead (Briefing convention)', () async {
      final before = DateTime.now();
      final outcome = await executor.execute(
        _decision('calendar_add'),
        utterance: 'Termin Zahnarzt',
        lang: 'de',
      );
      final after = DateTime.now();
      expect(outcome.executed, isTrue);
      expect(outcome.responseKey, 'voice.calendar_added');
      expect(actions.addedEvents, hasLength(1));
      expect(actions.addedEvents.single.title, 'Termin Zahnarzt');
      final start = actions.addedEvents.single.startAt;
      expect(start.isAfter(before.add(const Duration(minutes: 59))), isTrue);
      expect(start.isBefore(after.add(const Duration(minutes: 61))), isTrue);
    });
  });

  group('diary', () {
    test('diary_add stores the entry with the trigger word stripped', () async {
      final outcome = await executor.execute(
        _decision('diary_add'),
        utterance: 'Tagebuch: Heute war ein guter Tag',
        lang: 'de',
      );
      expect(outcome.executed, isTrue);
      expect(outcome.responseKey, 'voice.diary_added');
      expect(actions.diaryEntries.single.content, 'Heute war ein guter Tag');
      expect(actions.diaryEntries.single.lang, 'de');
      expect(actions.diaryEntries.single.rtl, isFalse);
    });

    test('diary_add marks Arabic entries as RTL', () async {
      await executor.execute(
        _decision('diary_add'),
        utterance: 'يوميات: كان اليوم جميلا',
        lang: 'ar',
      );
      expect(actions.diaryEntries.single.content, 'كان اليوم جميلا');
      expect(actions.diaryEntries.single.rtl, isTrue);
    });
  });

  group('recipes', () {
    test('recipes_search counts the whole stock and opens the results', () async {
      actions.recipeCounter = (q) => q == 'pizza' ? 42 : 0;
      final outcome = await executor.execute(
        _decision('recipes_search', {'query': 'pizza'}),
        utterance: 'recipe pizza',
        lang: 'en',
      );
      expect(outcome.executed, isTrue);
      expect(outcome.responseKey, 'voice.recipes_found');
      expect(outcome.responseArgs['count'], '42');
      expect(nav.recipes, ['pizza']);
    });

    test('recipes_search with zero results does not navigate', () async {
      actions.recipeCounter = (_) => 0;
      final outcome = await executor.execute(
        _decision('recipes_search', {'query': 'quatsch'}),
        utterance: 'recipe quatsch',
        lang: 'en',
      );
      expect(outcome.status, ExecutionStatus.failed);
      expect(outcome.responseKey, 'voice.recipes_none');
      expect(nav.recipes, isEmpty);
    });

    test('recipes_search without a query opens the module with the total', () async {
      actions.recipeCounter = (_) => 86970;
      final outcome = await executor.execute(
        _decision('recipes_search'),
        utterance: 'recipes',
        lang: 'en',
      );
      expect(outcome.executed, isTrue);
      expect(outcome.responseKey, 'voice.recipes_opened');
      expect(outcome.responseArgs['count'], '86970');
      expect(nav.recipes, [null]);
    });
  });

  group('quran navigation', () {
    test('quran_open navigates to surah/ayah and saves the position', () async {
      final outcome = await executor.execute(
        _decision('quran_open', {'surah': 2, 'ayah': 255}),
        utterance: 'open surah 2:255',
        lang: 'en',
      );
      expect(outcome.executed, isTrue);
      expect(outcome.responseKey, 'voice.quran_opened');
      expect(nav.mushaf, [(surah: 2, ayah: 255)]);
      expect(actions.savedPositions, contains('2:255'));
    });

    test('quran_open by page only is honestly unsupported', () async {
      final outcome = await executor.execute(
        _decision('quran_open', {'page': 42}),
        utterance: 'open page 42',
        lang: 'en',
      );
      expect(outcome.status, ExecutionStatus.failed);
      expect(outcome.responseKey, 'voice.quran_page_unsupported');
      expect(nav.mushaf, isEmpty);
    });

    test('navigation intents fail honestly when no navigator is registered', () async {
      final bare = IntentExecutor(
        actions: actions,
        stepSessions: stepControls,
        navigatorProvider: () => null,
      );
      final outcome = await bare.execute(
        _decision('quran_open', {'surah': 2}),
        utterance: 'open surah 2',
        lang: 'en',
      );
      expect(outcome.status, ExecutionStatus.failed);
      expect(outcome.responseKey, 'voice.navigation_failed');
    });
  });

  group('prayer times', () {
    test('prayer_times with a named prayer answers its real time', () async {
      final outcome = await executor.execute(
        _decision('prayer_times', {'prayer': 'fajr'}),
        utterance: 'when is fajr',
        lang: 'en',
      );
      expect(outcome.executed, isTrue);
      expect(outcome.responseKey, 'voice.prayer_at');
      expect(outcome.responseArgs['prayer'], 'prayer.fajr');
      expect(outcome.responseArgs['time'], actions.times.clock('fajr'));
    });

    test('prayer_times without a name answers the next prayer', () async {
      final outcome = await executor.execute(
        _decision('prayer_times'),
        utterance: 'prayer times',
        lang: 'en',
      );
      expect(outcome.executed, isTrue);
      expect(outcome.responseKey, 'voice.prayer_next');
      final now = DateTime.now();
      final nowMinutes = now.hour * 60 + now.minute;
      var expected = 'fajr';
      for (final name in const ['fajr', 'sunrise', 'dhuhr', 'asr', 'maghrib', 'isha']) {
        if (actions.times.minutesOf(name) > nowMinutes) {
          expected = name;
          break;
        }
      }
      expect(outcome.responseArgs['prayer'], 'prayer.$expected');
      expect(outcome.responseArgs['time'], actions.times.clock(expected));
    });
  });

  group('module opens and counts', () {
    test('kids_open honors the requested language', () async {
      final outcome = await executor.execute(
        _decision('kids_open', {'lang_code': 'tr'}),
        utterance: 'open kids in turkish',
        lang: 'en',
      );
      expect(outcome.executed, isTrue);
      expect(outcome.responseKey, 'voice.kids_opened');
      expect(nav.kids, ['tr']);
    });

    test('scribe_open opens the scribe module', () async {
      final outcome = await executor.execute(
        _decision('scribe_open'),
        utterance: 'open scribe',
        lang: 'en',
      );
      expect(outcome.executed, isTrue);
      expect(nav.modules, ['scribe']);
    });

    test('adhkar_open opens the adhkar module (change-set 6)', () async {
      final outcome = await executor.execute(
        _decision('adhkar_open'),
        utterance: 'open adhkar',
        lang: 'en',
      );
      expect(outcome.executed, isTrue);
      expect(outcome.responseKey, 'voice.adhkar_opened');
      expect(nav.modules, ['adhkar']);
    });

    test('health_routine opens health and reports the real routine count', () async {
      actions.routinesResult = [
        _routine(id: 1, slug: 'a', title: 'A', category: 'fitness'),
        _routine(id: 2, slug: 'b', title: 'B', category: 'fitness'),
        _routine(id: 3, slug: 'c', title: 'C', category: 'senior50_x'),
      ];
      final outcome = await executor.execute(
        _decision('health_routine'),
        utterance: 'start exercise',
        lang: 'en',
      );
      expect(outcome.executed, isTrue);
      expect(outcome.responseKey, 'voice.routines_opened');
      expect(outcome.responseArgs['count'], '3');
      expect(nav.modules, ['health']);
    });

    test('flashcard_quiz reports the real due count', () async {
      actions.flashcardsDue = 5;
      final outcome = await executor.execute(
        _decision('flashcard_quiz'),
        utterance: 'flashcards',
        lang: 'en',
      );
      expect(outcome.responseKey, 'voice.flashcards_due');
      expect(outcome.responseArgs['count'], '5');
      expect(nav.modules, ['flashcards']);

      actions.flashcardsDue = 0;
      final none = await executor.execute(
        _decision('flashcard_quiz'),
        utterance: 'flashcards',
        lang: 'en',
      );
      expect(none.responseKey, 'voice.flashcards_none_due');
    });
  });

  group('senior routine', () {
    test('senior50_routine starts the requested senior routine and opens it', () async {
      actions.routinesResult = [
        _routine(id: 1, slug: 'fitness_x', title: 'Fit', category: 'fitness'),
        _routine(id: 2, slug: 'balance_50', title: 'Balance 50+', category: 'senior50_balance'),
        _routine(id: 3, slug: 'stretch_50', title: 'Stretch 50+', category: 'senior50_stretch'),
      ];
      final outcome = await executor.execute(
        _decision('senior50_routine', {'slug': 'stretch_50'}),
        utterance: 'senior stretching',
        lang: 'en',
      );
      expect(outcome.executed, isTrue);
      expect(outcome.responseKey, 'voice.routine_started');
      expect(outcome.responseArgs['title'], 'Stretch 50+');
      expect(nav.healthSessions.single.slug, 'stretch_50');
    });

    test('senior50_routine without senior routines fails honestly', () async {
      actions.routinesResult = [
        _routine(id: 1, slug: 'fitness_x', title: 'Fit', category: 'fitness'),
      ];
      final outcome = await executor.execute(
        _decision('senior50_routine'),
        utterance: 'senior exercise',
        lang: 'en',
      );
      expect(outcome.status, ExecutionStatus.failed);
      expect(outcome.responseKey, 'voice.no_routine');
      expect(nav.healthSessions, isEmpty);
    });
  });

  group('system status and reader', () {
    test('system_status reports the real device specs', () async {
      actions.modelName = 'Qwen 3.5 0.8B';
      final outcome = await executor.execute(
        _decision('system_status'),
        utterance: 'system status',
        lang: 'en',
      );
      expect(outcome.executed, isTrue);
      expect(outcome.responseKey, 'voice.status_report');
      expect(outcome.responseArgs['battery'], '87');
      expect(outcome.responseArgs['ram'], '2048');
      expect(outcome.responseArgs['storage'], '50.0');
      expect(outcome.responseArgs['model'], 'Qwen 3.5 0.8B');
    });

    test('system_status without an active model says so', () async {
      actions.modelName = null;
      final outcome = await executor.execute(
        _decision('system_status'),
        utterance: 'system status',
        lang: 'en',
      );
      expect(outcome.responseArgs['model'], 'voice.no_active_model');
    });

    test('book_read speaks the current sentence and opens the reader', () async {
      actions.currentSentence = (
        title: 'Mein Buch',
        text: 'Erster Satz.',
        langCode: 'de',
      );
      final outcome = await executor.execute(
        _decision('book_read'),
        utterance: 'read my book',
        lang: 'en',
      );
      expect(outcome.executed, isTrue);
      expect(outcome.responseKey, 'voice.book_reading');
      expect(outcome.suppressSpeech, isTrue);
      expect(actions.spokenTexts, [(text: 'Erster Satz.', lang: 'de')]);
      expect(nav.modules, ['reader']);
    });

    test('book_read without a book fails honestly', () async {
      actions.currentSentence = null;
      final outcome = await executor.execute(
        _decision('book_read'),
        utterance: 'read my book',
        lang: 'en',
      );
      expect(outcome.status, ExecutionStatus.failed);
      expect(outcome.responseKey, 'voice.no_book');
      expect(actions.spokenTexts, isEmpty);
    });
  });

  group('afasy playback', () {
    test('afasy_play really starts playback of an installed surah', () async {
      final outcome = await executor.execute(
        _decision('afasy_play', {'surah': 1}),
        utterance: 'play surah 1',
        lang: 'en',
      );
      expect(outcome.executed, isTrue);
      expect(outcome.responseKey, 'voice.afasy_playing');
      expect(outcome.suppressSpeech, isTrue);
      expect(backend.played, isNotEmpty);
      expect(player.isPlaying, isTrue);
      expect(actions.savedPositions, contains('1:1'));
    });

    test('afasy_play of a surah without audio fails as not downloaded', () async {
      final outcome = await executor.execute(
        _decision('afasy_play', {'surah': 2}),
        utterance: 'play surah 2',
        lang: 'en',
      );
      expect(outcome.status, ExecutionStatus.failed);
      expect(outcome.responseKey, 'voice.afasy_not_downloaded');
      expect(outcome.responseArgs['surah'], '2');
      expect(backend.played, isEmpty);
    });

    test('afasy_play without a surah continues at the saved position', () async {
      actions.lastPosition = '1:2';
      final outcome = await executor.execute(
        _decision('afasy_play'),
        utterance: 'play afasy',
        lang: 'en',
      );
      expect(outcome.executed, isTrue);
      expect(backend.played.single, contains('ayat2'));
    });

    test('afasy_play with nothing anywhere fails honestly', () async {
      final outcome = await executor.execute(
        _decision('afasy_play'),
        utterance: 'play afasy',
        lang: 'en',
      );
      expect(outcome.status, ExecutionStatus.failed);
      expect(outcome.responseKey, 'voice.nothing_to_play');
    });

    test('afasy_resume without a position fails honestly', () async {
      final outcome = await executor.execute(
        _decision('afasy_resume'),
        utterance: 'continue',
        lang: 'en',
      );
      expect(outcome.status, ExecutionStatus.failed);
      expect(outcome.responseKey, 'voice.nothing_to_resume');
    });

    test('afasy_resume resumes a paused player', () async {
      await executor.execute(
        _decision('afasy_play', {'surah': 1}),
        utterance: 'play surah 1',
        lang: 'en',
      );
      await player.pause();
      expect(player.state, MushafAudioState.paused);
      final outcome = await executor.execute(
        _decision('afasy_resume'),
        utterance: 'continue',
        lang: 'en',
      );
      expect(outcome.executed, isTrue);
      expect(player.isPlaying, isTrue);
    });

    test('afasy_repeat switches to repeat-one and restarts the ayah', () async {
      await executor.execute(
        _decision('afasy_play', {'surah': 1}),
        utterance: 'play surah 1',
        lang: 'en',
      );
      final playsBefore = backend.played.length;
      final outcome = await executor.execute(
        _decision('afasy_repeat'),
        utterance: 'repeat this ayah',
        lang: 'en',
      );
      expect(outcome.executed, isTrue);
      expect(outcome.responseKey, 'voice.afasy_repeat_on');
      expect(player.repeatMode, MushafRepeatMode.one);
      expect(backend.played.length, greaterThan(playsBefore));
    });

    test('afasy_repeat with nothing loaded fails honestly', () async {
      final outcome = await executor.execute(
        _decision('afasy_repeat'),
        utterance: 'repeat',
        lang: 'en',
      );
      expect(outcome.status, ExecutionStatus.failed);
      expect(outcome.responseKey, 'voice.nothing_playing');
    });

    test('afasy_status reports the real overview and surah counts', () async {
      actions.overviewResult = (installedCount: 3, segmentCount: 6236);
      final overview = await executor.execute(
        _decision('afasy_status'),
        utterance: 'afasy status',
        lang: 'en',
      );
      expect(overview.responseKey, 'voice.afasy_status');
      expect(overview.responseArgs['installed'], '3');
      expect(overview.responseArgs['total'], '6236');

      final surah = await executor.execute(
        _decision('afasy_status', {'surah': 1}),
        utterance: 'status of surah 1',
        lang: 'en',
      );
      expect(surah.responseKey, 'voice.afasy_status_surah');
      expect(surah.responseArgs['installed'], '2');
      expect(surah.responseArgs['total'], '3');
    });
  });

  group('step sessions', () {
    test('step intents without an open session fail honestly', () async {
      for (final intent in ['step_next', 'step_prev', 'exercise_pause']) {
        final outcome = await executor.execute(
          _decision(intent),
          utterance: 'next',
          lang: 'en',
        );
        expect(outcome.status, ExecutionStatus.failed, reason: intent);
        expect(outcome.responseKey, 'voice.no_active_session', reason: intent);
      }
    });

    test('step_next/prev/pause drive a registered cooking session', () async {
      var index = 0;
      var paused = false;
      stepControls.register(StepSessionHandle(
        kind: 'cooking',
        onNext: () async {
          if (index < 4) index++;
          return StepPosition(current: index + 1, total: 5, finished: false);
        },
        onPrevious: () async {
          if (index > 0) index--;
          return StepPosition(current: index + 1, total: 5, finished: false);
        },
        onTogglePause: () async {
          paused = !paused;
          return StepPosition(
            current: index + 1,
            total: 5,
            finished: false,
            paused: paused,
          );
        },
      ));

      final next = await executor.execute(
        _decision('step_next'),
        utterance: 'next step',
        lang: 'en',
      );
      expect(next.executed, isTrue);
      expect(next.responseKey, 'voice.step_position');
      expect(next.responseArgs['current'], '2');
      expect(index, 1);

      final prev = await executor.execute(
        _decision('step_prev'),
        utterance: 'previous step',
        lang: 'en',
      );
      expect(prev.responseArgs['current'], '1');
      expect(index, 0);

      final pause = await executor.execute(
        _decision('exercise_pause'),
        utterance: 'pause',
        lang: 'en',
      );
      expect(pause.responseKey, 'voice.session_paused');

      final resume = await executor.execute(
        _decision('exercise_pause'),
        utterance: 'resume',
        lang: 'en',
      );
      expect(resume.responseKey, 'voice.session_resumed');
    });

    test('a health session supports next only — prev and pause are honestly unsupported', () async {
      var step = 0;
      stepControls.register(StepSessionHandle(
        kind: 'health',
        onNext: () async {
          step++;
          return StepPosition(
            current: step,
            total: 2,
            finished: step >= 2,
          );
        },
      ));

      final prev = await executor.execute(
        _decision('step_prev'),
        utterance: 'back',
        lang: 'en',
      );
      expect(prev.status, ExecutionStatus.failed);
      expect(prev.responseKey, 'voice.step_action_unsupported');

      final pause = await executor.execute(
        _decision('exercise_pause'),
        utterance: 'pause',
        lang: 'en',
      );
      expect(pause.responseKey, 'voice.step_action_unsupported');

      await executor.execute(_decision('step_next'), utterance: 'next', lang: 'en');
      final finished = await executor.execute(
        _decision('step_next'),
        utterance: 'next',
        lang: 'en',
      );
      expect(finished.responseKey, 'voice.session_finished');
    });
  });

  group('comfort settings', () {
    test('comfort_font steps the font scale up and announces it', () async {
      final outcome = await executor.execute(
        _decision('comfort_font', {'direction': 'up'}),
        utterance: 'bigger font',
        lang: 'en',
      );
      expect(outcome.executed, isTrue);
      expect(actions.fontScaleValue, 'large');
      expect(outcome.responseKey, 'voice.font_now');
      expect(outcome.responseArgs['size'], 'settings.font_large');
    });

    test('comfort_font at the boundary fails honestly', () async {
      actions.fontScaleValue = 'xl';
      final maxed = await executor.execute(
        _decision('comfort_font', {'direction': 'up'}),
        utterance: 'bigger font',
        lang: 'en',
      );
      expect(maxed.status, ExecutionStatus.failed);
      expect(maxed.responseKey, 'voice.font_max');
      expect(actions.fontScaleValue, 'xl');

      actions.fontScaleValue = 'normal';
      final mined = await executor.execute(
        _decision('comfort_font', {'direction': 'down'}),
        utterance: 'smaller font',
        lang: 'en',
      );
      expect(mined.responseKey, 'voice.font_min');
    });

    test('comfort_theme cycles to the next theme, wrapping around', () async {
      final outcome = await executor.execute(
        _decision('comfort_theme'),
        utterance: 'change theme',
        lang: 'en',
      );
      expect(outcome.executed, isTrue);
      expect(actions.themeModeValue, 'dark');
      expect(outcome.responseArgs['theme'], 'settings.theme_dark');

      actions.themeModeValue = 'high_contrast';
      await executor.execute(
        _decision('comfort_theme'),
        utterance: 'change theme',
        lang: 'en',
      );
      expect(actions.themeModeValue, 'light');
    });

    test('comfort_back and comfort_home use the navigator', () async {
      final back = await executor.execute(
        _decision('comfort_back'),
        utterance: 'go back',
        lang: 'en',
      );
      expect(back.executed, isTrue);
      expect(back.responseKey, 'voice.went_back');
      expect(nav.backCalls, 1);

      nav.backResult = false;
      final stuck = await executor.execute(
        _decision('comfort_back'),
        utterance: 'go back',
        lang: 'en',
      );
      expect(stuck.status, ExecutionStatus.failed);
      expect(stuck.responseKey, 'voice.cannot_go_back');

      final home = await executor.execute(
        _decision('comfort_home'),
        utterance: 'home',
        lang: 'en',
      );
      expect(home.executed, isTrue);
      expect(home.responseKey, 'voice.at_home');
      expect(nav.homeCalls, 1);
    });
  });

  group('panic stop', () {
    test('panic_stop runs the sweep and reports success', () async {
      final outcome = await executor.execute(
        _decision('panic_stop'),
        utterance: 'stop everything',
        lang: 'en',
      );
      expect(outcome.executed, isTrue);
      expect(outcome.responseKey, 'voice.panic_stopped');
      expect(actions.panicCalls, 1);
    });

    test('panic_stop reports partial failures honestly', () async {
      actions.panicReport = const PanicStopReport(
        stopped: ['tts'],
        failed: ['stt'],
        errors: {'stt': 'boom'},
      );
      final outcome = await executor.execute(
        _decision('panic_stop'),
        utterance: 'stop everything',
        lang: 'en',
      );
      expect(outcome.responseKey, 'voice.panic_partial');
      expect(outcome.responseArgs['failed'], 'stt');
    });
  });

  group('pipeline integration (real router + real i18n table)', () {
    late FastRouter router;
    late LiveFlowI18n i18n;

    setUpAll(() {
      final raw = jsonDecode(
        File('assets/data/intents.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      router = FastRouter.fromJson(raw);
      i18n = LiveFlowI18n.fromJson(
        jsonDecode(File('assets/data/i18n.json').readAsStringSync())
            as Map<String, dynamic>,
      );
    });

    VoicePipeline buildPipeline(FakeTtsBackend tts) {
      final pipeline = VoicePipeline(
        router: router,
        lifecycle: ModelLifecycleManager(ResourceArbiter()),
        tts: tts,
        stt: FakeSttBackend(),
        lang: 'en',
      );
      pipeline.executor = executor;
      pipeline.resolver = (key, lang, args) => i18n.resolve(key, lang, args: args);
      return pipeline;
    }

    test('a list command really writes and speaks the localized confirmation', () async {
      final tts = FakeTtsBackend();
      final pipeline = buildPipeline(tts);
      final result = await pipeline.handleText('add milk to the shopping list');
      expect(result.intent, 'lists_add');
      expect(result.executed, isTrue);
      expect(result.responseKey, 'voice.list_added');
      expect(actions.addedItems.single.title, 'milk');
      expect(tts.spoken, ['Added milk to the list.']);
    });

    test('a timer command really starts the countdown and speaks the confirmation', () async {
      final tts = FakeTtsBackend();
      final pipeline = buildPipeline(tts);
      final result = await pipeline.handleText('Timer 5 Minuten');
      expect(result.intent, 'timer_set');
      expect(result.executed, isTrue);
      expect(result.responseKey, 'voice.timer_set');
      expect(actions.startedTimers, [const Duration(seconds: 300)]);
      expect(tts.spoken, hasLength(1));
      expect(
        tts.spoken.single,
        i18n.resolve('voice.timer_set', 'en', args: {'duration': '5m'}),
      );
      expect(tts.spoken.single, isNot(contains('duration_sec')));
    });

    test('a surah command really plays and does not talk over the recitation', () async {
      actions.lastPosition = '1:2';
      final tts = FakeTtsBackend();
      final pipeline = buildPipeline(tts);
      final result = await pipeline.handleText('play alafasy');
      expect(result.intent, 'afasy_play');
      expect(result.executed, isTrue);
      expect(backend.played, isNotEmpty);
      expect(backend.played.single, contains('ayat2'));
      // The recitation itself is the answer; the confirmation is text only.
      expect(result.spoken, isFalse);
      expect(tts.spoken, isEmpty);
      expect(result.responseText, contains('Playing surah 1'));
    });
  });

  group('real AppServices integration', () {
    test('voice commands execute against the real services and database', () async {
      final dir = await Directory.systemTemp.createTemp('liveflow_exec_real_');
      final tts = FakeTtsBackend();
      final notificationBackend = _FakeNotificationBackend();
      final services = await AppServices.bootstrap(
        dataRoot: p.join(dir.path, 'data'),
        dbFactory: databaseFactoryFfi,
        deviceProbe: FakeDeviceProbe(testDevice()),
        tts: tts,
        stt: FakeSttBackend(),
        restoreActiveModel: false,
        notificationBackend: notificationBackend,
      );
      try {
        await services.settingsController.setLanguage('de');
        await services.syncVoiceSettings();

        // A list command writes into the REAL user database (with the
        // parsed quantity) and speaks the German confirmation.
        final listResult = await services.voicePipeline
            .handleText('Schreibe 2 kg Mehl auf die Einkaufsliste');
        expect(listResult.intent, 'lists_add');
        expect(listResult.executed, isTrue);
        expect(tts.spoken.last, 'Mehl wurde auf die Liste gesetzt.');
        final tasks = await services.db.listOpenTasks();
        final mehl = tasks.singleWhere((row) => row['title'] == 'Mehl');
        expect(mehl['quantity'], '2 kg');
        expect(mehl['list_type'], 'shopping');

        // The timer really runs through the real stack: the executor
        // schedules the countdown alert with the (fake) OS backend and
        // the timer mirror shows it as active.
        final timerResult =
            await services.voicePipeline.handleText('Timer 5 Minuten');
        expect(timerResult.intent, 'timer_set');
        expect(timerResult.executed, isTrue);
        expect(
          tts.spoken.last,
          services.i18n.resolve('voice.timer_set', 'de', args: {'duration': '5m'}),
        );
        expect(
          notificationBackend.scheduled.keys,
          contains(TimerService.countdownKey),
        );
        expect(services.timers.countdownActive, isTrue);
        await services.timers.cancelCountdown();
        expect(
          notificationBackend.scheduled.keys,
          isNot(contains(TimerService.countdownKey)),
        );

        // The sleep timer also executes through the real stack.
        final sleepOutcome = await services.intentExecutor.execute(
          _decision('sleep_timer', {'minutes': 30}),
          utterance: 'Sleep-Timer 30 Minuten',
          lang: 'de',
        );
        expect(sleepOutcome.executed, isTrue);
        expect(services.timers.sleepActive, isTrue);
        await services.timers.cancelSleepTimer();

        // Theme cycling and the panic sweep run through the REAL
        // executor wired in bootstrap (AppIntentActions over AppServices).
        final themeBefore = services.settings.themeMode;
        final themeOutcome = await services.intentExecutor.execute(
          _decision('comfort_theme'),
          utterance: 'change theme',
          lang: 'de',
        );
        expect(themeOutcome.executed, isTrue);
        expect(services.settings.themeMode, isNot(themeBefore));

        final panicOutcome = await services.intentExecutor.execute(
          _decision('panic_stop'),
          utterance: 'stop everything',
          lang: 'de',
        );
        expect(panicOutcome.executed, isTrue);
        // In the test environment the platform audio channel does not
        // exist, so the media stopper honestly reports a failure and
        // the sweep is partial; on device all three stoppers succeed.
        expect(
          panicOutcome.responseKey,
          anyOf('voice.panic_stopped', 'voice.panic_partial'),
        );
        expect(panicOutcome.data['stopped'], contains('tts'));
      } finally {
        await services.shutdown();
        try {
          dir.deleteSync(recursive: true);
        } catch (_) {}
      }
    });
  });
}
