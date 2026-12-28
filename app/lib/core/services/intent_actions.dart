/// Production implementation of the voice executor's data/device port
/// ([IntentActions]) over [AppServices].
///
/// It constructs the same feature services the screens construct
/// (DiaryService, HealthService, FlashcardService, ReaderService) from
/// the same database handles, so a voice action and the corresponding
/// screen always act on the same data.
library;

import 'dart:async';

import '../audio/mushaf_audio_controller.dart';
import '../audio/quran_audio_service.dart' show QuranAudioSurahStatus;
import '../db/content_repository.dart' show PrayerSettingsSnapshot;
import '../device/device_probe.dart';
import '../runtime/intent_executor.dart';
import 'app_services.dart';
import 'diary_service.dart';
import 'flashcard_service.dart';
import 'health_service.dart';
import 'panic_stop.dart';
import 'prayer_service.dart';
import 'reader_service.dart';

class AppIntentActions implements IntentActions {
  AppIntentActions(this.services);

  final AppServices services;

  /// One HealthService for voice-started sessions: a started session
  /// lives in the service's session map, so the screen pushed with it
  /// must receive this very instance.
  late final HealthService _health = HealthService(services.db.db);

  @override
  String tr(String key, String lang, {Map<String, String> args = const {}}) =>
      services.i18n.resolve(key, lang, args: args);

  @override
  Future<int> addListItem({
    required String title,
    String? quantity,
    required String listType,
  }) =>
      services.db.addTask(title: title, listType: listType, quantity: quantity);

  @override
  Future<int> addCalendarEvent({
    required String title,
    required DateTime startAt,
  }) =>
      services.db.addCalendarEvent(title: title, startAt: startAt);

  @override
  Future<int> addDiaryEntry({
    required String content,
    required String lang,
    required bool rtl,
  }) async {
    final result = await DiaryService(services.db.db).addEntry(
      langCode: lang,
      textDir: rtl ? 'rtl' : 'ltr',
      content: content,
      sourceType: 'voice',
    );
    return result.id;
  }

  @override
  Future<int> countRecipes(String query) => services.content.countRecipes(query);

  @override
  Future<int> dueFlashcards() =>
      FlashcardService(services.db.db).dueCount();

  @override
  Future<List<HealthRoutine>> routines(String lang) => _health.routines(lang: lang);

  @override
  Future<({RoutineSession session, HealthService health})?> startSeniorRoutine({
    String? slug,
    required String lang,
  }) async {
    final all = await _health.routines(lang: lang);
    final seniors = all.where((routine) => routine.isSenior).toList();
    if (seniors.isEmpty) return null;
    HealthRoutine? chosen;
    if (slug != null) {
      for (final routine in seniors) {
        if (routine.slug == slug) {
          chosen = routine;
          break;
        }
      }
    }
    chosen ??= seniors.first;
    final session = await _health.startRoutine(chosen.slug, lang: lang);
    return (session: session, health: _health);
  }

  @override
  Future<({String title, String text, String? langCode})?>
      readCurrentSentence() async {
    final reader = ReaderService(services.db);
    final library = await reader.library();
    if (library.isEmpty) return null;
    // Most recently read book first (the service sorts by last_read_at),
    // preferring a book already in progress.
    ReaderBook book = library.first;
    for (final candidate in library) {
      if (candidate.status == 'reading') {
        book = candidate;
        break;
      }
    }
    final position = await reader.openBook(book.id);
    final sentence = position.sentenceRow;
    if (sentence == null) return null;
    final aloud = await reader.readAloud(sentence.id);
    return (title: book.title, text: aloud.text, langCode: aloud.langCode);
  }

  @override
  MushafAudioController get mushafPlayer => services.mushafPlayer;

  @override
  Future<QuranAudioOverviewLike> audioOverview() async {
    final overview = await services.audioService.overview();
    return (
      installedCount: overview.installedCount,
      segmentCount: overview.segmentCount,
    );
  }

  @override
  Future<QuranAudioSurahStatus> audioSurahStatus(int surah) =>
      services.audioService.surahStatus(surah);

  static const String _lastPositionKey = 'mushaf.last_position';

  @override
  Future<String?> lastQuranPosition() =>
      services.db.getUpdateState(_lastPositionKey);

  @override
  Future<void> saveQuranPosition(int surah, int ayah) =>
      services.db.setUpdateState(_lastPositionKey, '$surah:$ayah');

  @override
  Future<PrayerTimes> prayerTimesToday() async {
    // Mirrors PrayerScreen's resolution exactly: user settings (update
    // state KV) > bundled prayer_settings > built-in defaults.
    PrayerSettingsSnapshot? contentRow;
    try {
      contentRow = await services.content.getPrayerSettings();
    } catch (_) {
      contentRow = null;
    }
    UserPrayerSettings? user;
    final stored = await services.db.getUpdateState('prayer.settings');
    if (stored != null && stored.isNotEmpty) {
      user = UserPrayerSettings.tryParse(stored);
    }
    final settings = EffectivePrayerSettings.resolve(content: contentRow, user: user);
    final now = DateTime.now();
    return const PrayerService().prayerTimes(
      date: DateTime(now.year, now.month, now.day),
      latitude: settings.latitude,
      longitude: settings.longitude,
      method: settings.method,
      asr: settings.asrJuristic,
      tzOffsetHours: now.timeZoneOffset.inMinutes / 60.0,
    );
  }

  @override
  Future<DeviceSpecs> deviceSpecs() async {
    await services.refreshDevice();
    return services.deviceSpecs;
  }

  @override
  String? activeModelName() {
    final id = services.settings.activeModelId;
    if (id == null) return null;
    return services.registry.byId(id)?.name ?? id;
  }

  @override
  String get fontScale => services.settings.fontScale;

  @override
  Future<void> setFontScale(String scale) =>
      services.settingsController.setFontScale(scale);

  @override
  String get themeMode => services.settings.themeMode;

  @override
  Future<void> setThemeMode(String mode) =>
      services.settingsController.setTheme(mode);

  @override
  Future<void> speak(String text, {String? lang}) =>
      services.tts.speak(text, lang: lang);

  @override
  Future<PanicStopReport> panicStopAll() => services.panicStopAll();
}
