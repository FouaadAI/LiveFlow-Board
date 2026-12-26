import 'dart:async';

import '../db/app_database.dart';
import '../runtime/model_lifecycle_manager.dart';

/// Coordinates app lifecycle events with persistence and runtime resources.
///
/// - pause/hidden: persist a session checkpoint (crash recovery).
/// - shutdown/detach: unload all runtime resources, save the session, run
///   WAL checkpoint and close the database.
class LifecycleCoordinator {
  LifecycleCoordinator({
    required this.db,
    required this.lifecycle,
    required this.sessionId,
    this.shutdownCallback,
    List<Future<void> Function()> stopWorkers = const [],
  }) : _stopWorkersInternal = List<Future<void> Function()>.of(stopWorkers);

  final AppDatabase? db;
  final ModelLifecycleManager lifecycle;
  final String sessionId;
  final Future<void> Function()? shutdownCallback;

  /// Callbacks that stop long-running workers (audio playback, active
  /// downloads, TTS/STT). Invoked on pause and before unloading on shutdown.
  final List<Future<void> Function()> _stopWorkersInternal;

  bool _shutDown = false;
  int checkpointCount = 0;
  int workerStopCount = 0;
  bool _checkpointedOnShutdown = false;

  bool get isShutDown => _shutDown;

  /// Whether [PRAGMA wal_checkpoint(TRUNCATE)] was executed during shutdown.
  bool get checkpointedOnShutdown => _checkpointedOnShutdown;

  /// Registers an additional worker stop callback.
  void addStopWorker(Future<void> Function() callback) {
    _stopWorkersInternal.add(callback);
  }

  Future<void> _stopAllWorkers() async {
    for (final worker in List<Future<void> Function()>.of(_stopWorkersInternal)) {
      try {
        await worker();
        workerStopCount++;
      } catch (_) {
        // A failing worker must never block lifecycle transitions.
      }
    }
  }

  Future<void> onPause({String? activeGoal, String? pendingAction, String? uiStateJson}) async {
    if (_shutDown) return;
    await _stopAllWorkers();
    await _persistCheckpoint(
      eventType: 'lifecycle.pause',
      activeGoal: activeGoal,
      pendingAction: pendingAction,
      uiStateJson: uiStateJson,
    );
  }

  Future<void> _persistCheckpoint({
    required String eventType,
    String? activeGoal,
    String? pendingAction,
    String? uiStateJson,
  }) async {
    checkpointCount++;
    final database = db;
    if (database == null) return;
    try {
      await database.saveCheckpoint(
        sessionId: sessionId,
        activeGoal: activeGoal,
        pendingAction: pendingAction,
        uiStateJson: uiStateJson,
      );
      await database.recordRuntimeEvent(eventType, 'checkpoint=$checkpointCount');
    } catch (_) {
      // Lifecycle callbacks must never crash the app.
    }
  }

  Future<void> onResume() async {
    if (_shutDown) return;
    try {
      await db?.recordRuntimeEvent('lifecycle.resume');
    } catch (_) {}
  }

  /// Full shutdown: stop workers, unload runtime, save session, flush with
  /// `PRAGMA wal_checkpoint(TRUNCATE)` and close DB.
  Future<void> onShutdown({String? activeGoal, String? pendingAction, String? uiStateJson}) async {
    if (_shutDown) return;
    _shutDown = true;
    await _stopAllWorkers();
    try {
      await lifecycle.unloadAll();
    } catch (_) {}
    try {
      await _persistCheckpoint(
        eventType: 'lifecycle.shutdown',
        activeGoal: activeGoal,
        pendingAction: pendingAction,
        uiStateJson: uiStateJson,
      );
    } catch (_) {}
    try {
      await shutdownCallback?.call();
    } catch (_) {}
    final database = db;
    if (database != null) {
      try {
        await database.checkpoint();
        _checkpointedOnShutdown = true;
      } catch (_) {}
      try {
        await database.close();
      } catch (_) {}
    }
  }

  /// Returns the latest persisted checkpoint (crash recovery after kill).
  Future<Map<String, Object?>?> recover() async {
    try {
      return await db?.latestCheckpoint();
    } catch (_) {
      return null;
    }
  }
}
