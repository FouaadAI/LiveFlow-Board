// Widget tests for the Phase 2 VisionPanel against a scripted
// DaemonSupervisor (fake launcher + fake client, the supervisor
// test's pattern): the camera indicator follows the DAEMON state,
// Lane A start/stop round-trips through the client, Lane B renders
// the result with its answering stage, and camera.detection events
// land in the detections list.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/daemon/daemon_client.dart';
import 'package:liveflow/core/daemon/daemon_event.dart';
import 'package:liveflow/core/daemon/daemon_process.dart';
import 'package:liveflow/core/daemon/daemon_supervisor.dart';
import 'package:liveflow/features/desktop/vision_panel.dart';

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
  int _pid = 9000;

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
      'version': '0.2.0',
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

class _FakeClient implements DaemonClient {
  _FakeClient(this.baseUri, this._handle);

  @override
  final Uri baseUri;
  final _FakeHandle? _handle;

  bool cameraOn = false;
  final StreamController<DaemonEvent> eventBus =
      StreamController<DaemonEvent>.broadcast();

  LaneAState _laneA() => LaneAState(
        available: true,
        state: cameraOn ? 'running' : 'off',
        cameraOn: cameraOn,
        engine: 'fake',
        captureEngine: 'fake',
        reason: null,
        fpsCap: 10,
        framesCaptured: 7,
        framesDropped: 1,
        inferenceCount: 6,
        eventsEmitted: 2,
        activeTracks: cameraOn ? 1 : 0,
        metadataHistoryEnabled: false,
      );

  LaneBState _laneB() => const LaneBState(
        available: true,
        state: 'ready',
        engine: 'fake-ocr',
        reason: null,
        vlm: 'disabled',
        queries: 0,
        busyAnswers: 0,
        cacheEntries: 0,
        cacheHits: 0,
        cacheMisses: 0,
      );

  @override
  Future<DaemonHealth> health() async => const DaemonHealth(
        protocol: 1,
        version: '0.2.0',
        uptimeS: 1,
        requestId: 'fake',
      );

  @override
  Future<DaemonStatusInfo> status() async => DaemonStatusInfo(
        version: '0.2.0',
        pid: 1,
        startedAt: '2027-01-01T00:00:00.000Z',
        uptimeS: 1,
        degradationLevel: 0,
        domains: const ['vision', 'system'],
        lanes: const ['lane_a', 'lane_b'],
        tools: const [],
        requestId: 'fake',
        laneStates: DaemonLaneStates(laneA: _laneA(), laneB: _laneB()),
      );

  @override
  Future<void> shutdown() async => _handle?.completeExit(0);

  @override
  Future<LaneAState> startLaneA() async {
    cameraOn = true;
    return _laneA();
  }

  @override
  Future<LaneAState> stopLaneA() async {
    cameraOn = false;
    return _laneA();
  }

  @override
  Future<ScreenQueryResult> screenQuery(ScreenQueryRequest request) async =>
      const ScreenQueryResult(
        requestId: 'panel-1',
        status: 'ok',
        source: 'ocr',
        text: 'Erkannter Bildschirmtext',
        blocks: [],
        description: null,
        elapsedMs: 42,
        cacheHit: false,
        engine: 'fake-ocr',
        notes: [],
      );

  @override
  Future<void> panicStopLanes() async {
    cameraOn = false;
  }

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
  Future<List<ToolEntryInfo>> listTools() async => const [];

  @override
  Future<ToolResult> invokeTool(String name, Map<String, dynamic> params,
          {bool dryRun = false}) =>
      throw UnimplementedError('no tools in this fake');

  @override
  Future<ToolResult> decideConfirmation(String confirmationId,
          {required bool approve}) =>
      throw UnimplementedError('no tools in this fake');

  @override
  Stream<DaemonEvent> events() => eventBus.stream;

  @override
  void close() {}
}

void main() {
  testWidgets('panel shows daemon lane state, starts/stops Lane A, '
      'renders Lane B results and detection events', (tester) async {
    final runtimeDir =
        Directory.systemTemp.createTempSync('vision_panel_test');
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

    // The supervisor runs on REAL timers/IO (heartbeat, runtime
    // file), which the widget test's fake-async zone would deadlock —
    // the whole interaction therefore runs inside runAsync with real
    // delays, pumping frames explicitly between steps.
    await tester.runAsync(() async {
      await supervisor.start();

      await tester.pumpWidget(
        MaterialApp(
            home: Scaffold(body: VisionPanel(supervisor: supervisor))),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();

      // Daemon says the camera is off; the panel must say so too.
      expect(find.text('Kamera aus'), findsOneWidget);
      expect(find.textContaining('OCR: fake-ocr'), findsOneWidget);

      // Start Lane A through the panel.
      await tester.tap(find.text('Starten'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();
      expect(client.cameraOn, isTrue);
      expect(find.text('Kamera AN — Lane A läuft'), findsOneWidget);

      // A detection event from the daemon stream shows up in the list.
      client.eventBus.add(DaemonEvent.fromJson(const {
        'type': 'camera.detection',
        'domain': 'vision',
        'ts': '2027-01-01T00:00:01.000Z',
        'payload': {
          'track_id': 1,
          'label': 'person',
          'direction': 'left',
          'distance_band': 'near',
        },
      }));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump();
      expect(find.textContaining('person · left · near · Track 1'),
          findsOneWidget);

      // Lane B: run the analysis and see the result + its source.
      await tester.tap(find.text('Analysieren'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();
      expect(find.text('Erkannter Bildschirmtext'), findsOneWidget);
      expect(find.textContaining('Quelle: ocr'), findsOneWidget);

      // Stop Lane A again.
      await tester.tap(find.text('Stoppen'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();
      expect(client.cameraOn, isFalse);
      expect(find.text('Kamera aus'), findsOneWidget);

      await supervisor.stop();
    });
  });
}
