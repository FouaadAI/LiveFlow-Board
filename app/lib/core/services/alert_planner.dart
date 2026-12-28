/// Pure derivations from app data to [ScheduledAlert] plans
/// (scheduler change-set). No I/O, no clock reads beyond the injected
/// `now`: the same inputs always produce the same plan, which is what
/// makes the derivations unit-testable against fixture settings.
///
/// Texts (titles/bodies) are resolved by the caller and injected as
/// callbacks, so the planners stay i18n-free like the other services.
library;

import 'notification_scheduler.dart';
import 'prayer_service.dart';
import 'senior_mode.dart';

String _dayKey(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// Prayer alerts for today and tomorrow (a rolling two-day window;
/// [AppServices.refreshScheduledAlerts] re-derives it on every app
/// start and every settings change, so the window never runs dry while
/// the app is used).
///
/// Alert types from the settings map honestly onto delivery:
/// `adhan` and `beep` both arrive as a sounding notification — no
/// adhan audio ships in any installed content today, so there is no
/// adhan recording to play; `silent` arrives as a silent notification.
class PrayerAlertPlanner {
  static const List<String> alertedPrayers = [
    'fajr',
    'dhuhr',
    'asr',
    'maghrib',
    'isha',
  ];

  static List<ScheduledAlert> plan({
    required PrayerService service,
    required EffectivePrayerSettings settings,
    required DateTime now,
    required double tzOffsetHours,
    required String Function(String prayer) titleFor,
    required String Function(String prayer, PrayerTimes times) bodyFor,
    int horizonDays = 2,
  }) {
    final alerts = <ScheduledAlert>[];
    final today = DateTime(now.year, now.month, now.day);
    for (var offset = 0; offset < horizonDays; offset++) {
      final date = today.add(Duration(days: offset));
      final PrayerTimes times;
      try {
        times = service.prayerTimes(
          date: date,
          latitude: settings.latitude,
          longitude: settings.longitude,
          method: settings.method,
          asr: settings.asrJuristic,
          tzOffsetHours: tzOffsetHours,
        );
      } on StateError {
        // Not computable (polar day/night edge): no honest plan exists
        // for this day; skip it instead of inventing times.
        continue;
      }
      for (final name in alertedPrayers) {
        final at = date.add(Duration(minutes: times.minutesOf(name)));
        if (!at.isAfter(now)) continue;
        final alertType = settings.alertFor(name) ?? 'adhan';
        alerts.add(ScheduledAlert(
          key: 'prayer.$name.${_dayKey(date)}',
          kind: 'prayer',
          title: titleFor(name),
          body: bodyFor(name, times),
          at: at,
          silent: alertType == 'silent',
        ));
      }
    }
    return alerts;
  }
}

/// Medication reminders: one alert per medication per day at its
/// configured hour, for the next [horizonDays] days. A medication that
/// was already confirmed today is skipped for today (the replan after
/// the confirmation in the health screen makes that effective
/// immediately).
class MedicationAlertPlanner {
  static List<ScheduledAlert> plan({
    required List<SeniorMedication> medications,
    required DateTime now,
    required String title,
    required String Function(String medicationName) bodyFor,
    int horizonDays = 7,
  }) {
    final alerts = <ScheduledAlert>[];
    final today = DateTime(now.year, now.month, now.day);
    final todayKey = SeniorModeService.dayKey(now);
    for (var offset = 0; offset < horizonDays; offset++) {
      final date = today.add(Duration(days: offset));
      for (final med in medications) {
        if (offset == 0 && med.lastConfirmedDay == todayKey) continue;
        final at = DateTime(date.year, date.month, date.day, med.atHour);
        if (!at.isAfter(now)) continue;
        alerts.add(ScheduledAlert(
          key: 'med.${_dayKey(date)}.${med.atHour}.'
              '${notificationIdForKey(med.name)}',
          kind: 'medication',
          title: title,
          body: bodyFor(med.name),
          at: at,
        ));
      }
    }
    return alerts;
  }
}

/// Calendar reminders from `calendar_events` rows: an event contributes
/// an alert when it carries a `reminder_minutes` value and the reminder
/// moment (start − reminder) is still in the future.
class CalendarAlertPlanner {
  static List<ScheduledAlert> plan({
    required List<Map<String, Object?>> events,
    required DateTime now,
    required String title,
    required String Function(String eventTitle, DateTime startAt) bodyFor,
  }) {
    final alerts = <ScheduledAlert>[];
    for (final event in events) {
      if ((event['is_active'] as num? ?? 1) == 0) continue;
      final id = (event['id'] as num?)?.toInt();
      final startRaw = event['start_at'] as String?;
      final reminder = (event['reminder_minutes'] as num?)?.toInt();
      if (id == null || startRaw == null || reminder == null) continue;
      final startUtc = DateTime.tryParse(startRaw);
      if (startUtc == null) continue;
      final startAt = startUtc.toLocal();
      final at = startAt.subtract(Duration(minutes: reminder));
      if (!at.isAfter(now)) continue;
      final eventTitle = (event['title'] as String?) ?? '';
      alerts.add(ScheduledAlert(
        key: 'event.$id',
        kind: 'calendar',
        title: title,
        body: bodyFor(eventTitle, startAt),
        at: at,
      ));
    }
    return alerts;
  }
}
