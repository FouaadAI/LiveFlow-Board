/// Local scheduling infrastructure (scheduler change-set): prayer
/// alerts, medication reminders, calendar reminders and voice timers,
/// delivered by the operating system — fully on-device, no network.
///
/// Two layers, deliberately separated:
///
///  * [NotificationBackend] is the delivery port. The production
///    implementation wraps `flutter_local_notifications` (AlarmManager
///    under the hood); tests drive a fake. Nothing above this port knows
///    the plugin exists.
///  * [ReminderScheduler] is the app-level planner state: it owns the
///    set of planned alerts, persists it in the update-state KV store,
///    replaces derived plans (prayer / medication / calendar) wholesale
///    and records — honestly — whether each alert was scheduled
///    *exactly* or only inexactly.
///
/// Exact-alarm honesty: Android only lets the app schedule exact alarms
/// when the user has granted the special exact-alarm access. When it is
/// not granted, alerts are scheduled inexactly (they still arrive, just
/// possibly a few minutes late) and the recorded [ScheduledAlert.exact]
/// flag says so; the prayer screen surfaces that state instead of the
/// app silently claiming "alarm set".
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

/// One planned alert. [key] is the stable identity (e.g.
/// `prayer.fajr.2026-12-29`, `med.<day>.<hour>.<hash>`, `event.42`,
/// `timer.countdown`); re-scheduling the same key replaces the alert.
class ScheduledAlert {
  const ScheduledAlert({
    required this.key,
    required this.kind,
    required this.title,
    required this.body,
    required this.at,
    this.silent = false,
    this.exact = false,
  });

  /// Kinds whose plans are derived from app data and replaced wholesale
  /// by [ReminderScheduler.replaceDerived].
  static const Set<String> derivedKinds = {'prayer', 'medication', 'calendar'};

  final String key;

  /// 'prayer' | 'medication' | 'calendar' | 'timer'.
  final String kind;
  final String title;
  final String body;

  /// Local wall-clock delivery time.
  final DateTime at;

  /// Silent alerts arrive without sound (low-importance channel).
  final bool silent;

  /// Delivery fact, set by the scheduler: true when the backend was
  /// allowed to schedule this alert exactly, false when it had to fall
  /// back to inexact scheduling. Never a promise — a record.
  final bool exact;

  ScheduledAlert copyWith({bool? exact}) => ScheduledAlert(
        key: key,
        kind: kind,
        title: title,
        body: body,
        at: at,
        silent: silent,
        exact: exact ?? this.exact,
      );

  Map<String, Object?> toJson() => {
        'key': key,
        'kind': kind,
        'title': title,
        'body': body,
        'at': at.toIso8601String(),
        'silent': silent,
        'exact': exact,
      };

  static ScheduledAlert? fromJson(Map<String, dynamic> json) {
    final key = json['key'] as String?;
    final kind = json['kind'] as String?;
    final at = DateTime.tryParse((json['at'] as String?) ?? '');
    if (key == null || kind == null || at == null) return null;
    return ScheduledAlert(
      key: key,
      kind: kind,
      title: (json['title'] as String?) ?? '',
      body: (json['body'] as String?) ?? '',
      at: at,
      silent: json['silent'] == true,
      exact: json['exact'] == true,
    );
  }
}

/// Stable 31-bit notification id for an alert key (FNV-1a). The plugin
/// API is int-based; the string key stays the source of truth in the
/// scheduler's own records.
int notificationIdForKey(String key) {
  var hash = 0x811c9dc5;
  for (final unit in key.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash & 0x7fffffff;
}

/// Delivery port: the operating system shows the alert at the planned
/// time, whether or not the app is running.
abstract class NotificationBackend {
  /// One-time setup (channels, timezone). Implementations must not
  /// throw for a missing platform (tests, desktop): the scheduler
  /// records the failure as its degraded state instead.
  Future<void> initialize();

  /// Whether the user allows notifications at all.
  Future<bool> notificationsGranted();

  /// Asks for the notification permission (system dialog where the
  /// platform has one) and returns the resulting state.
  Future<bool> requestNotifications();

  /// Whether exact alarms are currently allowed for this app.
  Future<bool> exactAlarmsAllowed();

  /// Opens the system surface where the user can allow exact alarms.
  /// Returns after the user comes back; the caller re-reads
  /// [exactAlarmsAllowed].
  Future<void> requestExactAlarms();

  /// Schedules [alert]; [exact] is the caller's wish — the backend
  /// delivers inexactly when exact delivery is not allowed, and the
  /// scheduler records what was asked for only after checking
  /// [exactAlarmsAllowed] itself, so this stays a plain delivery call.
  Future<void> schedule(ScheduledAlert alert, {required bool exact});

  Future<void> cancel(String key);
}

/// `flutter_local_notifications` delivery (Android-first).
class PluginNotificationBackend implements NotificationBackend {
  PluginNotificationBackend({
    required this.alertsChannelName,
    required this.silentChannelName,
    FlutterLocalNotificationsPlugin? plugin,
  }) : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  static const String alertsChannelId = 'liveflow.alerts';
  static const String silentChannelId = 'liveflow.alerts.silent';

  final String alertsChannelName;
  final String silentChannelName;
  final FlutterLocalNotificationsPlugin _plugin;

  AndroidFlutterLocalNotificationsPlugin? get _android => _plugin
      .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();

  @override
  Future<void> initialize() async {
    tz_data.initializeTimeZones();
    try {
      final name = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(name));
    } catch (_) {
      // Fall back to the fixed-offset Etc/GMT zone matching the current
      // device offset. Only the (rare) DST transition inside a planning
      // horizon can be off; plans are refreshed on every app start.
      final offset = DateTime.now().timeZoneOffset;
      final hours = offset.inHours;
      try {
        final zone = hours <= 0
            ? 'Etc/GMT+${-hours}'
            : 'Etc/GMT-$hours';
        tz.setLocalLocation(tz.getLocation(zone));
      } catch (_) {
        tz.setLocalLocation(tz.UTC);
      }
    }
    const settings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
    );
    await _plugin.initialize(settings);
    final android = _android;
    if (android != null) {
      await android.createNotificationChannel(
        AndroidNotificationChannel(
          alertsChannelId,
          alertsChannelName,
          importance: Importance.high,
          playSound: true,
        ),
      );
      await android.createNotificationChannel(
        AndroidNotificationChannel(
          silentChannelId,
          silentChannelName,
          importance: Importance.low,
          playSound: false,
        ),
      );
    }
  }

  @override
  Future<bool> notificationsGranted() async =>
      await _android?.areNotificationsEnabled() ?? false;

  @override
  Future<bool> requestNotifications() async =>
      await _android?.requestNotificationsPermission() ??
      notificationsGranted();

  @override
  Future<bool> exactAlarmsAllowed() async =>
      await _android?.canScheduleExactNotifications() ?? false;

  @override
  Future<void> requestExactAlarms() async {
    await _android?.requestExactAlarmsPermission();
  }

  @override
  Future<void> schedule(ScheduledAlert alert, {required bool exact}) async {
    final when = alert.at;
    final zoned = tz.TZDateTime(
      tz.local,
      when.year,
      when.month,
      when.day,
      when.hour,
      when.minute,
      when.second,
    );
    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        alert.silent ? silentChannelId : alertsChannelId,
        alert.silent ? silentChannelName : alertsChannelName,
        importance: alert.silent ? Importance.low : Importance.high,
        priority: alert.silent ? Priority.low : Priority.high,
        playSound: !alert.silent,
      ),
    );
    await _plugin.zonedSchedule(
      notificationIdForKey(alert.key),
      alert.title,
      alert.body,
      zoned,
      details,
      androidScheduleMode: exact
          ? AndroidScheduleMode.exactAllowWhileIdle
          : AndroidScheduleMode.inexactAllowWhileIdle,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
    );
  }

  @override
  Future<void> cancel(String key) =>
      _plugin.cancel(notificationIdForKey(key));
}

typedef SchedulerClock = DateTime Function();
typedef SchedulerKvRead = Future<String?> Function(String key);
typedef SchedulerKvWrite = Future<void> Function(String key, String value);

/// The planner state over a [NotificationBackend]: what is planned,
/// persisted across restarts, with honest capability flags.
class ReminderScheduler {
  ReminderScheduler({
    required this.backend,
    required SchedulerKvRead read,
    required SchedulerKvWrite write,
    SchedulerClock? clock,
  })  : _read = read,
        _write = write,
        _clock = clock ?? DateTime.now;

  static const String kvKey = 'scheduler.alerts_v1';

  final NotificationBackend backend;
  final SchedulerKvRead _read;
  final SchedulerKvWrite _write;
  final SchedulerClock _clock;

  final Map<String, ScheduledAlert> _alerts = {};
  bool _initialized = false;
  bool _notificationsGranted = false;
  bool _exactAllowed = false;

  /// Why initialization failed, when it did. A degraded scheduler is a
  /// visible state (no alerts planned), never a bootstrap crash.
  Object? initError;

  bool get isInitialized => _initialized;
  bool get notificationsGranted => _notificationsGranted;
  bool get exactAllowed => _exactAllowed;

  DateTime now() => _clock();

  /// Sets the backend up, restores the persisted plan and re-registers
  /// every still-future alert with the backend (the OS keeps plugin
  /// notifications across reboots; re-registering the same id is a
  /// no-op replace, and it heals plans after a timezone change).
  Future<void> initialize() async {
    try {
      await backend.initialize();
      await refreshCapabilities();
      final raw = await _read(kvKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map && decoded['alerts'] is List) {
          for (final entry in decoded['alerts'] as List) {
            if (entry is Map) {
              final alert = ScheduledAlert.fromJson(
                entry.cast<String, dynamic>(),
              );
              if (alert != null && alert.at.isAfter(_clock())) {
                _alerts[alert.key] = alert;
              }
            }
          }
        }
      }
      for (final alert in _alerts.values.toList()) {
        try {
          await _deliver(alert);
        } catch (_) {
          // _deliver already dropped the refused alert's record; one
          // undeliverable alert must not degrade the whole plan.
        }
      }
      await _persist();
      _initialized = true;
    } catch (error) {
      initError = error;
      _initialized = false;
    }
  }

  Future<void> refreshCapabilities() async {
    try {
      _notificationsGranted = await backend.notificationsGranted();
    } catch (_) {
      _notificationsGranted = false;
    }
    try {
      _exactAllowed = await backend.exactAlarmsAllowed();
    } catch (_) {
      _exactAllowed = false;
    }
  }

  /// Requests the notification permission and refreshes the recorded
  /// state. Returns the resulting grant state.
  Future<bool> requestNotifications() async {
    var granted = false;
    try {
      granted = await backend.requestNotifications();
    } catch (_) {
      granted = false;
    }
    await refreshCapabilities();
    return granted || _notificationsGranted;
  }

  /// Opens the system exact-alarm settings surface and re-reads the
  /// state afterwards; already-planned alerts are re-delivered so an
  /// upgrade to exact applies to them immediately.
  Future<void> requestExactAlarms() async {
    try {
      await backend.requestExactAlarms();
    } catch (_) {
      // The settings surface is best-effort; the state re-read below is
      // the source of truth either way.
    }
    final wasExact = _exactAllowed;
    await refreshCapabilities();
    if (_exactAllowed && !wasExact) {
      for (final alert in _alerts.values.toList()) {
        await _deliver(alert);
      }
      await _persist();
    }
  }

  /// All recorded alerts that are still in the future, by time.
  List<ScheduledAlert> get pending {
    final now = _clock();
    final list = _alerts.values.where((a) => a.at.isAfter(now)).toList()
      ..sort((a, b) => a.at.compareTo(b.at));
    return List.unmodifiable(list);
  }

  List<ScheduledAlert> pendingOfKind(String kind) =>
      pending.where((a) => a.kind == kind).toList();

  ScheduledAlert? byKey(String key) => _alerts[key];

  Future<void> _deliver(ScheduledAlert alert) async {
    final recorded = alert.copyWith(exact: _exactAllowed);
    _alerts[alert.key] = recorded;
    try {
      await backend.schedule(recorded, exact: _exactAllowed);
    } catch (_) {
      // If the OS refused the alert, drop the record: nothing in the
      // app may claim an alert that will never fire.
      _alerts.remove(alert.key);
      rethrow;
    }
  }

  /// Schedules (or replaces) a one-shot alert. Past times are refused:
  /// the returned record is null and nothing is planned.
  Future<ScheduledAlert?> scheduleOnce(ScheduledAlert alert) async {
    if (!alert.at.isAfter(_clock())) return null;
    await _deliver(alert);
    await _persist();
    return _alerts[alert.key];
  }

  Future<void> cancel(String key) async {
    if (_alerts.remove(key) == null) return;
    try {
      await backend.cancel(key);
    } catch (_) {
      // Already gone at the OS level is the desired end state.
    }
    await _persist();
  }

  /// Replaces the whole derived plan of [kind] (prayer / medication /
  /// calendar): alerts that are no longer in the plan are cancelled at
  /// the backend, new/changed ones are (re-)scheduled, past ones are
  /// skipped. One failing alert does not block the rest of the plan.
  Future<void> replaceDerived(String kind, List<ScheduledAlert> plan) async {
    final now = _clock();
    final futurePlan = {
      for (final alert in plan)
        if (alert.at.isAfter(now)) alert.key: alert,
    };
    final stale = _alerts.values
        .where((a) => a.kind == kind && !futurePlan.containsKey(a.key))
        .map((a) => a.key)
        .toList();
    for (final key in stale) {
      _alerts.remove(key);
      try {
        await backend.cancel(key);
      } catch (_) {
        // Desired end state is "not scheduled"; a backend error while
        // cancelling must not resurrect the record.
      }
    }
    for (final alert in futurePlan.values) {
      try {
        await _deliver(alert);
      } catch (_) {
        // _deliver already dropped the record; continue with the plan.
      }
    }
    await _persist();
  }

  Future<void> _persist() async {
    final alerts = _alerts.values.toList()
      ..sort((a, b) => a.at.compareTo(b.at));
    await _write(
      kvKey,
      jsonEncode({'alerts': [for (final a in alerts) a.toJson()]}),
    );
  }
}
