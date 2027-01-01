/// Lifecycle owner for the desktop daemon (plan §5.2): the app spawns
/// the daemon with a fresh session token in its environment, waits for
/// its health endpoint, heartbeats it, restarts it at most 3 times
/// with backoff after a crash, adopts/kills an orphaned predecessor on
/// start, and shuts it down cleanly when the app exits — no daemon
/// process is left behind.
///
/// All side effects go through [DaemonProcessLauncher] and the
/// [DaemonClient] factory, so the whole state machine is testable with
/// fakes. States and failures are honest: after the restart budget is
/// exhausted the supervisor reports [DaemonSupervisorState.failed] and
/// stops trying instead of looping forever.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'daemon_client.dart';
import 'daemon_event.dart';
import 'daemon_process.dart';

enum DaemonSupervisorState {
  stopped,
  starting,
  running,

  /// Heartbeats are being missed but the restart threshold (3) is not
  /// reached yet — the UI shows "daemon not responding".
  unreachable,
  restarting,

  /// Restart budget exhausted or start failed: honest terminal error.
  failed,
  stopping,
}

typedef DaemonClientFactory = DaemonClient Function(Uri baseUri, String token);
typedef DaemonProbeFactory = DaemonClient Function(Uri baseUri);
typedef DaemonTokenGenerator = String Function();

/// Default token: 32 random bytes as 64 hex chars (256 bit), generated
/// per daemon start, held in memory only, passed to the daemon via its
/// environment — never written to disk or logs.
String generateSessionToken() {
  final random = Random.secure();
  final bytes = List<int>.generate(32, (_) => random.nextInt(256));
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

class DaemonSupervisor {
  DaemonSupervisor({
    required this.launchConfig,
    required this.runtimeDir,
    DaemonProcessLauncher? launcher,
    DaemonClientFactory? clientFactory,
    DaemonProbeFactory? probeFactory,
    DaemonTokenGenerator? tokenGenerator,
    this.readyTimeout = const Duration(seconds: 10),
    this.readyPollInterval = const Duration(milliseconds: 150),
    this.heartbeatInterval = const Duration(seconds: 2),
    this.shutdownGrace = const Duration(seconds: 5),
    this.restartBackoff = const <Duration>[
      Duration(seconds: 1),
      Duration(seconds: 4),
      Duration(seconds: 16),
    ],
    this.maxRestarts = 3,
  })  : _launcher = launcher ?? const IoDaemonProcessLauncher(),
        _clientFactory = clientFactory ??
            ((baseUri, token) =>
                HttpDaemonClient(baseUri: baseUri, token: token)),
        _probeFactory = probeFactory ?? probeClient,
        _tokenGenerator = tokenGenerator ?? generateSessionToken;

  final DaemonLaunchConfig launchConfig;
  final Directory runtimeDir;
  final DaemonProcessLauncher _launcher;
  final DaemonClientFactory _clientFactory;
  final DaemonProbeFactory _probeFactory;
  final DaemonTokenGenerator _tokenGenerator;

  final Duration readyTimeout;
  final Duration readyPollInterval;
  final Duration heartbeatInterval;
  final Duration shutdownGrace;
  final List<Duration> restartBackoff;
  final int maxRestarts;

  final StreamController<DaemonSupervisorState> _states =
      StreamController<DaemonSupervisorState>.broadcast();
  final StreamController<DaemonEvent> _events =
      StreamController<DaemonEvent>.broadcast();

  DaemonSupervisorState _state = DaemonSupervisorState.stopped;
  String? _lastError;
  int _restartCount = 0;
  int _missedHeartbeats = 0;
  bool _stopping = false;
  bool _recovering = false;
  bool _disposed = false;

  DaemonProcessHandle? _handle;
  DaemonClient? _client;
  DaemonRuntimeInfo? _runtimeInfo;
  Timer? _heartbeatTimer;

  DaemonSupervisorState get state => _state;
  Stream<DaemonSupervisorState> get stateChanges => _states.stream;
  Stream<DaemonEvent> get events => _events.stream;
  String? get lastError => _lastError;
  int get restartCount => _restartCount;
  DaemonClient? get client => _client;
  DaemonRuntimeInfo? get runtimeInfo => _runtimeInfo;
  bool get isRunning => _state == DaemonSupervisorState.running;

  File get _runtimeFile => File('${runtimeDir.path}/daemon.json');

  void _setState(DaemonSupervisorState next) {
    if (_state == next) return;
    _state = next;
    if (!_states.isClosed) _states.add(next);
  }

  void _emit(String type, [Map<String, dynamic>? payload]) {
    if (_events.isClosed) return;
    _events.add(DaemonEvent.now(type, DaemonDomain.system, payload));
  }

  // -- start --------------------------------------------------------------

  Future<void> start() async {
    if (_state != DaemonSupervisorState.stopped &&
        _state != DaemonSupervisorState.failed) {
      return; // already running/starting: start() is idempotent
    }
    _stopping = false;
    _restartCount = 0;
    _lastError = null;
    _setState(DaemonSupervisorState.starting);
    _emit('daemon.starting');
    try {
      await _adoptOrKillOrphan();
      await _spawnAndAwaitReady();
      _setState(DaemonSupervisorState.running);
      _emit('daemon.started', <String, dynamic>{
        'pid': _runtimeInfo?.pid,
        'port': _runtimeInfo?.port,
      });
      _startHeartbeat();
    } catch (error) {
      _lastError = '$error';
      _setState(DaemonSupervisorState.failed);
      _emit('daemon.failed', <String, dynamic>{'reason': '$error'});
    }
  }

  /// Plan §5.2(5): a leftover daemon.json means a previous daemon may
  /// still be alive. If a LiveFlow daemon answers on that port (it
  /// rejects our unknown probe token with its structured 401), it is an
  /// orphaned predecessor and is ended; anything else is a stale file.
  Future<void> _adoptOrKillOrphan() async {
    if (!await _runtimeFile.exists()) return;
    DaemonRuntimeInfo info;
    try {
      final raw = await _runtimeFile.readAsString();
      info = DaemonRuntimeInfo.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    } catch (_) {
      await _deleteRuntimeFile();
      return;
    }
    final probe = _probeFactory(info.baseUri);
    try {
      await probe.health();
      // A 200 for a wrong token would mean a broken daemon: treat it as
      // a live predecessor too (it speaks our protocol on our port).
      await _killOrphan(info);
    } on DaemonException catch (error) {
      if (error.isUnauthorized) {
        await _killOrphan(info);
      } else {
        // Connection failed (stale file) or a foreign process holds the
        // port (its answer is not our protocol): never kill a process
        // we cannot identify as our daemon.
        await _deleteRuntimeFile();
      }
    } finally {
      probe.close();
    }
  }

  Future<void> _killOrphan(DaemonRuntimeInfo info) async {
    await _launcher.killProcessTree(info.pid);
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (DateTime.now().isBefore(deadline)) {
      if (!await _launcher.isProcessAlive(info.pid)) break;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    await _deleteRuntimeFile();
    _emit('daemon.orphan_killed', <String, dynamic>{'pid': info.pid});
  }

  Future<void> _deleteRuntimeFile() async {
    try {
      if (await _runtimeFile.exists()) await _runtimeFile.delete();
    } catch (_) {
      // A file we cannot delete is overwritten by the new daemon.
    }
  }

  Future<void> _spawnAndAwaitReady() async {
    await runtimeDir.create(recursive: true);
    final token = _tokenGenerator();
    final environment = <String, String>{
      ...launchConfig.environment,
      'LIVEFLOW_DAEMON_TOKEN': token,
      'LIVEFLOW_DAEMON_RUNTIME_DIR': runtimeDir.path,
    };
    final handle = await _launcher.spawn(launchConfig, environment: environment);
    _handle = handle;
    handle.exitCode.then((code) => _onProcessExit(handle, code));

    final deadline = DateTime.now().add(readyTimeout);
    DaemonRuntimeInfo? info;
    while (DateTime.now().isBefore(deadline)) {
      info = await _readRuntimeInfo();
      if (info != null && info.pid == handle.pid) break;
      info = null;
      await Future<void>.delayed(readyPollInterval);
    }
    if (info == null) {
      await _launcher.killProcessTree(handle.pid);
      throw StateError(
        'daemon did not publish its runtime file within '
        '${readyTimeout.inSeconds}s',
      );
    }
    _runtimeInfo = info;
    final client = _clientFactory(info.baseUri, token);
    _client = client;
    while (DateTime.now().isBefore(deadline)) {
      try {
        final health = await client.health();
        if (health.protocol == 1) return;
        throw StateError('unexpected daemon protocol ${health.protocol}');
      } on DaemonException {
        await Future<void>.delayed(readyPollInterval);
      }
    }
    await _launcher.killProcessTree(handle.pid);
    throw StateError(
      'daemon health check did not pass within ${readyTimeout.inSeconds}s',
    );
  }

  Future<DaemonRuntimeInfo?> _readRuntimeInfo() async {
    try {
      if (!await _runtimeFile.exists()) return null;
      final raw = await _runtimeFile.readAsString();
      return DaemonRuntimeInfo.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    } catch (_) {
      return null; // torn read while the daemon is writing: retry
    }
  }

  // -- heartbeat & crash recovery ------------------------------------------

  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    _missedHeartbeats = 0;
    _heartbeatTimer = Timer.periodic(heartbeatInterval, (_) {
      unawaited(_heartbeatTick());
    });
  }

  Future<void> _heartbeatTick() async {
    if (_stopping || _recovering) return;
    if (_state != DaemonSupervisorState.running &&
        _state != DaemonSupervisorState.unreachable) {
      return;
    }
    final client = _client;
    if (client == null) return;
    try {
      await client.health();
      if (_missedHeartbeats > 0) {
        _missedHeartbeats = 0;
        if (_state == DaemonSupervisorState.unreachable) {
          _setState(DaemonSupervisorState.running);
          _emit('daemon.reachable');
        }
      }
    } on DaemonException catch (error) {
      _missedHeartbeats += 1;
      if (_missedHeartbeats == 2) {
        _setState(DaemonSupervisorState.unreachable);
        _emit('daemon.unreachable', <String, dynamic>{'reason': '$error'});
      }
      if (_missedHeartbeats >= 3) {
        unawaited(_recoverFromCrash('heartbeat lost: $error'));
      }
    }
  }

  void _onProcessExit(DaemonProcessHandle handle, int code) {
    if (!identical(handle, _handle)) return; // stale handle from an old run
    if (_stopping || _disposed) return;
    if (_state == DaemonSupervisorState.running ||
        _state == DaemonSupervisorState.unreachable) {
      unawaited(_recoverFromCrash('daemon process exited (code $code)'));
    }
  }

  Future<void> _recoverFromCrash(String reason) async {
    if (_recovering || _stopping || _disposed) return;
    _recovering = true;
    _heartbeatTimer?.cancel();
    _client?.close();
    _client = null;
    try {
      if (_restartCount >= maxRestarts) {
        _lastError = reason;
        _setState(DaemonSupervisorState.failed);
        _emit('daemon.failed', <String, dynamic>{'reason': reason});
        return;
      }
      _restartCount += 1;
      final backoff = restartBackoff[
          (_restartCount - 1).clamp(0, restartBackoff.length - 1)];
      _setState(DaemonSupervisorState.restarting);
      _emit('daemon.restarting', <String, dynamic>{
        'attempt': _restartCount,
        'backoff_ms': backoff.inMilliseconds,
        'reason': reason,
      });
      await Future<void>.delayed(backoff);
      if (_stopping || _disposed) return;
      await _spawnAndAwaitReady();
      _missedHeartbeats = 0;
      _setState(DaemonSupervisorState.running);
      _emit('daemon.started', <String, dynamic>{
        'pid': _runtimeInfo?.pid,
        'port': _runtimeInfo?.port,
        'restart_count': _restartCount,
      });
      _startHeartbeat();
    } catch (error) {
      _recovering = false;
      await _recoverFromCrash('restart failed: $error');
      return;
    } finally {
      _recovering = false;
    }
  }

  // -- stop -----------------------------------------------------------------

  /// PanicStop path (plan §5.5, D4): the vision lanes stop FIRST and
  /// immediately (dedicated daemon call, short timeout, best effort),
  /// then the full clean shutdown of [stop] runs. Registered as the
  /// daemon component of `AppServices.panicStopAll`.
  Future<void> panicStop() async {
    final client = _client;
    if (client != null &&
        (_state == DaemonSupervisorState.running ||
            _state == DaemonSupervisorState.unreachable)) {
      try {
        await client
            .panicStopLanes()
            .timeout(const Duration(seconds: 1));
      } catch (_) {
        // Best effort: the full stop below still ends the daemon
        // (and with it every lane) even if the panic call failed.
      }
    }
    await stop();
  }

  /// Clean shutdown (plan §5.2(4)): ask the daemon over its own API
  /// first, wait for the process to end, and only then force-kill the
  /// process tree. Also the PanicStop path for the daemon (D4).
  Future<void> stop() async {
    if (_state == DaemonSupervisorState.stopped ||
        _state == DaemonSupervisorState.stopping) {
      return;
    }
    _stopping = true;
    _setState(DaemonSupervisorState.stopping);
    _heartbeatTimer?.cancel();
    final handle = _handle;
    final client = _client;
    if (client != null) {
      try {
        await client.shutdown();
      } catch (_) {
        // Daemon already gone or not answering: fall through to the
        // process-level path below.
      }
      client.close();
      _client = null;
    }
    if (handle != null) {
      var exited = false;
      try {
        await handle.exitCode.timeout(shutdownGrace);
        exited = true;
      } on TimeoutException {
        exited = false;
      }
      if (!exited) {
        await _launcher.killProcessTree(handle.pid);
        try {
          await handle.exitCode.timeout(const Duration(seconds: 2));
        } on TimeoutException {
          _lastError = 'daemon process ${handle.pid} survived shutdown + kill';
        }
      }
      // Remove our own runtime file if the daemon did not (crash path).
      final info = await _readRuntimeInfo();
      if (info != null && info.pid == handle.pid) {
        await _deleteRuntimeFile();
      }
      _handle = null;
    }
    _runtimeInfo = null;
    _setState(DaemonSupervisorState.stopped);
    _emit('daemon.stopped');
    _stopping = false;
  }

  void dispose() {
    _disposed = true;
    _heartbeatTimer?.cancel();
    unawaited(_states.close());
    unawaited(_events.close());
  }
}
