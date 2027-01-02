import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/daemon/daemon_client.dart';
import 'package:liveflow/core/daemon/daemon_event.dart';
import 'package:liveflow/core/daemon/daemon_process.dart';
import 'package:liveflow/core/daemon/daemon_supervisor.dart';

class FakeHandle implements DaemonProcessHandle {
  FakeHandle(this.pid);

  @override
  final int pid;

  final Completer<int> _exit = Completer<int>();
  bool killed = false;

  @override
  Stream<String> get output => const Stream<String>.empty();

  @override
  Future<int> get exitCode => _exit.future;

  @override
  void kill() {
    killed = true;
    completeExit(137);
  }

  void completeExit(int code) {
    if (!_exit.isCompleted) _exit.complete(code);
  }
}

class FakeLauncher implements DaemonProcessLauncher {
  final List<FakeHandle> handles = [];
  final List<Map<String, String>> spawnEnvironments = [];
  final List<int> killedTrees = [];
  final Set<int> alivePids = {};
  int _nextPid = 5000;

  @override
  Future<DaemonProcessHandle> spawn(
    DaemonLaunchConfig config, {
    required Map<String, String> environment,
  }) async {
    spawnEnvironments.add(environment);
    final handle = FakeHandle(_nextPid++);
    handles.add(handle);
    alivePids.add(handle.pid);
    handle.exitCode.then((_) => alivePids.remove(handle.pid));
    // Behave like the real daemon: publish the runtime file for our pid.
    final runtimeDir = Directory(environment['LIVEFLOW_DAEMON_RUNTIME_DIR']!);
    runtimeDir.createSync(recursive: true);
    File('${runtimeDir.path}/daemon.json').writeAsStringSync(jsonEncode({
      'pid': handle.pid,
      'port': 40000 + handle.pid,
      'started_at': '2027-01-01T00:00:00.000Z',
      'started_epoch': 1798761600.0,
      'protocol': 1,
      'version': '0.1.0',
    }));
    return handle;
  }

  @override
  Future<bool> isProcessAlive(int pid) async => alivePids.contains(pid);

  @override
  Future<void> killProcessTree(int pid) async {
    killedTrees.add(pid);
    alivePids.remove(pid);
    for (final handle in handles) {
      if (handle.pid == pid) handle.completeExit(137);
    }
  }
}

class FakeClient implements DaemonClient {
  FakeClient(this.baseUri, {FakeHandle? handle}) : _handle = handle;

  @override
  final Uri baseUri;
  final FakeHandle? _handle;

  /// Scripted health outcomes: true = ok, false = throw. When the queue
  /// is empty, [defaultHealthy] applies.
  final List<bool> healthScript = [];
  bool defaultHealthy = true;
  bool exitOnShutdown = true;

  /// When set, health() waits for this gate before answering (after the
  /// script) — lets tests hold the supervisor mid-heartbeat-cycle.
  Completer<void>? healthGate;
  int healthCalls = 0;
  bool shutdownCalled = false;
  bool closed = false;

  @override
  Future<DaemonHealth> health() async {
    healthCalls += 1;
    final ok = healthScript.isNotEmpty ? healthScript.removeAt(0) : defaultHealthy;
    if (!ok) {
      throw const DaemonException('connection_failed', 'fake: unreachable');
    }
    // The gate holds back SUCCESSFUL answers only, so a test can park
    // the supervisor at a given miss count before letting it recover.
    final gate = healthGate;
    if (gate != null) await gate.future;
    return const DaemonHealth(
      protocol: 1,
      version: '0.1.0',
      uptimeS: 1.5,
      requestId: 'fake-1',
    );
  }

  @override
  Future<DaemonStatusInfo> status() async => const DaemonStatusInfo(
        version: '0.1.0',
        pid: 1,
        startedAt: '2027-01-01T00:00:00.000Z',
        uptimeS: 1.5,
        degradationLevel: 0,
        domains: ['system'],
        lanes: [],
        tools: [],
        requestId: 'fake-1',
      );

  @override
  Future<void> shutdown() async {
    shutdownCalled = true;
    if (exitOnShutdown) _handle?.completeExit(0);
  }

  // -- Phase 2 lane surface (scripted lane A state) ----------------------

  /// Ordered record of lane-level calls: 'panic', 'lane_start',
  /// 'lane_stop', 'shutdown' — the panic-order test asserts on this.
  final List<String> laneCalls = [];
  bool laneACameraOn = false;

  LaneAState _laneA() => LaneAState(
        available: true,
        state: laneACameraOn ? 'running' : 'off',
        cameraOn: laneACameraOn,
        engine: 'fake',
        captureEngine: 'fake',
        reason: null,
        fpsCap: 10,
        framesCaptured: 0,
        framesDropped: 0,
        inferenceCount: 0,
        eventsEmitted: 0,
        activeTracks: 0,
        metadataHistoryEnabled: false,
      );

  @override
  Future<LaneAState> startLaneA() async {
    laneCalls.add('lane_start');
    laneACameraOn = true;
    return _laneA();
  }

  @override
  Future<LaneAState> stopLaneA() async {
    laneCalls.add('lane_stop');
    laneACameraOn = false;
    return _laneA();
  }

  @override
  Future<ScreenQueryResult> screenQuery(ScreenQueryRequest request) async {
    return ScreenQueryResult(
      requestId: request.requestId,
      status: 'ok',
      source: 'ocr',
      text: 'fake',
      blocks: const [],
      description: null,
      elapsedMs: 1,
      cacheHit: false,
      engine: 'fake-ocr',
      notes: const [],
    );
  }

  @override
  Future<void> panicStopLanes() async {
    laneCalls.add('panic');
    laneACameraOn = false;
  }

  @override
  Future<List<ToolEntryInfo>> listTools() async => const [];

  @override
  Future<ToolResult> invokeTool(String name, Map<String, dynamic> params,
          {bool dryRun = false}) =>
      throw UnimplementedError('no tools in this fake');

  @override
  Future<ToolResult> decideConfirmation(String confirmationId,
          {required bool approve}) =>
      throw UnimplementedError('no tools in this fake');

  // -- Phase 4 lane C surface (scripted) --------------------------------

  bool laneCScanning = false;

  LaneCState _laneC() => LaneCState(
        available: true,
        state: laneCScanning ? 'scanning' : 'off',
        captureEngine: 'fake',
        ocrEngine: 'fake-ocr',
        reason: null,
        scansCompleted: 0,
        quietTicks: 0,
        tilesScanned: 0,
        findingsTotal: 0,
        indexEntries: 0,
        indexBytes: 0,
        lastScanAt: null,
        lastFrameHash: null,
        pausedByGuard: false,
      );

  @override
  Future<LaneCState> startLaneC() async {
    laneCalls.add('lane_c_start');
    laneCScanning = true;
    return _laneC();
  }

  @override
  Future<LaneCState> stopLaneC() async {
    laneCalls.add('lane_c_stop');
    laneCScanning = false;
    return _laneC();
  }

  @override
  Future<ScreenScan> triggerScreenScan() async => const ScreenScan(
        scanId: 1,
        frameHash: '0123456789abcdef',
        tilesChanged: 0,
        tilesTotal: 12,
        findings: [],
        fullTextRef: null,
      );

  @override
  Future<List<ScreenSearchResult>> searchScreenIndex(String query,
          {int limit = 20}) async =>
      const [];

  @override
  Stream<DaemonEvent> events() => const Stream<DaemonEvent>.empty();

  @override
  void close() => closed = true;
}

void main() {
  group('DaemonSupervisor', () {
    late Directory runtimeDir;
    late FakeLauncher launcher;
    late List<FakeClient> clients;

    DaemonSupervisor buildSupervisor({
      DaemonClient Function(Uri)? probeFactory,
      Duration readyTimeout = const Duration(seconds: 5),
    }) {
      clients = [];
      return DaemonSupervisor(
        launchConfig: const DaemonLaunchConfig(
          executable: 'python',
          arguments: ['-m', 'liveflow_daemon'],
        ),
        runtimeDir: runtimeDir,
        launcher: launcher,
        clientFactory: (baseUri, token) {
          final client = FakeClient(
            baseUri,
            handle: launcher.handles.isEmpty ? null : launcher.handles.last,
          );
          clients.add(client);
          return client;
        },
        probeFactory: probeFactory,
        tokenGenerator: () => 'f' * 64,
        readyTimeout: readyTimeout,
        readyPollInterval: const Duration(milliseconds: 5),
        heartbeatInterval: const Duration(milliseconds: 25),
        shutdownGrace: const Duration(milliseconds: 300),
        restartBackoff: const [Duration(milliseconds: 1)],
        maxRestarts: 3,
      );
    }

    setUp(() {
      runtimeDir = Directory.systemTemp.createTempSync('daemon_sup_test');
      launcher = FakeLauncher();
    });

    tearDown(() {
      runtimeDir.deleteSync(recursive: true);
    });

    test('start spawns with the token in the environment and becomes running',
        () async {
      final supervisor = buildSupervisor();
      await supervisor.start();
      expect(supervisor.state, DaemonSupervisorState.running);
      expect(supervisor.isRunning, isTrue);
      expect(launcher.handles, hasLength(1));
      final env = launcher.spawnEnvironments.single;
      expect(env['LIVEFLOW_DAEMON_TOKEN'], 'f' * 64);
      expect(env['LIVEFLOW_DAEMON_RUNTIME_DIR'], runtimeDir.path);
      expect(supervisor.runtimeInfo?.pid, launcher.handles.single.pid);
      await supervisor.stop();
      supervisor.dispose();
    });

    test('start is idempotent while running', () async {
      final supervisor = buildSupervisor();
      await supervisor.start();
      await supervisor.start();
      expect(launcher.handles, hasLength(1));
      await supervisor.stop();
      supervisor.dispose();
    });

    test('events carry the system domain tag', () async {
      final supervisor = buildSupervisor();
      final events = <DaemonEvent>[];
      final sub = supervisor.events.listen(events.add);
      await supervisor.start();
      await supervisor.stop();
      await pumpEventQueue();
      await sub.cancel();
      expect(events.map((e) => e.type),
          containsAll(['daemon.starting', 'daemon.started', 'daemon.stopped']));
      expect(events.every((e) => e.domain == DaemonDomain.system), isTrue);
      supervisor.dispose();
    });

    test('two missed heartbeats mark unreachable, recovery marks running',
        () async {
      final supervisor = buildSupervisor();
      await supervisor.start();
      final client = clients.single;
      client.healthScript.addAll([false, false]);
      client.healthGate = Completer<void>();
      // Two misses land, the third tick blocks on the gate: the state
      // must settle at unreachable (no restart — the miss count is 2).
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (supervisor.state != DaemonSupervisorState.unreachable &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      expect(supervisor.state, DaemonSupervisorState.unreachable);
      expect(supervisor.restartCount, 0);
      // Release the gate with healthy answers: back to running.
      client.healthGate!.complete();
      client.healthGate = null;
      final deadline2 = DateTime.now().add(const Duration(seconds: 2));
      while (supervisor.state != DaemonSupervisorState.running &&
          DateTime.now().isBefore(deadline2)) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      expect(supervisor.state, DaemonSupervisorState.running);
      await supervisor.stop();
      supervisor.dispose();
    });

    test('three missed heartbeats trigger exactly one restart', () async {
      final supervisor = buildSupervisor();
      await supervisor.start();
      clients.single.healthScript.addAll([false, false, false]);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(launcher.handles, hasLength(2));
      expect(supervisor.restartCount, 1);
      expect(supervisor.state, DaemonSupervisorState.running);
      await supervisor.stop();
      supervisor.dispose();
    });

    test('process exit triggers restart; budget exhaustion reports failed',
        () async {
      final supervisor = buildSupervisor();
      await supervisor.start();
      // Kill the process 4 times: 3 restarts, then the honest failure.
      for (var i = 0; i < 4; i++) {
        launcher.handles.last.completeExit(1);
        await Future<void>.delayed(const Duration(milliseconds: 120));
      }
      expect(supervisor.restartCount, 3);
      expect(supervisor.state, DaemonSupervisorState.failed);
      expect(supervisor.lastError, contains('exited'));
      supervisor.dispose();
    });

    test('stop asks the API first, removes the runtime file, ends stopped',
        () async {
      final supervisor = buildSupervisor();
      await supervisor.start();
      final runtimeFile = File('${runtimeDir.path}/daemon.json');
      expect(runtimeFile.existsSync(), isTrue);
      await supervisor.stop();
      expect(clients.single.shutdownCalled, isTrue);
      expect(supervisor.state, DaemonSupervisorState.stopped);
      expect(runtimeFile.existsSync(), isFalse);
      expect(launcher.killedTrees, isEmpty); // no force-kill on the clean path
      supervisor.dispose();
    });

    test('panicStop cuts the lanes BEFORE the full daemon shutdown',
        () async {
      final supervisor = buildSupervisor();
      await supervisor.start();
      final client = clients.single;
      await client.startLaneA();
      expect(client.laneACameraOn, isTrue);
      await supervisor.panicStop();
      // The lane-level panic reached the daemon before shutdown did,
      // the camera is off, and the daemon ended fully stopped.
      expect(client.laneCalls, ['lane_start', 'panic']);
      expect(client.laneACameraOn, isFalse);
      expect(client.shutdownCalled, isTrue);
      expect(supervisor.state, DaemonSupervisorState.stopped);
      supervisor.dispose();
    });

    test('stop force-kills a daemon that ignores the shutdown request',
        () async {
      final supervisor = buildSupervisor();
      await supervisor.start();
      final pid = launcher.handles.single.pid;
      clients.single.exitOnShutdown = false; // API answers, process stays
      await supervisor.stop();
      expect(clients.single.shutdownCalled, isTrue);
      expect(launcher.killedTrees, contains(pid));
      expect(supervisor.state, DaemonSupervisorState.stopped);
      expect(File('${runtimeDir.path}/daemon.json').existsSync(), isFalse);
      supervisor.dispose();
    });

    test('orphaned predecessor is killed before the fresh start', () async {
      // A previous daemon (pid 4242) left its runtime file behind.
      File('${runtimeDir.path}/daemon.json').writeAsStringSync(jsonEncode({
        'pid': 4242,
        'port': 49999,
        'started_at': '2026-12-31T23:00:00.000Z',
        'started_epoch': 1798750000.0,
        'protocol': 1,
        'version': '0.1.0',
      }));
      launcher.alivePids.add(4242);
      final supervisor = buildSupervisor(
        probeFactory: (_) => _UnauthorizedProbeClient(),
      );
      await supervisor.start();
      expect(launcher.killedTrees, contains(4242));
      expect(supervisor.state, DaemonSupervisorState.running);
      await supervisor.stop();
      supervisor.dispose();
    });

    test('stale runtime file (daemon gone) is replaced without a kill',
        () async {
      File('${runtimeDir.path}/daemon.json').writeAsStringSync(jsonEncode({
        'pid': 4243,
        'port': 49998,
        'started_at': '2026-12-31T23:00:00.000Z',
        'started_epoch': 1798750000.0,
        'protocol': 1,
        'version': '0.1.0',
      }));
      final supervisor = buildSupervisor(
        probeFactory: (_) => _UnreachableProbeClient(),
      );
      await supervisor.start();
      expect(launcher.killedTrees, isNot(contains(4243)));
      expect(supervisor.state, DaemonSupervisorState.running);
      await supervisor.stop();
      supervisor.dispose();
    });

    test('a daemon that never publishes its runtime file fails honestly',
        () async {
      final silent = _SilentLauncher();
      final supervisor = DaemonSupervisor(
        launchConfig: const DaemonLaunchConfig(
          executable: 'python',
          arguments: ['-m', 'liveflow_daemon'],
        ),
        runtimeDir: runtimeDir,
        launcher: silent,
        clientFactory: (baseUri, token) => FakeClient(baseUri),
        tokenGenerator: () => 'f' * 64,
        readyTimeout: const Duration(milliseconds: 300),
        readyPollInterval: const Duration(milliseconds: 5),
        heartbeatInterval: const Duration(milliseconds: 25),
        restartBackoff: const [Duration(milliseconds: 1)],
      );
      await supervisor.start();
      expect(supervisor.state, DaemonSupervisorState.failed);
      expect(supervisor.lastError, contains('runtime file'));
      supervisor.dispose();
    });
  });
}

class _UnauthorizedProbeClient implements DaemonClient {
  @override
  Uri get baseUri => Uri.parse('http://127.0.0.1:49999');

  @override
  Future<DaemonHealth> health() async => throw const DaemonException(
        'unauthorized',
        'missing or invalid session token',
        statusCode: 401,
      );

  @override
  Future<DaemonStatusInfo> status() async =>
      throw const DaemonException('unauthorized', 'no', statusCode: 401);

  @override
  Future<void> shutdown() async {}

  @override
  Future<LaneAState> startLaneA() async =>
      throw const DaemonException('unauthorized', 'no', statusCode: 401);

  @override
  Future<LaneAState> stopLaneA() async =>
      throw const DaemonException('unauthorized', 'no', statusCode: 401);

  @override
  Future<ScreenQueryResult> screenQuery(ScreenQueryRequest request) async =>
      throw const DaemonException('unauthorized', 'no', statusCode: 401);

  @override
  Future<LaneCState> startLaneC() async =>
      throw const DaemonException('unauthorized', 'no', statusCode: 401);

  @override
  Future<LaneCState> stopLaneC() async =>
      throw const DaemonException('unauthorized', 'no', statusCode: 401);

  @override
  Future<ScreenScan> triggerScreenScan() async =>
      throw const DaemonException('unauthorized', 'no', statusCode: 401);

  @override
  Future<List<ScreenSearchResult>> searchScreenIndex(String query,
          {int limit = 20}) async =>
      throw const DaemonException('unauthorized', 'no', statusCode: 401);

  @override
  Future<void> panicStopLanes() async {}

  @override
  Future<List<ToolEntryInfo>> listTools() async => const [];

  @override
  Future<ToolResult> invokeTool(String name, Map<String, dynamic> params,
          {bool dryRun = false}) =>
      throw const DaemonException('unauthorized', 'no', statusCode: 401);

  @override
  Future<ToolResult> decideConfirmation(String confirmationId,
          {required bool approve}) =>
      throw const DaemonException('unauthorized', 'no', statusCode: 401);

  @override
  Stream<DaemonEvent> events() => const Stream<DaemonEvent>.empty();

  @override
  void close() {}
}

class _UnreachableProbeClient implements DaemonClient {
  @override
  Uri get baseUri => Uri.parse('http://127.0.0.1:49998');

  @override
  Future<DaemonHealth> health() async =>
      throw const DaemonException('connection_failed', 'refused');

  @override
  Future<DaemonStatusInfo> status() async =>
      throw const DaemonException('connection_failed', 'refused');

  @override
  Future<void> shutdown() async {}

  @override
  Future<LaneAState> startLaneA() async =>
      throw const DaemonException('connection_failed', 'refused');

  @override
  Future<LaneAState> stopLaneA() async =>
      throw const DaemonException('connection_failed', 'refused');

  @override
  Future<ScreenQueryResult> screenQuery(ScreenQueryRequest request) async =>
      throw const DaemonException('connection_failed', 'refused');

  @override
  Future<LaneCState> startLaneC() async =>
      throw const DaemonException('connection_failed', 'refused');

  @override
  Future<LaneCState> stopLaneC() async =>
      throw const DaemonException('connection_failed', 'refused');

  @override
  Future<ScreenScan> triggerScreenScan() async =>
      throw const DaemonException('connection_failed', 'refused');

  @override
  Future<List<ScreenSearchResult>> searchScreenIndex(String query,
          {int limit = 20}) async =>
      throw const DaemonException('connection_failed', 'refused');

  @override
  Future<void> panicStopLanes() async {}

  @override
  Future<List<ToolEntryInfo>> listTools() async => const [];

  @override
  Future<ToolResult> invokeTool(String name, Map<String, dynamic> params,
          {bool dryRun = false}) =>
      throw const DaemonException('connection_failed', 'refused');

  @override
  Future<ToolResult> decideConfirmation(String confirmationId,
          {required bool approve}) =>
      throw const DaemonException('connection_failed', 'refused');

  @override
  Stream<DaemonEvent> events() => const Stream<DaemonEvent>.empty();

  @override
  void close() {}
}

/// A launcher whose daemon never writes its runtime file.
class _SilentLauncher implements DaemonProcessLauncher {
  @override
  Future<DaemonProcessHandle> spawn(
    DaemonLaunchConfig config, {
    required Map<String, String> environment,
  }) async =>
      FakeHandle(9999);

  @override
  Future<bool> isProcessAlive(int pid) async => false;

  @override
  Future<void> killProcessTree(int pid) async {}
}
