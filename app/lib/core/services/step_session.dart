/// Controls of the currently open step-wise session (a health routine or
/// the recipe cook mode), registered by the session UI while it is open.
///
/// This mirrors the [PanicStop] registry pattern: the UI owns the state,
/// the voice executor only sees this narrow handle. When no session is
/// open, [StepSessionControls.active] is null and step intents answer
/// honestly ("no active session") instead of pretending to move a step
/// that does not exist.
library;

import 'dart:async';

/// The two step-session kinds ([StepSessionHandle.kind] values).
/// One shared constant set for both session screens — the voice layer
/// and any diagnostics read exactly these strings.
abstract final class StepSessionKind {
  static const String cooking = 'cooking';
  static const String health = 'health';
}

/// Where a step session stands after a move (1-based [current] for display).
class StepPosition {
  const StepPosition({
    required this.current,
    required this.total,
    required this.finished,
    this.paused,
  });

  final int current;
  final int total;

  /// THE unified finished contract (Phase 4): true exactly when the
  /// session has reached its end state and a further "next" cannot
  /// move it forward — "next" at the end is an idempotent no-op that
  /// reports the same finished position, so the voice layer announces
  /// the session end instead of looping. The end state follows each
  /// session's mechanics, the MEANING is one:
  /// - cooking (positional): the cook stands on the LAST step.
  /// - health (completion-based): every step has been completed or
  ///   skipped (`current` advanced past the last step).
  final bool finished;

  /// Pause state after a pause toggle; null when the move says nothing
  /// about pausing (next/previous) or the session has no pause concept.
  final bool? paused;
}

/// The callbacks one open session offers to the voice executor.
///
/// A null callback means the session genuinely cannot perform that move
/// (e.g. a health routine can advance but never go back — completions are
/// already logged). A callback returning null means the move is not
/// possible right now (e.g. pausing a cook step that has no timer).
class StepSessionHandle {
  const StepSessionHandle({
    required this.kind,
    this.onNext,
    this.onPrevious,
    this.onTogglePause,
  });

  /// [StepSessionKind.cooking] | [StepSessionKind.health] — diagnostic
  /// label only.
  final String kind;

  final Future<StepPosition?> Function()? onNext;
  final Future<StepPosition?> Function()? onPrevious;
  final Future<StepPosition?> Function()? onTogglePause;
}

/// Single-slot registry: at most one step session is open at a time (the
/// session screens are pushed routes / modal sheets).
class StepSessionControls {
  StepSessionHandle? _active;

  StepSessionHandle? get active => _active;

  bool get hasSession => _active != null;

  void register(StepSessionHandle handle) {
    _active = handle;
  }

  void unregister(StepSessionHandle handle) {
    if (identical(_active, handle)) _active = null;
  }

  void clear() {
    _active = null;
  }
}
