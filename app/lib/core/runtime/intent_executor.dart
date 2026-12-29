/// Intent execution layer between the [FastRouter] and the app.
///
/// The router classifies 38 intents, but classification alone changes
/// nothing on the device. This layer is the missing actor: every intent
/// either runs against real app services (a list item is written, a surah
/// plays, a screen opens, everything stops) or it answers honestly that
/// it is not available yet. No intent echoes its classification back as
/// if something had happened.
///
/// Docking points for later change-sets:
///  * Volume service: same pattern for the five `volume_*` intents.
///  * Piper/Whisper change nothing here; they sit below the pipeline.
///
/// Handlers depend only on the narrow [IntentActions] port (data/device)
/// and the [IntentNavigator] port (UI). The production implementations
/// live in `core/services/intent_actions.dart` (over `AppServices`) and
/// `features/voice/app_intent_navigator.dart`; tests drive the executor
/// with fakes and verify that actions really happen.
library;

import 'dart:async';

import '../audio/mushaf_audio_controller.dart';
import '../audio/quran_audio_service.dart' show QuranAudioSurahStatus;
import '../device/device_probe.dart';
import '../settings/app_settings.dart';
import '../services/health_service.dart';
import '../services/panic_stop.dart';
import '../services/prayer_service.dart';
import '../services/step_session.dart';
import 'fast_router.dart';

/// What became of one routed intent.
enum ExecutionStatus {
  /// The action really ran (a write happened, playback started, a screen
  /// opened, a setting changed).
  executed,

  /// The feature behind the intent does not exist in the app yet. The
  /// user hears exactly that — never a fake success.
  notAvailable,

  /// The feature exists, but this request could not be carried out
  /// (nothing found, nothing playing, no active session, ...). The
  /// response key names the concrete reason.
  failed,
}

class ExecutionOutcome {
  const ExecutionOutcome._(
    this.status, {
    required this.responseKey,
    this.responseArgs = const {},
    this.data = const {},
    this.suppressSpeech = false,
  });

  factory ExecutionOutcome.executed(
    String responseKey, {
    Map<String, String> responseArgs = const {},
    Map<String, dynamic> data = const {},
    bool suppressSpeech = false,
  }) =>
      ExecutionOutcome._(
        ExecutionStatus.executed,
        responseKey: responseKey,
        responseArgs: responseArgs,
        data: data,
        suppressSpeech: suppressSpeech,
      );

  factory ExecutionOutcome.failed(
    String responseKey, {
    Map<String, String> responseArgs = const {},
    Map<String, dynamic> data = const {},
  }) =>
      ExecutionOutcome._(
        ExecutionStatus.failed,
        responseKey: responseKey,
        responseArgs: responseArgs,
        data: data,
      );

  /// The one honest answer for intents whose feature is not built yet.
  /// [reason] is a machine-readable code for tests and diagnostics; the
  /// user hears the localized `voice.not_available` line.
  factory ExecutionOutcome.notAvailable(String intent, {required String reason}) =>
      ExecutionOutcome._(
        ExecutionStatus.notAvailable,
        responseKey: 'voice.not_available',
        data: {'intent': intent, 'reason': reason},
      );

  final ExecutionStatus status;

  /// i18n key of the user-facing answer (spoken and shown).
  final String responseKey;
  final Map<String, String> responseArgs;

  /// Structured facts about what happened (ids, counts, positions) for
  /// the UI and for tests. Never spoken raw.
  final Map<String, dynamic> data;

  /// True when the action itself already produced the audio (recitation
  /// or read-aloud started): the pipeline must not talk over it with the
  /// written confirmation, which is still shown as text.
  final bool suppressSpeech;

  bool get executed => status == ExecutionStatus.executed;
}

/// UI port: the executor never touches widgets or routes itself.
abstract class IntentNavigator {
  /// Opens a top-level module screen ('mushaf', 'adhkar', 'recipes',
  /// 'kids', 'scribe', 'diary', 'flashcards', 'health', 'prayer',
  /// 'reader', 'briefing', 'emergency') or a shell tab ('models',
  /// 'updates', 'storage', 'settings').
  Future<void> openModule(String moduleId);

  Future<void> openMushaf({int? surah, int? ayah});

  Future<void> openRecipes({String? query});

  Future<void> openKids({String? langCode});

  Future<void> openHealthSession(RoutineSession session, HealthService health);

  /// Goes one step back (closes the voice sheet or pops the top route).
  /// Returns false when there was nothing to go back to.
  Future<bool> goBack();

  /// Returns to the home screen (first route, home tab).
  Future<void> goHome();
}

/// Data/device port: everything a handler may do that is not navigation.
abstract class IntentActions {
  /// Localizes [key] in [lang] (the app i18n table).
  String tr(String key, String lang, {Map<String, String> args = const {}});

  Future<int> addListItem({
    required String title,
    String? quantity,
    required String listType,
  });

  Future<int> addCalendarEvent({
    required String title,
    required DateTime startAt,
  });

  Future<int> addDiaryEntry({
    required String content,
    required String lang,
    required bool rtl,
  });

  /// Total matches over the ENTIRE recipe stock (never capped).
  Future<int> countRecipes(String query);

  Future<int> dueFlashcards();

  Future<List<HealthRoutine>> routines(String lang);

  /// Starts a senior (50+) routine session; null when the device has no
  /// senior routine at all. An unknown [slug] falls back to the first
  /// senior routine.
  Future<({RoutineSession session, HealthService health})?> startSeniorRoutine({
    String? slug,
    required String lang,
  });

  /// The sentence at the reader's current position of the current book,
  /// or null when the library is empty / the book has no sentences.
  Future<({String title, String text, String? langCode})?> readCurrentSentence();

  MushafAudioController get mushafPlayer;

  Future<QuranAudioOverviewLike> audioOverview();

  Future<QuranAudioSurahStatus> audioSurahStatus(int surah);

  /// Last Quran position ('surah:ayah') saved by a voice action, if any.
  Future<String?> lastQuranPosition();

  Future<void> saveQuranPosition(int surah, int ayah);

  /// Today's prayer times with the same settings resolution as the
  /// prayer screen (user > content DB > defaults).
  Future<PrayerTimes> prayerTimesToday();

  /// Fresh device specs (re-probed).
  Future<DeviceSpecs> deviceSpecs();

  String? activeModelName();

  String get fontScale;

  Future<void> setFontScale(String scale);

  String get themeMode;

  Future<void> setThemeMode(String mode);

  Future<void> speak(String text, {String? lang});

  /// Starts the voice countdown timer: an OS-scheduled alert fires at
  /// now + [duration] even if the app is closed (scheduler change-set).
  Future<void> startTimer(Duration duration);

  /// Starts the sleep timer: after [duration], the current playback
  /// (recitation / read-aloud) is stopped.
  Future<void> startSleepTimer(Duration duration);

  /// The panic sweep (TTS, STT, media player) — same registrations as
  /// the emergency screen's "stop everything".
  Future<PanicStopReport> panicStopAll();
}

/// The subset of the audio overview the executor reports.
typedef QuranAudioOverviewLike = ({
  int installedCount,
  int segmentCount,
});

/// One routed intent plus everything its handler may use.
class IntentRequest {
  const IntentRequest({
    required this.decision,
    required this.utterance,
    required this.lang,
    required this.actions,
    required this.stepSessions,
    required this.navigator,
  });

  final RouteDecision decision;
  final String utterance;
  final String lang;
  final IntentActions actions;
  final StepSessionControls stepSessions;
  final IntentNavigator? navigator;

  Map<String, dynamic> get params => decision.params;
}

typedef IntentHandler = Future<ExecutionOutcome> Function(IntentRequest request);

/// Registry + dispatch for all 38 router intents.
///
/// Coverage invariant (asserted by tests): every intent the router can
/// produce is either in [handledIntents] or in [unavailableReasons] —
/// never both, never neither. An intent without an entry would fall back
/// to the honest not-available answer, not to an echo.
class IntentExecutor {
  IntentExecutor({
    required this.actions,
    required this.stepSessions,
    this.navigatorProvider,
  });

  final IntentActions actions;
  final StepSessionControls stepSessions;

  /// The UI registers its navigator while the home screen is alive; a
  /// provider (not a fixed value) so late registration is picked up.
  final IntentNavigator? Function()? navigatorProvider;

  IntentNavigator? get navigator => navigatorProvider?.call();

  /// Intents whose feature does not exist in the app yet, with the
  /// machine-readable reason. Removing an entry here REQUIRES a handler
  /// in [_handlers] — the coverage test enforces the pairing.
  static const Map<String, String> unavailableReasons = {
    // The Mushaf always shows translations; there is no toggle to flip.
    'afasy_translation': 'toggle_missing',
    // The healthy-recipes feature (categories, nutrition estimates) is
    // not part of the app yet.
    'healthy_meals': 'feature_missing',
    'healthy_sweets': 'feature_missing',
    'healthy_goal': 'feature_missing',
    // No volume service / volume channels exist in the app (the three
    // Python channels were never ported).
    'volume_up': 'volume_service_missing',
    'volume_down': 'volume_service_missing',
    'volume_mute': 'volume_service_missing',
    'volume_unmute': 'volume_service_missing',
    'volume_set': 'volume_service_missing',
    // No display/brightness control exists in the app.
    'comfort_display_off': 'display_control_missing',
  };

  late final Map<String, IntentHandler> _handlers = {
    'recipes_search': _recipesSearch,
    'lists_add': _listsAdd,
    'quran_open': _quranOpen,
    'prayer_times': _prayerTimes,
    'kids_open': _kidsOpen,
    'system_status': _systemStatus,
    'book_read': _bookRead,
    'health_routine': _healthRoutine,
    'diary_add': _diaryAdd,
    'flashcard_quiz': _flashcardQuiz,
    'calendar_add': _calendarAdd,
    'scribe_open': _scribeOpen,
    'adhkar_open': _adhkarOpen,
    'afasy_play': _afasyPlay,
    'afasy_status': _afasyStatus,
    'afasy_resume': _afasyResume,
    'afasy_repeat': _afasyRepeat,
    'senior50_routine': _seniorRoutine,
    'step_next': (req) => _stepMove(req, action: 'next'),
    'step_prev': (req) => _stepMove(req, action: 'previous'),
    'exercise_pause': (req) => _stepMove(req, action: 'pause'),
    'comfort_back': _comfortBack,
    'comfort_home': _comfortHome,
    'comfort_font': _comfortFont,
    'comfort_theme': _comfortTheme,
    'panic_stop': _panicStop,
    'timer_set': _timerSet,
    'sleep_timer': _sleepTimer,
  };

  Set<String> get handledIntents => _handlers.keys.toSet();

  Set<String> get unavailableIntents => unavailableReasons.keys.toSet();

  Future<ExecutionOutcome> execute(
    RouteDecision decision, {
    required String utterance,
    required String lang,
  }) async {
    final reason = unavailableReasons[decision.intent];
    if (reason != null) {
      return ExecutionOutcome.notAvailable(decision.intent, reason: reason);
    }
    final handler = _handlers[decision.intent];
    if (handler == null) {
      return ExecutionOutcome.notAvailable(decision.intent, reason: 'no_handler');
    }
    try {
      return await handler(IntentRequest(
        decision: decision,
        utterance: utterance,
        lang: lang,
        actions: actions,
        stepSessions: stepSessions,
        navigator: navigator,
      ));
    } catch (error) {
      // A broken action must surface as an honest failure, never as a
      // fake success and never as a crash of the voice sheet.
      return ExecutionOutcome.failed(
        'voice.action_failed',
        data: {'intent': decision.intent, 'error': '$error'},
      );
    }
  }

  ExecutionOutcome _navigationFailed([Map<String, dynamic> data = const {}]) =>
      ExecutionOutcome.failed('voice.navigation_failed', data: data);

  // ---------------------------------------------------------------------
  // Recipes
  // ---------------------------------------------------------------------

  Future<ExecutionOutcome> _recipesSearch(IntentRequest req) async {
    final query = (req.params['query'] as String?)?.trim() ?? '';
    final count = await req.actions.countRecipes(query);
    final nav = req.navigator;
    if (query.isEmpty) {
      if (nav == null) return _navigationFailed({'count': count});
      await nav.openRecipes();
      return ExecutionOutcome.executed(
        'voice.recipes_opened',
        responseArgs: {'count': '$count'},
        data: {'count': count},
      );
    }
    if (count == 0) {
      return ExecutionOutcome.failed(
        'voice.recipes_none',
        responseArgs: {'query': query},
        data: {'count': 0, 'query': query},
      );
    }
    if (nav == null) return _navigationFailed({'count': count, 'query': query});
    await nav.openRecipes(query: query);
    return ExecutionOutcome.executed(
      'voice.recipes_found',
      responseArgs: {'count': '$count', 'query': query},
      data: {'count': count, 'query': query},
    );
  }

  // ---------------------------------------------------------------------
  // Lists & calendar (Briefing data)
  // ---------------------------------------------------------------------

  static bool _looksLikeShopping(String utterance) {
    final low = utterance.toLowerCase();
    return const ['einkauf', 'shopping', 'kaufe', 'kaufen', 'buy', 'اشتري', 'شراء']
        .any(low.contains);
  }

  Future<ExecutionOutcome> _listsAdd(IntentRequest req) async {
    final title = (req.params['title'] as String?)?.trim() ?? '';
    if (title.isEmpty) {
      return ExecutionOutcome.failed('voice.list_item_missing');
    }
    final amount = req.params['amount'];
    final unit = req.params['unit'] as String?;
    String? quantity;
    if (amount is num) {
      final amountText =
          amount == amount.roundToDouble() ? '${amount.toInt()}' : '$amount';
      quantity = unit == null ? amountText : '$amountText $unit';
    }
    final listType = _looksLikeShopping(req.utterance) ? 'shopping' : 'todo';
    final id = await req.actions.addListItem(
      title: title,
      quantity: quantity,
      listType: listType,
    );
    return ExecutionOutcome.executed(
      'voice.list_added',
      responseArgs: {'item': title},
      data: {
        'id': id,
        'listType': listType,
        'quantity': ?quantity,
      },
    );
  }

  Future<ExecutionOutcome> _calendarAdd(IntentRequest req) async {
    // Same quick-add convention as the Briefing screen itself: the
    // utterance becomes the title, the start is now + 1 hour (the router
    // extracts no date/time; a full appointment editor is change-set 9).
    final title = req.utterance.trim();
    final start = DateTime.now().add(const Duration(hours: 1));
    final id = await req.actions.addCalendarEvent(title: title, startAt: start);
    final time =
        '${start.hour.toString().padLeft(2, '0')}:${start.minute.toString().padLeft(2, '0')}';
    return ExecutionOutcome.executed(
      'voice.calendar_added',
      responseArgs: {'title': title, 'time': time},
      data: {'id': id, 'start': start.toIso8601String()},
    );
  }

  // ---------------------------------------------------------------------
  // Timers (scheduler change-set: real handlers, no longer unavailable)
  // ---------------------------------------------------------------------

  /// Compact spoken duration in the prayer screen's style: `2h 5m`,
  /// `5m`, `45s`.
  static String _spokenDuration(Duration d) {
    final hours = d.inHours;
    final minutes = d.inMinutes % 60;
    final seconds = d.inSeconds % 60;
    if (hours > 0) return '${hours}h ${minutes}m';
    if (minutes > 0) return '${minutes}m';
    return '${seconds}s';
  }

  Future<ExecutionOutcome> _timerSet(IntentRequest req) async {
    // The router extracts `duration_sec`; without a duration there is
    // nothing honest to schedule — ask back instead of guessing.
    final raw = req.params['duration_sec'];
    final seconds = raw is num ? raw.toInt() : null;
    if (seconds == null || seconds <= 0) {
      return ExecutionOutcome.failed('voice.timer_no_duration');
    }
    final duration = Duration(seconds: seconds);
    await req.actions.startTimer(duration);
    return ExecutionOutcome.executed(
      'voice.timer_set',
      responseArgs: {'duration': _spokenDuration(duration)},
      data: {'seconds': seconds},
    );
  }

  Future<ExecutionOutcome> _sleepTimer(IntentRequest req) async {
    // The router extracts `minutes`; the sleep timer stops the current
    // playback (recitation / read-aloud) when it expires.
    final raw = req.params['minutes'];
    final minutes = raw is num ? raw.toInt() : null;
    if (minutes == null || minutes <= 0) {
      return ExecutionOutcome.failed('voice.sleep_timer_no_duration');
    }
    await req.actions.startSleepTimer(Duration(minutes: minutes));
    return ExecutionOutcome.executed(
      'voice.sleep_timer_set',
      responseArgs: {'minutes': '$minutes'},
      data: {'minutes': minutes},
    );
  }

  // ---------------------------------------------------------------------
  // Diary
  // ---------------------------------------------------------------------

  static String _diaryContent(String utterance) {
    final trimmed = utterance.trim();
    final stripped = trimmed.replaceFirst(
      RegExp(
        r'^(tagebuch|diary|journal|يوميات)\s*[:,\-]?\s*',
        caseSensitive: false,
      ),
      '',
    );
    return stripped.trim().isEmpty ? trimmed : stripped.trim();
  }

  Future<ExecutionOutcome> _diaryAdd(IntentRequest req) async {
    final content = _diaryContent(req.utterance);
    final baseLang = req.lang.split('-').first.toLowerCase();
    final rtl = const {'ar', 'he', 'fa', 'ur'}.contains(baseLang);
    final id = await req.actions.addDiaryEntry(
      content: content,
      lang: req.lang,
      rtl: rtl,
    );
    return ExecutionOutcome.executed('voice.diary_added', data: {'id': id});
  }

  // ---------------------------------------------------------------------
  // Quran: open, play, resume, repeat, status
  // ---------------------------------------------------------------------

  Future<ExecutionOutcome> _quranOpen(IntentRequest req) async {
    final nav = req.navigator;
    if (nav == null) return _navigationFailed();
    final surah = req.params['surah'] as int?;
    final ayah = req.params['ayah'] as int?;
    final page = req.params['page'] as int?;
    if (surah == null && page != null) {
      // The app has no page-based navigation (surah/ayah only) — say so
      // instead of opening something else and claiming the page.
      return ExecutionOutcome.failed(
        'voice.quran_page_unsupported',
        data: {'page': page},
      );
    }
    await nav.openMushaf(surah: surah, ayah: ayah);
    if (surah != null) {
      await req.actions.saveQuranPosition(surah, ayah ?? 1);
      return ExecutionOutcome.executed(
        'voice.quran_opened',
        responseArgs: {'surah': '$surah'},
        data: {'surah': surah, 'ayah': ?ayah},
      );
    }
    return ExecutionOutcome.executed('voice.mushaf_opened');
  }

  int _currentAyahNumber(MushafAudioController player) {
    final key = player.currentAyahKey;
    if (key == null) return 1;
    final parts = key.split(':');
    return parts.length == 2 ? (int.tryParse(parts[1]) ?? 1) : 1;
  }

  ExecutionOutcome _playingOutcome(IntentRequest req, MushafAudioController player) {
    final surah = player.surahNumber;
    final ayah = _currentAyahNumber(player);
    return ExecutionOutcome.executed(
      'voice.afasy_playing',
      responseArgs: {'surah': '$surah', 'ayah': '$ayah'},
      data: {'surah': surah, 'ayah': ayah},
      suppressSpeech: true,
    );
  }

  /// Plays whatever [MushafAudioController] currently has loaded; the
  /// caller loaded the surah (or verified one is loaded).
  Future<ExecutionOutcome> _playLoaded(IntentRequest req) async {
    final player = req.actions.mushafPlayer;
    final ok = await player.play();
    if (!ok) {
      return ExecutionOutcome.failed(
        'voice.afasy_not_downloaded',
        responseArgs: {'surah': '${player.surahNumber}'},
        data: {'surah': player.surahNumber},
      );
    }
    await req.actions.saveQuranPosition(
      player.surahNumber,
      _currentAyahNumber(player),
    );
    return _playingOutcome(req, player);
  }

  ({int surah, int ayah})? _parsePosition(String? raw) {
    if (raw == null) return null;
    final parts = raw.split(':');
    if (parts.length != 2) return null;
    final surah = int.tryParse(parts[0]);
    final ayah = int.tryParse(parts[1]);
    if (surah == null || ayah == null) return null;
    return (surah: surah, ayah: ayah);
  }

  Future<ExecutionOutcome> _afasyPlay(IntentRequest req) async {
    final player = req.actions.mushafPlayer;
    final surah = req.params['surah'] as int?;
    final ayah = req.params['ayah'] as int?;
    if (surah != null) {
      await player.loadSurah(surah, initialAyah: ayah);
      return _playLoaded(req);
    }
    if (player.hasSegments) {
      if (player.state == MushafAudioState.paused) {
        await player.resume();
        if (player.isPlaying) {
          await req.actions.saveQuranPosition(
            player.surahNumber,
            _currentAyahNumber(player),
          );
          return _playingOutcome(req, player);
        }
      }
      return _playLoaded(req);
    }
    final last = _parsePosition(await req.actions.lastQuranPosition());
    if (last != null) {
      await player.loadSurah(last.surah, initialAyah: last.ayah);
      return _playLoaded(req);
    }
    return ExecutionOutcome.failed('voice.nothing_to_play');
  }

  Future<ExecutionOutcome> _afasyResume(IntentRequest req) async {
    final player = req.actions.mushafPlayer;
    if (player.hasSegments) {
      if (player.isPlaying) return _playingOutcome(req, player);
      if (player.state == MushafAudioState.paused) {
        await player.resume();
        if (player.isPlaying) {
          await req.actions.saveQuranPosition(
            player.surahNumber,
            _currentAyahNumber(player),
          );
          return _playingOutcome(req, player);
        }
      }
      return _playLoaded(req);
    }
    final last = _parsePosition(await req.actions.lastQuranPosition());
    if (last == null) {
      return ExecutionOutcome.failed('voice.nothing_to_resume');
    }
    await player.loadSurah(last.surah, initialAyah: last.ayah);
    return _playLoaded(req);
  }

  Future<ExecutionOutcome> _afasyRepeat(IntentRequest req) async {
    final player = req.actions.mushafPlayer;
    if (!player.hasSegments) {
      return ExecutionOutcome.failed('voice.nothing_playing');
    }
    while (player.repeatMode != MushafRepeatMode.one) {
      player.cycleRepeat();
    }
    final wasActive = player.state == MushafAudioState.playing ||
        player.state == MushafAudioState.paused;
    if (wasActive) {
      // Restart the current ayah; with repeat-one on it now loops.
      await player.selectAyah(_currentAyahNumber(player));
    }
    return ExecutionOutcome.executed(
      'voice.afasy_repeat_on',
      data: {'ayah': _currentAyahNumber(player)},
      suppressSpeech: wasActive,
    );
  }

  Future<ExecutionOutcome> _afasyStatus(IntentRequest req) async {
    final surah = req.params['surah'] as int?;
    if (surah != null) {
      final status = await req.actions.audioSurahStatus(surah);
      return ExecutionOutcome.executed(
        'voice.afasy_status_surah',
        responseArgs: {
          'surah': '$surah',
          'installed': '${status.installed}',
          'total': '${status.total}',
        },
        data: {'surah': surah, 'installed': status.installed, 'total': status.total},
      );
    }
    final overview = await req.actions.audioOverview();
    return ExecutionOutcome.executed(
      'voice.afasy_status',
      responseArgs: {
        'installed': '${overview.installedCount}',
        'total': '${overview.segmentCount}',
      },
      data: {
        'installed': overview.installedCount,
        'total': overview.segmentCount,
      },
    );
  }

  // ---------------------------------------------------------------------
  // Prayer times
  // ---------------------------------------------------------------------

  Future<ExecutionOutcome> _prayerTimes(IntentRequest req) async {
    final times = await req.actions.prayerTimesToday();
    final named = req.params['prayer'] as String?;
    if (named != null) {
      return ExecutionOutcome.executed(
        'voice.prayer_at',
        responseArgs: {
          'prayer': req.actions.tr('prayer.$named', req.lang),
          'time': times.clock(named),
        },
        data: {'prayer': named, 'minutes': times.minutesOf(named)},
      );
    }
    final now = DateTime.now();
    final nowMinutes = now.hour * 60 + now.minute;
    var next = 'fajr';
    for (final name in const ['fajr', 'sunrise', 'dhuhr', 'asr', 'maghrib', 'isha']) {
      if (times.minutesOf(name) > nowMinutes) {
        next = name;
        break;
      }
    }
    return ExecutionOutcome.executed(
      'voice.prayer_next',
      responseArgs: {
        'prayer': req.actions.tr('prayer.$next', req.lang),
        'time': times.clock(next),
      },
      data: {'prayer': next, 'minutes': times.minutesOf(next)},
    );
  }

  // ---------------------------------------------------------------------
  // Navigation-only module opens
  // ---------------------------------------------------------------------

  Future<ExecutionOutcome> _kidsOpen(IntentRequest req) async {
    final nav = req.navigator;
    if (nav == null) return _navigationFailed();
    await nav.openKids(langCode: req.params['lang_code'] as String?);
    return ExecutionOutcome.executed('voice.kids_opened');
  }

  Future<ExecutionOutcome> _scribeOpen(IntentRequest req) async {
    final nav = req.navigator;
    if (nav == null) return _navigationFailed();
    await nav.openModule('scribe');
    return ExecutionOutcome.executed('voice.scribe_opened');
  }

  Future<ExecutionOutcome> _adhkarOpen(IntentRequest req) async {
    final nav = req.navigator;
    if (nav == null) return _navigationFailed();
    await nav.openModule('adhkar');
    return ExecutionOutcome.executed('voice.adhkar_opened');
  }

  Future<ExecutionOutcome> _healthRoutine(IntentRequest req) async {
    // The router extracts no routine choice for this intent (the senior
    // variant has its own intent with slug extraction and DOES start a
    // session). The honest execution is opening the module and reporting
    // what is available — never starting an arbitrary workout.
    final routines = await req.actions.routines(req.lang);
    final nav = req.navigator;
    if (nav == null) return _navigationFailed({'count': routines.length});
    await nav.openModule('health');
    return ExecutionOutcome.executed(
      'voice.routines_opened',
      responseArgs: {'count': '${routines.length}'},
      data: {'count': routines.length},
    );
  }

  Future<ExecutionOutcome> _seniorRoutine(IntentRequest req) async {
    final nav = req.navigator;
    if (nav == null) return _navigationFailed();
    final started = await req.actions.startSeniorRoutine(
      slug: req.params['slug'] as String?,
      lang: req.lang,
    );
    if (started == null) {
      return ExecutionOutcome.failed('voice.no_routine');
    }
    await nav.openHealthSession(started.session, started.health);
    return ExecutionOutcome.executed(
      'voice.routine_started',
      responseArgs: {'title': started.session.title},
      data: {'slug': started.session.slug},
    );
  }

  Future<ExecutionOutcome> _flashcardQuiz(IntentRequest req) async {
    final due = await req.actions.dueFlashcards();
    final nav = req.navigator;
    if (nav == null) return _navigationFailed({'due': due});
    await nav.openModule('flashcards');
    if (due > 0) {
      return ExecutionOutcome.executed(
        'voice.flashcards_due',
        responseArgs: {'count': '$due'},
        data: {'due': due},
      );
    }
    return ExecutionOutcome.executed(
      'voice.flashcards_none_due',
      data: {'due': 0},
    );
  }

  // ---------------------------------------------------------------------
  // Reader (book_read)
  // ---------------------------------------------------------------------

  Future<ExecutionOutcome> _bookRead(IntentRequest req) async {
    final current = await req.actions.readCurrentSentence();
    if (current == null) {
      return ExecutionOutcome.failed('voice.no_book');
    }
    try {
      await req.actions.speak(current.text, lang: current.langCode);
    } catch (_) {
      return ExecutionOutcome.failed(
        'voice.action_failed',
        data: {'stage': 'speak'},
      );
    }
    final nav = req.navigator;
    if (nav != null) await nav.openModule('reader');
    return ExecutionOutcome.executed(
      'voice.book_reading',
      responseArgs: {'title': current.title},
      data: {'title': current.title},
      suppressSpeech: true,
    );
  }

  // ---------------------------------------------------------------------
  // System status
  // ---------------------------------------------------------------------

  Future<ExecutionOutcome> _systemStatus(IntentRequest req) async {
    final specs = await req.actions.deviceSpecs();
    final model = req.actions.activeModelName() ??
        req.actions.tr('voice.no_active_model', req.lang);
    return ExecutionOutcome.executed(
      'voice.status_report',
      responseArgs: {
        'battery': '${specs.batteryPercent.round()}',
        'ram': '${specs.availableRamMb.round()}',
        'storage': (specs.freeStorageMb / 1024).toStringAsFixed(1),
        'model': model,
      },
      data: {
        'batteryPercent': specs.batteryPercent,
        'availableRamMb': specs.availableRamMb,
        'freeStorageMb': specs.freeStorageMb,
      },
    );
  }

  // ---------------------------------------------------------------------
  // Step sessions (health routine / cook mode)
  // ---------------------------------------------------------------------

  Future<ExecutionOutcome> _stepMove(
    IntentRequest req, {
    required String action,
  }) async {
    final handle = req.stepSessions.active;
    if (handle == null) {
      return ExecutionOutcome.failed('voice.no_active_session');
    }
    final callback = switch (action) {
      'next' => handle.onNext,
      'previous' => handle.onPrevious,
      _ => handle.onTogglePause,
    };
    if (callback == null) {
      return ExecutionOutcome.failed(
        'voice.step_action_unsupported',
        data: {'action': action, 'kind': handle.kind},
      );
    }
    final pos = await callback();
    if (pos == null) {
      return ExecutionOutcome.failed(
        'voice.step_not_possible',
        data: {'action': action, 'kind': handle.kind},
      );
    }
    final data = {
      'action': action,
      'kind': handle.kind,
      'current': pos.current,
      'total': pos.total,
      'finished': pos.finished,
    };
    if (action == 'pause') {
      return ExecutionOutcome.executed(
        pos.paused == true ? 'voice.session_paused' : 'voice.session_resumed',
        data: data,
      );
    }
    if (pos.finished) {
      return ExecutionOutcome.executed('voice.session_finished', data: data);
    }
    return ExecutionOutcome.executed(
      'voice.step_position',
      responseArgs: {'current': '${pos.current}', 'total': '${pos.total}'},
      data: data,
    );
  }

  // ---------------------------------------------------------------------
  // Comfort: back / home / font / theme
  // ---------------------------------------------------------------------

  Future<ExecutionOutcome> _comfortBack(IntentRequest req) async {
    final nav = req.navigator;
    if (nav == null) return _navigationFailed();
    final ok = await nav.goBack();
    return ok
        ? ExecutionOutcome.executed('voice.went_back')
        : ExecutionOutcome.failed('voice.cannot_go_back');
  }

  Future<ExecutionOutcome> _comfortHome(IntentRequest req) async {
    final nav = req.navigator;
    if (nav == null) return _navigationFailed();
    await nav.goHome();
    return ExecutionOutcome.executed('voice.at_home');
  }

  Future<ExecutionOutcome> _comfortFont(IntentRequest req) async {
    final direction = (req.params['direction'] as String?) ?? 'up';
    final scales = AppSettings.fontScales;
    final index = scales.indexOf(req.actions.fontScale);
    final target = direction == 'down' ? index - 1 : index + 1;
    if (target < 0) return ExecutionOutcome.failed('voice.font_min');
    if (target >= scales.length) {
      return ExecutionOutcome.failed('voice.font_max');
    }
    await req.actions.setFontScale(scales[target]);
    return ExecutionOutcome.executed(
      'voice.font_now',
      responseArgs: {
        'size': req.actions.tr('settings.font_${scales[target]}', req.lang),
      },
      data: {'scale': scales[target]},
    );
  }

  Future<ExecutionOutcome> _comfortTheme(IntentRequest req) async {
    final modes = AppSettings.themeModes;
    final index = modes.indexOf(req.actions.themeMode);
    final next = modes[(index + 1) % modes.length];
    await req.actions.setThemeMode(next);
    return ExecutionOutcome.executed(
      'voice.theme_now',
      responseArgs: {
        'theme': req.actions.tr('settings.theme_$next', req.lang),
      },
      data: {'theme': next},
    );
  }

  // ---------------------------------------------------------------------
  // Panic stop
  // ---------------------------------------------------------------------

  Future<ExecutionOutcome> _panicStop(IntentRequest req) async {
    final report = await req.actions.panicStopAll();
    if (report.failed.isEmpty) {
      return ExecutionOutcome.executed(
        'voice.panic_stopped',
        data: {'stopped': report.stopped},
      );
    }
    return ExecutionOutcome.executed(
      'voice.panic_partial',
      responseArgs: {'failed': report.failed.join(', ')},
      data: {'stopped': report.stopped, 'failed': report.failed},
    );
  }
}
