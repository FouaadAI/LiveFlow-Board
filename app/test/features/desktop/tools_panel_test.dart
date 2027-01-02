// Widget tests for the Phase 3 ToolsPanel against a scripted
// DaemonSupervisor (fake launcher + fake client, the vision panel
// test's pattern): the registry renders with its risk badges, a
// read-only tool runs directly, and window_focus goes through the
// real confirmation flow — card first, execution only after the
// user taps "Ausführen".

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/daemon/daemon_client.dart';
import 'package:liveflow/core/daemon/daemon_event.dart';
import 'package:liveflow/core/daemon/daemon_process.dart';
import 'package:liveflow/core/daemon/daemon_supervisor.dart';
import 'package:liveflow/features/desktop/tools_panel.dart';

class _FakeHandle implements DaemonProcessHandle {
  _FakeHandle(this.pid);
  @override
  final int pid;
  final Completer<int> _exit = Completer<int>();
  @override
  Stream<String> get output => const Stream<String>.empty();
  @override
  Future<int> get exitCode => _exit.future;
  void completeExit(int code) {
    if (!_exit.isCompleted) _exit.complete(code);
  }

  @override
  void kill() => completeExit(137);
}

class _FakeLauncher implements DaemonProcessLauncher {
  _FakeLauncher(this.runtimeDir);
  final Directory runtimeDir;
  final List<_FakeHandle> handles = [];
  final Set<int> alivePids = {};
  int _pid = 7000;

  @override
  Future<DaemonProcessHandle> spawn(DaemonLaunchConfig config,
      {required Map<String, String> environment}) async {
    final handle = _FakeHandle(++_pid);
    handles.add(handle);
    alivePids.add(handle.pid);
    File('${runtimeDir.path}/daemon.json').writeAsStringSync(jsonEncode({
      'pid': handle.pid,
      'port': 40000 + handle.pid,
      'started_at': '2027-01-01T00:00:00.000Z',
      'started_epoch': 1798761600.0,
      'protocol': 1,
      'version': '0.3.0',
    }));
    return handle;
  }

  @override
  Future<bool> isProcessAlive(int pid) async => alivePids.contains(pid);

  @override
  Future<void> killProcessTree(int pid) async {
    alivePids.remove(pid);
  }
}

ToolEntryInfo _entry(String name, String risk, {bool available = true}) {
  return ToolEntryInfo(
    name: name,
    version: 1,
    description: 'Beschreibung von $name',
    riskLevel: risk,
    dryRunSupported: risk == 'read_only',
    timeoutMs: 2000,
    allowedRoots: const [],
    inputSchema: const {'type': 'object'},
    available: available,
    unavailableReason: null,
  );
}

class _FakeClient implements DaemonClient {
  _FakeClient(this.baseUri, this._handle);

  @override
  final Uri baseUri;
  final _FakeHandle? _handle;

  final StreamController<DaemonEvent> eventBus =
      StreamController<DaemonEvent>.broadcast();
  int focusCalls = 0;
  ToolConfirmation? lastConfirmation;

  @override
  Future<DaemonHealth> health() async => const DaemonHealth(
      protocol: 1, version: '0.3.0', uptimeS: 1, requestId: 'fake');

  @override
  Future<DaemonStatusInfo> status() async => DaemonStatusInfo(
        version: '0.3.0',
        pid: 1,
        startedAt: '2027-01-01T00:00:00.000Z',
        uptimeS: 1,
        degradationLevel: 0,
        domains: const ['tools', 'system'],
        lanes: const [],
        tools: const ['calculator', 'window_focus', 'shell_exec'],
        requestId: 'fake',
        laneStates: const DaemonLaneStates(
          laneA: LaneAState(
            available: false,
            state: 'unavailable',
            cameraOn: false,
            engine: null,
            captureEngine: null,
            reason: 'fake',
            fpsCap: 10,
            framesCaptured: 0,
            framesDropped: 0,
            inferenceCount: 0,
            eventsEmitted: 0,
            activeTracks: 0,
            metadataHistoryEnabled: false,
          ),
          laneB: LaneBState(
            available: false,
            state: 'unavailable',
            engine: null,
            reason: 'fake',
            vlm: 'disabled',
            queries: 0,
            busyAnswers: 0,
            cacheEntries: 0,
            cacheHits: 0,
            cacheMisses: 0,
          ),
        ),
      );

  @override
  Future<void> shutdown() async => _handle?.completeExit(0);

  @override
  Future<LaneAState> startLaneA() async =>
      throw UnimplementedError('no lanes in this fake');

  @override
  Future<LaneAState> stopLaneA() async =>
      throw UnimplementedError('no lanes in this fake');

  @override
  Future<ScreenQueryResult> screenQuery(ScreenQueryRequest request) async =>
      throw UnimplementedError('no lanes in this fake');

  @override
  Future<LaneCState> startLaneC() async =>
      throw UnimplementedError('no lane C in this fake');

  @override
  Future<LaneCState> stopLaneC() async =>
      throw UnimplementedError('no lane C in this fake');

  @override
  Future<ScreenScan> triggerScreenScan() async =>
      throw UnimplementedError('no lane C in this fake');

  @override
  Future<List<ScreenSearchResult>> searchScreenIndex(String query,
          {int limit = 20}) async =>
      throw UnimplementedError('no lane C in this fake');

  @override
  Future<void> panicStopLanes() async {}

  @override
  Future<List<ToolEntryInfo>> listTools() async => [
        _entry('calculator', 'read_only'),
        _entry('window_focus', 'side_effect_confirm'),
        _entry('shell_exec', 'blocked'),
      ];

  @override
  Future<ToolResult> invokeTool(String name, Map<String, dynamic> params,
      {bool dryRun = false}) async {
    if (name == 'calculator') {
      return const ToolResult(
        tool: 'calculator',
        status: 'ok',
        dryRun: false,
        result: {'expression': '2 + 3 * 4', 'value': 14},
        errorCode: null,
        errorMessage: null,
        elapsedMs: 1,
        confirmation: null,
      );
    }
    if (name == 'window_focus') {
      final now = DateTime.now().toUtc();
      final confirmation = ToolConfirmation(
        id: 'conf-9',
        tool: 'window_focus',
        riskLevel: 'side_effect_confirm',
        params: const {'hwnd': 101},
        createdAt: now,
        expiresAt: now.add(const Duration(seconds: 60)),
        status: 'pending',
      );
      lastConfirmation = confirmation;
      return ToolResult(
        tool: 'window_focus',
        status: 'confirmation_required',
        dryRun: false,
        result: null,
        errorCode: null,
        errorMessage: null,
        elapsedMs: 1,
        confirmation: confirmation,
      );
    }
    throw UnimplementedError('unexpected tool $name');
  }

  @override
  Future<ToolResult> decideConfirmation(String confirmationId,
      {required bool approve}) async {
    if (approve) focusCalls++;
    return ToolResult(
      tool: 'window_focus',
      status: approve ? 'ok' : 'denied',
      dryRun: false,
      result: approve ? const {'focused': true, 'hwnd': 101} : null,
      errorCode: null,
      errorMessage: null,
      elapsedMs: 2,
      confirmation: lastConfirmation,
    );
  }

  @override
  Stream<DaemonEvent> events() => eventBus.stream;

  @override
  void close() {}
}

void main() {
  testWidgets(
      'panel lists tools, runs read-only directly, and confirms '
      'window_focus before executing', (tester) async {
    final runtimeDir =
        Directory.systemTemp.createTempSync('tools_panel_test');
    addTearDown(() => runtimeDir.deleteSync(recursive: true));
    final launcher = _FakeLauncher(runtimeDir);
    late _FakeClient client;
    final supervisor = DaemonSupervisor(
      launchConfig: const DaemonLaunchConfig(
        executable: 'python',
        arguments: ['-m', 'liveflow_daemon'],
      ),
      runtimeDir: runtimeDir,
      launcher: launcher,
      clientFactory: (baseUri, token) {
        client = _FakeClient(
          baseUri,
          launcher.handles.isEmpty ? null : launcher.handles.last,
        );
        return client;
      },
      tokenGenerator: () => 'f' * 64,
      readyTimeout: const Duration(seconds: 5),
      readyPollInterval: const Duration(milliseconds: 5),
      heartbeatInterval: const Duration(milliseconds: 25),
      shutdownGrace: const Duration(milliseconds: 300),
      restartBackoff: const [Duration(milliseconds: 1)],
      maxRestarts: 0,
    );
    addTearDown(supervisor.dispose);

    // Real timers/IO (supervisor heartbeat) — runAsync pattern, as
    // in the vision panel test.
    await tester.runAsync(() async {
      await supervisor.start();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            // The panel lives in the settings ListView in production;
            // mirror that so its natural height can scroll.
            body: ListView(children: [ToolsPanel(supervisor: supervisor)]),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();

      // The registry renders with its classifications.
      expect(find.text('calculator'), findsOneWidget);
      expect(find.text('window_focus'), findsOneWidget);
      expect(find.text('NUR LESEN'), findsWidgets);
      expect(find.text('BESTÄTIGUNG NÖTIG'), findsWidgets);
      expect(find.text('BLOCKIERT'), findsOneWidget);

      // Read-only runs directly and lands in the log.
      await tester.tap(find.widgetWithText(TextButton, 'Testen').first);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump();
      expect(find.textContaining('"value":14'), findsOneWidget);

      // window_focus asks first: the card appears, nothing ran.
      await tester.tap(find.text('Testen (fragt nach)'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump();
      expect(find.text('Ausführen'), findsOneWidget);
      expect(client.focusCalls, 0);

      // Approve: the tool runs, the card disappears.
      await tester.tap(find.text('Ausführen'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump();
      expect(client.focusCalls, 1);
      expect(find.text('Ausführen'), findsNothing);
      expect(find.textContaining('ausgeführt'), findsWidgets);
    });
  });
}
