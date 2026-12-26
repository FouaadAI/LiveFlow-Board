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
  });

  final AppDatabase? db;
  final ModelLifecycleManager lifecycle;
  final String sessionId;
  final Future<void> Function()? shutdownCallback;

  bool _shutDown = false;
  int checkpointCount = 0;

  bool get isShutDown => _shutDown;

  Future<void> onPause({String? activeGoal, String? pendingAction, String? uiStateJson}) async {
    if (_shutDown) return;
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

  /// Full shutdown: unload runtime, save session, WAL checkpoint, close DB.
  Future<void> onShutdown({String? activeGoal, String? pendingAction, String? uiStateJson}) async {
    if (_shutDown) return;
    _shutDown = true;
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
    try {
      await db?.close();
    } catch (_) {}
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
