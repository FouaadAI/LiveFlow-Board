/// Port of `modules/panic_stop.py` (Python reference, read-only): the
/// global "stop everything" kill-switch registry.
///
/// Idempotency contract (mirrored): a component is stopped at most once
/// per stop-cycle; a second [PanicStop.stopAll] with no fresh
/// registrations performs no calls and returns an empty report. Failed
/// components stay pending and are retried by the next [stopAll].
library;

import 'dart:async';

/// Canonical component names (Python: MEDIA_PLAYER / TTS / TIMERS).
const String panicComponentMediaPlayer = 'media_player';
const String panicComponentTts = 'tts';
const String panicComponentTimers = 'timers';

class PanicStopReport {
  const PanicStopReport({
    required this.stopped,
    required this.failed,
    required this.errors,
  });

  final List<String> stopped;
  final List<String> failed;
  final Map<String, String> errors;

  bool get isEmpty => stopped.isEmpty && failed.isEmpty;
}

class _Component {
  _Component(this.fn);
  FutureOr<void> Function() fn;
  bool pending = true;
}

/// Registry + runner for named stoppable components.
class PanicStop {
  final Map<String, _Component> _components = {};
  PanicStopReport? _lastReport;

  /// Registers [stop] under [name]; re-registering replaces the callable
  /// and re-arms it (Python: `register`).
  void register(String name, FutureOr<void> Function() stop) {
    if (name.trim().isEmpty) {
      throw ArgumentError.value(name, 'name', 'component name must be non-empty');
    }
    _components[name] = _Component(stop);
  }

  void registerMediaPlayer(FutureOr<void> Function() stop) =>
      register(panicComponentMediaPlayer, stop);

  void registerTts(FutureOr<void> Function() stop) =>
      register(panicComponentTts, stop);

  void registerTimers(FutureOr<void> Function() stop) =>
      register(panicComponentTimers, stop);

  bool unregister(String name) => _components.remove(name) != null;

  void clear() {
    _components.clear();
    _lastReport = null;
  }

  /// Marks every registered component pending again (test helper).
  void resetCycle() {
    for (final component in _components.values) {
      component.pending = true;
    }
  }

  bool isRegistered(String name) => _components.containsKey(name);

  List<String> get names => _components.keys.toList()..sort();

  PanicStopReport? get lastReport => _lastReport;

  /// Runs every pending stop callable once; failures are collected per
  /// component and never abort the sweep (Python: `stop_all`).
  Future<PanicStopReport> stopAll() async {
    final pending = {
      for (final entry in _components.entries)
        if (entry.value.pending) entry.key: entry.value,
    };
    if (pending.isEmpty) {
      final report = const PanicStopReport(stopped: [], failed: [], errors: {});
      _lastReport = report;
      return report;
    }
    final stopped = <String>[];
    final failed = <String>[];
    final errors = <String, String>{};
    for (final entry in pending.entries) {
      try {
        await entry.value.fn();
        stopped.add(entry.key);
        entry.value.pending = false;
      } catch (error) {
        failed.add(entry.key);
        errors[entry.key] = '$error';
        // Failed components stay pending: the next stopAll retries them.
      }
    }
    stopped.sort();
    failed.sort();
    final report = PanicStopReport(
      stopped: stopped,
      failed: failed,
      errors: errors,
    );
    _lastReport = report;
    return report;
  }
}
