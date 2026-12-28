/// Voice timers (scheduler change-set): the countdown timer behind
/// `timer_set` and the sleep timer behind `sleep_timer`.
///
/// The two timers have different delivery semantics, kept apart on
/// purpose:
///
///  * The **countdown** is an alert: it is scheduled with the
///    [ReminderScheduler] (AlarmManager via the notification backend),
///    so it fires even when the app is not running. This service only
///    mirrors its state for display (voice sheet / home chip) and for
///    stopping it.
///  * The **sleep timer** is an *effect*, not an alert: when it expires
///    it stops whatever is playing (recitation / TTS). Playback only
///    exists while the app process lives, so an in-process timer is
///    the semantically right tool — if the process dies, the playback
///    is already stopped and there is nothing left to stop. Its end
///    time is persisted so a restart can show (and immediately apply)
///    an already-expired sleep timer instead of resurrecting it.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'notification_scheduler.dart';

class TimerService extends ChangeNotifier {
  TimerService({
    required this.scheduler,
    required Future<void> Function() onSleepExpired,
    required Future<String?> Function(String key) readState,
    required Future<void> Function(String key, String value) writeState,
    DateTime Function()? clock,
  })  : _onSleepExpired = onSleepExpired,
        _readState = readState,
        _writeState = writeState,
        _clock = clock ?? DateTime.now;

  static const String countdownKey = 'timer.countdown';
  static const String sleepKvKey = 'timer.sleep_v1';

  final ReminderScheduler scheduler;
  final Future<void> Function() _onSleepExpired;
  final Future<String?> Function(String key) _readState;
  final Future<void> Function(String key, String value) _writeState;
  final DateTime Function() _clock;

  DateTime? _countdownEndsAt;
  Duration? _countdownDuration;
  Timer? _countdownClearTimer;

  DateTime? _sleepEndsAt;
  Timer? _sleepTimer;

  DateTime now() => _clock();

  // ---------------------------------------------------------------------
  // Countdown (alert-backed)
  // ---------------------------------------------------------------------

  bool get countdownActive =>
      _countdownEndsAt != null && _countdownEndsAt!.isAfter(_clock());

  DateTime? get countdownEndsAt => _countdownEndsAt;
  Duration? get countdownDuration => _countdownDuration;

  Duration? get countdownRemaining {
    final ends = _countdownEndsAt;
    if (ends == null) return null;
    final remaining = ends.difference(_clock());
    return remaining.isNegative ? Duration.zero : remaining;
  }

  /// Starts (or replaces) the countdown: schedules the alert and
  /// mirrors the state for display. [title]/[body] are the localized
  /// notification texts, resolved by the caller.
  Future<void> startCountdown(
    Duration duration, {
    required String title,
    required String body,
  }) async {
    final ends = _clock().add(duration);
    await scheduler.scheduleOnce(ScheduledAlert(
      key: countdownKey,
      kind: 'timer',
      title: title,
      body: body,
      at: ends,
    ));
    _countdownEndsAt = ends;
    _countdownDuration = duration;
    _armCountdownClearTimer();
    notifyListeners();
  }

  Future<void> cancelCountdown() async {
    _countdownClearTimer?.cancel();
    _countdownClearTimer = null;
    _countdownEndsAt = null;
    _countdownDuration = null;
    await scheduler.cancel(countdownKey);
    notifyListeners();
  }

  void _armCountdownClearTimer() {
    _countdownClearTimer?.cancel();
    final ends = _countdownEndsAt;
    if (ends == null) return;
    final wait = ends.difference(_clock());
    _countdownClearTimer = Timer(
      wait.isNegative ? Duration.zero : wait,
      () {
        // The alert itself is delivered by the OS; the in-app mirror
        // simply expires so no stale chip keeps showing.
        _countdownEndsAt = null;
        _countdownDuration = null;
        _countdownClearTimer = null;
        notifyListeners();
      },
    );
  }

  // ---------------------------------------------------------------------
  // Sleep timer (in-process effect)
  // ---------------------------------------------------------------------

  bool get sleepActive =>
      _sleepEndsAt != null && _sleepEndsAt!.isAfter(_clock());

  DateTime? get sleepEndsAt => _sleepEndsAt;

  Duration? get sleepRemaining {
    final ends = _sleepEndsAt;
    if (ends == null) return null;
    final remaining = ends.difference(_clock());
    return remaining.isNegative ? Duration.zero : remaining;
  }

  /// Starts (or replaces) the sleep timer: after [duration], the
  /// injected expiry callback stops the current playback.
  Future<void> startSleepTimer(Duration duration) async {
    _sleepTimer?.cancel();
    final ends = _clock().add(duration);
    _sleepEndsAt = ends;
    await _writeState(
      sleepKvKey,
      jsonEncode({'ends_at': ends.toIso8601String()}),
    );
    _sleepTimer = Timer(duration, _fireSleepTimer);
    notifyListeners();
  }

  Future<void> cancelSleepTimer() async {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepEndsAt = null;
    await _writeState(sleepKvKey, '');
    notifyListeners();
  }

  Future<void> _fireSleepTimer() async {
    _sleepTimer = null;
    _sleepEndsAt = null;
    await _writeState(sleepKvKey, '');
    notifyListeners();
    await _onSleepExpired();
  }

  // ---------------------------------------------------------------------
  // Restore after (re)start
  // ---------------------------------------------------------------------

  /// Re-adopts persisted state after an app restart: a still-running
  /// countdown from the scheduler's records, and the sleep timer from
  /// its KV entry — an already-expired sleep timer fires its stop
  /// immediately (nothing is playing after a restart, so this is a
  /// state cleanup, and it keeps the promise "playback stops" true in
  /// the one case where playback was somehow resumed).
  Future<void> restore() async {
    final countdown = scheduler.byKey(countdownKey);
    if (countdown != null && countdown.at.isAfter(_clock())) {
      _countdownEndsAt = countdown.at;
      _countdownDuration = null;
      _armCountdownClearTimer();
    }
    final raw = await _readState(sleepKvKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        final endsRaw =
            decoded is Map ? decoded['ends_at'] as String? : null;
        final ends = endsRaw == null ? null : DateTime.tryParse(endsRaw);
        if (ends != null) {
          if (ends.isAfter(_clock())) {
            _sleepEndsAt = ends;
            _sleepTimer = Timer(ends.difference(_clock()), _fireSleepTimer);
          } else {
            await _fireSleepTimer();
          }
        }
      } catch (_) {
        // A corrupt entry is dropped, never resurrected.
        await _writeState(sleepKvKey, '');
      }
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _countdownClearTimer?.cancel();
    _sleepTimer?.cancel();
    super.dispose();
  }
}
