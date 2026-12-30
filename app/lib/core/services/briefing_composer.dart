/// The composed daily briefing (change-set 8) — a port of the Python
/// core's `daily_briefing.compose(lang)` (docs/LIVEFLOW_OS_COMPLETE_
/// OVERVIEW.md §"daily_briefing"): appointments, open tasks, prayer
/// times and the device-independent local state, assembled from
/// templates in the app language and meant to be READ ALOUD as well as
/// shown. Sections without data are skipped (the Python contract:
/// "degradiert ohne Services — leere Abschnitte statt Fehler"), never
/// padded with invented content.
///
/// Weather (Phase 4): the CS8 composer deliberately had NO weather
/// section (offline there is no weather source, and the old static
/// placeholder line pretended otherwise). Phase 4 adds weather as an
/// OPT-IN online widget (Fouaad's work order): it appears only when
/// the user enabled it (`BriefingInput.weatherRequested`), carries
/// the fetched value WITH its age, and degrades to an explicit
/// "unavailable" line — still never an invented or silently stale
/// value. While the widget is off, the briefing stays fully offline.
///
/// The composer is pure: data in, lines out. Texts are resolved through
/// the injected [resolver] (key + args), exactly like the alert
/// planners, so the service stays free of the i18n store and is
/// unit-testable against fixture data in any language.
library;

import '../i18n/number_format.dart';
import 'prayer_service.dart';
import 'weather.dart';

/// Everything the briefing is composed from. Assembled by the briefing
/// screen from the real services (prayer service, user DB, senior
/// medication plan, timer service).
class BriefingInput {
  const BriefingInput({
    required this.now,
    this.todayTimes,
    this.tomorrowTimes,
    this.todaysEvents = const [],
    this.openTaskCount = 0,
    this.dueMeds = const [],
    this.medsConfirmedToday = false,
    this.countdownRemaining,
    this.sleepRemaining,
    this.weatherRequested = false,
    this.weather,
  });

  final DateTime now;

  /// Today's prayer times; null when they cannot be computed (polar
  /// day/night edge) — the prayer section is then skipped, not faked.
  final PrayerTimes? todayTimes;

  /// Tomorrow's times, for the "next prayer" once today's are over.
  final PrayerTimes? tomorrowTimes;

  /// Today's calendar events (title + local start), in start order.
  final List<({String title, DateTime startAt})> todaysEvents;

  /// Number of open (not-done) tasks.
  final int openTaskCount;

  /// Medications due now and not yet confirmed today.
  final List<String> dueMeds;

  /// True when at least one medication was due today and every due one
  /// is confirmed (the "all confirmed" line replaces the due line).
  final bool medsConfirmedToday;

  /// True when the user enabled the optional weather widget. Only
  /// then does the briefing carry a weather line at all: the fetched
  /// [weather] value, or the honest unavailable line when [weather]
  /// is null (offline and no usable cache).
  final bool weatherRequested;

  /// The current conditions as resolved by the weather service
  /// (fresh fetch or timestamped cache), null when unavailable.
  final WeatherNow? weather;

  /// Remaining time of the running countdown timer, if any.
  final Duration? countdownRemaining;

  /// Remaining time of the running sleep timer, if any.
  final Duration? sleepRemaining;
}

/// The composed briefing: display lines plus the exact text the
/// read-aloud button speaks.
class ComposedBriefing {
  const ComposedBriefing({
    required this.lines,
    required this.spokenText,
    this.nextPrayerName,
    this.nextPrayerClock,
  });

  /// One display line per fact, in briefing order (next prayer,
  /// events, tasks, medications, timers).
  final List<String> lines;

  /// Greeting + lines, joined into speakable sentences.
  final String spokenText;

  /// The next prayer's i18n-resolved name and localized clock, for the
  /// prayer card's highlight (null when no times are computable).
  final String? nextPrayerName;
  final String? nextPrayerClock;
}

/// Resolves an i18n key with placeholder args in the briefing language.
typedef BriefingResolver = String Function(
  String key, [
  Map<String, String>? args,
]);

class BriefingComposer {
  /// Composes the briefing for [lang] from [input]. [resolve] is bound
  /// to [lang] by the caller.
  static ComposedBriefing compose(
    BriefingInput input, {
    required BriefingResolver resolve,
    required String lang,
  }) {
    final lines = <String>[];
    String? nextName;
    String? nextClock;

    // --- Prayer: next prayer (same rule as the prayer screen: walk
    // today's order, then tomorrow's fajr). ---
    final today = input.todayTimes;
    if (today != null) {
      final nowMinutes = input.now.hour * 60 + input.now.minute;
      String? foundName;
      PrayerTimes? foundTimes;
      for (final name in PrayerTimes.order) {
        if (today.minutesOf(name) > nowMinutes ||
            (today.minutesOf(name) == nowMinutes &&
                input.now.second == 0)) {
          foundName = name;
          foundTimes = today;
          break;
        }
      }
      if (foundName == null && input.tomorrowTimes != null) {
        foundName = 'fajr';
        foundTimes = input.tomorrowTimes;
      }
      if (foundName != null && foundTimes != null) {
        nextName = resolve('prayer.$foundName');
        nextClock = foundTimes.clockForLang(foundName, lang);
        lines.add(resolve('briefing.next_prayer', {
          'name': nextName,
          'time': nextClock,
        }));
      }
    }

    // --- Weather (opt-in widget only): value WITH its age, or the
    // honest unavailable line. Never shown while the widget is off. ---
    if (input.weatherRequested) {
      final weather = input.weather;
      if (weather == null) {
        lines.add(resolve('briefing.weather_unavailable'));
      } else {
        final condition = resolve(
          'briefing.weather_${weatherConditionBucket(weather.weatherCode)}',
        );
        var line = resolve('briefing.weather_line', {
          'temp': localizedDigits('${weather.temperatureC.round()}', lang),
          'condition': condition,
        });
        if (!weather.isFresh(input.now)) {
          line = '$line ${resolve('briefing.weather_stale', {
                'hours': localizedDigits(
                  '${weather.age(input.now).inHours}',
                  lang,
                ),
              })}';
        }
        lines.add(line);
      }
    }

    // --- Today's appointments. ---
    if (input.todaysEvents.isEmpty) {
      lines.add(resolve('briefing.events_none_today'));
    } else {
      for (final event in input.todaysEvents) {
        final clock = formatClockForLang(
          '${event.startAt.hour.toString().padLeft(2, '0')}:'
          '${event.startAt.minute.toString().padLeft(2, '0')}',
          lang,
        );
        lines.add(resolve('briefing.event_line', {
          'time': clock,
          'title': event.title,
        }));
      }
    }

    // --- Open tasks. ---
    lines.add(input.openTaskCount > 0
        ? resolve('briefing.tasks_open', {
            'count': localizedDigits('${input.openTaskCount}', lang),
          })
        : resolve('briefing.tasks_none'));

    // --- Medications. ---
    if (input.dueMeds.isNotEmpty) {
      lines.add(resolve('briefing.meds_due', {
        'names': input.dueMeds.join(', '),
      }));
    } else if (input.medsConfirmedToday) {
      lines.add(resolve('briefing.meds_ok'));
    }

    // --- Running timers. ---
    final countdown = input.countdownRemaining;
    if (countdown != null && countdown > Duration.zero) {
      lines.add(resolve('briefing.timer_line', {
        'minutes': localizedDigits('${_ceilMinutes(countdown)}', lang),
      }));
    }
    final sleep = input.sleepRemaining;
    if (sleep != null && sleep > Duration.zero) {
      lines.add(resolve('briefing.sleep_line', {
        'minutes': localizedDigits('${_ceilMinutes(sleep)}', lang),
      }));
    }

    final greeting = resolve('briefing.greeting');
    return ComposedBriefing(
      lines: lines,
      spokenText: [greeting, ...lines].join('. '),
      nextPrayerName: nextName,
      nextPrayerClock: nextClock,
    );
  }

  static int _ceilMinutes(Duration d) =>
      (d.inSeconds + 59) ~/ 60 < 1 ? 1 : (d.inSeconds + 59) ~/ 60;
}
