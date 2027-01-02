// Widget tests for the Phase 4 ScannerPanel against a scripted
// DaemonSupervisor (fake launcher + fake client, the tools panel
// test's pattern): the panel renders the Lane C status and the
// resource-guard degradation, start/stop round-trips through the
// client, a manual scan shows its findings, and the index search
// renders its results.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/daemon/daemon_client.dart';
import 'package:liveflow/core/daemon/daemon_event.dart';
import 'package:liveflow/core/daemon/daemon_process.dart';
import 'package:liveflow/core/daemon/daemon_supervisor.dart';
import 'package:liveflow/features/desktop/scanner_panel.dart';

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
  int _pid = 8000;

  @override
  Future<DaemonProcessHandle> spawn(DaemonLaunchConfig config,
      {required Map<String, String> environment}) async {
    final handle = _FakeHandle(++_pid);
    handles.add(handle);
    alivePids.add(handle.pid);
    File('${runtimeDir.path}/daemon.json').writeAsStringSync(jsonEncode({
      'pid': handle.pid,
      'port': 40000 + handle.pid,
      'started_at': '2027-01-02T09:00:00.000Z',
      'started_epoch': 1798866000.0,
      'protocol': 1,
      'version': '0.4.0',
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

  final StreamController<DaemonEvent> eventBus =
      StreamController<DaemonEvent>.broadcast();
  bool scanning = false;
  int startCalls = 0;
  int stopCalls = 0;
  int scanCalls = 0;
  String? lastQuery;

  LaneCState _laneC() => LaneCState(
        available: true,
        state: scanning ? 'scanning' : 'off',
        captureEngine: 'fake-cap',
        ocrEngine: 'fake-ocr',
        reason: null,
        scansCompleted: 2,
        quietTicks: 4,
        tilesScanned: 24,
        findingsTotal: 3,
        indexEntries: 5,
        indexBytes: 2 * 1024 * 1024,
        lastScanAt: '2027-01-02T10:00:00.000Z',
        lastFrameHash: '0123456789abcdef',
        pausedByGuard: false,
      );

  @override
  Future<DaemonHealth> health() async => const DaemonHealth(
      protocol: 1, version: '0.4.0', uptimeS: 1, requestId: 'fake');

  @override
  Future<DaemonStatusInfo> status() async => DaemonStatusInfo(
        version: '0.4.0',
        pid: 1,
        startedAt: '2027-01-02T09:00:00.000Z',
        uptimeS: 60,
        degradationLevel: 1,
        domains: const ['vision', 'system'],
        lanes: const ['lane_a', 'lane_b', 'lane_c'],
        tools: const [],
        requestId: 'fake',
        laneStates: DaemonLaneStates(
          laneA: const LaneAState(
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
          laneB: const LaneBState(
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
          laneC: _laneC(),
        ),
        resources: const ResourceInfo(
          cpuPercent: 87,
          ramPercent: 55,
          gpuPercent: null,
          level: 1,
          levelSince: '2027-01-02T10:00:00.000Z',
          sampler: 'fake-sampler',
        ),
      );

  @override
  Future<void> shutdown() async => _handle?.completeExit(0);

  @override
  Future<LaneAState> startLaneA() async =>
      throw UnimplementedError('no lane A in this fake');

  @override
  Future<LaneAState> stopLaneA() async =>
      throw UnimplementedError('no lane A in this fake');

  @override
  Future<ScreenQueryResult> screenQuery(ScreenQueryRequest request) async =>
      throw UnimplementedError('no lane B in this fake');

  @override
  Future<LaneCState> startLaneC() async {
    startCalls++;
    scanning = true;
    return _laneC();
  }

  @override
  Future<LaneCState> stopLaneC() async {
    stopCalls++;
    scanning = false;
    return _laneC();
  }

  @override
  Future<ScreenScan> triggerScreenScan() async {
    scanCalls++;
    return const ScreenScan(
      scanId: 9,
      frameHash: '0123456789abcdef',
      tilesChanged: 3,
      tilesTotal: 12,
      findings: [
        ScreenFinding(
          col: 1,
          row: 2,
          kind: 'error',
          textExcerpt: 'Fehler beim Speichern',
          confidence: 0.91,
        ),
        ScreenFinding(
          col: 0,
          row: 0,
          kind: 'dialog',
          textExcerpt: 'Wirklich beenden?',
          confidence: null,
        ),
      ],
      fullTextRef: 9,
    );
  }

  @override
  Future<List<ScreenSearchResult>> searchScreenIndex(String query,
      {int limit = 20}) async {
    lastQuery = query;
    return const [
      ScreenSearchResult(
        scanId: 9,
        ts: '2027-01-02T10:00:00.000Z',
        col: 1,
        row: 2,
        kind: 'error',
        textExcerpt: 'Fehler gefunden',
      ),
    ];
  }

  @override
  Future<void> panicStopLanes() async {}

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
  testWidgets(
      'panel renders Lane C status and degradation, start/stop calls '
      'the client, manual scan shows findings, search shows results',
      (tester) async {
    final runtimeDir =
        Directory.systemTemp.createTempSync('scanner_panel_test');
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
    // in the other desktop panel tests.
    await tester.runAsync(() async {
      await supervisor.start();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(children: [ScannerPanel(supervisor: supervisor)]),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();

      // Status: title, off badge, index counters, honesty card.
      expect(find.text('Bildschirm-Scanner (Lane C)'), findsOneWidget);
      expect(find.text('AUS'), findsOneWidget);
      expect(find.textContaining('5 Einträge'), findsOneWidget);
      expect(find.textContaining('2.00 MB'), findsOneWidget);
      expect(find.textContaining('Ruhe-Ticks: 4'), findsOneWidget);
      expect(find.text('Was lokal läuft — und was nicht'), findsOneWidget);

      // Degradation level 1 is shown honestly, with its effect.
      expect(find.text('STUFE 1'), findsOneWidget);
      expect(
        find.textContaining('Stufe 1: Scanner pausiert'),
        findsOneWidget,
      );
      expect(find.textContaining('CPU: 87 %'), findsOneWidget);

      // Start the background loop through the client.
      await tester.tap(find.text('Starten'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump();
      expect(client.startCalls, 1);
      expect(find.text('SCANNT'), findsOneWidget);

      // Manual scan: summary line and findings with kind badges.
      await tester.tap(find.text('Jetzt scannen'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump();
      expect(client.scanCalls, 1);
      expect(
        find.textContaining('Scan #9 · 3 von 12 Tiles geändert'),
        findsOneWidget,
      );
      expect(find.text('Fehler beim Speichern'), findsOneWidget);
      expect(find.text('ERROR'), findsWidgets);
      expect(find.text('DIALOG'), findsOneWidget);

      // Index search renders its results.
      await tester.ensureVisible(find.text('Suchen'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'fehler');
      await tester.tap(find.text('Suchen'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump();
      expect(client.lastQuery, 'fehler');
      expect(find.text('Fehler gefunden'), findsOneWidget);
      expect(find.textContaining('Scan #9 · 2027-01-02'), findsOneWidget);

      // Stop the loop again.
      await tester.ensureVisible(find.text('Stoppen'));
      await tester.pump();
      await tester.tap(find.text('Stoppen'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump();
      expect(client.stopCalls, 1);
      expect(find.text('AUS'), findsOneWidget);
    });
  });
}
