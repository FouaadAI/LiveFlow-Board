/// Vision panel (desktop expansion, Phase 2): the minimal in-app
/// surface for Lane A (camera) and Lane B (screen analysis).
///
/// Shown only where a [DaemonSupervisor] exists — i.e. on Windows,
/// wired from the settings screen. Android never builds it.
///
/// Honest scaffolding notes (same convention as desktop_shell.dart):
/// - The labels are German constants for the Phase 2 scaffold; they
///   become regular i18n keys in a later phase through the same
///   40-language parity process as every other UI string.
/// - Lane B is triggered as a full-screen analysis here; an ROI
///   selection overlay is a later UI step. The result always shows
///   which stage answered (`source`) — no silent capability claims.
/// - The camera indicator is bound to the daemon-reported
///   `camera_on` state, never to local optimism: if the daemon says
///   the camera is off (or unreachable), the panel says so.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/daemon/daemon_client.dart';
import '../../core/daemon/daemon_event.dart';
import '../../core/daemon/daemon_supervisor.dart';

class VisionPanel extends StatefulWidget {
  const VisionPanel({super.key, required this.supervisor});

  final DaemonSupervisor supervisor;

  @override
  State<VisionPanel> createState() => _VisionPanelState();
}

class _VisionPanelState extends State<VisionPanel> {
  LaneAState? _laneA;
  LaneBState? _laneB;
  String? _statusError;
  bool _laneBusy = false;
  bool _queryBusy = false;
  ScreenQueryResult? _lastResult;
  String? _queryError;
  final List<DaemonEvent> _detections = [];

  StreamSubscription<DaemonSupervisorState>? _stateSubscription;
  StreamSubscription<DaemonEvent>? _eventSubscription;
  DaemonClient? _subscribedClient;
  int _queryCounter = 0;

  DaemonClient? get _client => widget.supervisor.client;

  @override
  void initState() {
    super.initState();
    _stateSubscription = widget.supervisor.stateChanges.listen((_) {
      _syncEventSubscription();
      unawaited(_refreshStatus());
    });
    _syncEventSubscription();
    unawaited(_refreshStatus());
  }

  @override
  void dispose() {
    unawaited(_stateSubscription?.cancel());
    unawaited(_eventSubscription?.cancel());
    super.dispose();
  }

  void _syncEventSubscription() {
    final client = _client;
    if (identical(client, _subscribedClient)) return;
    unawaited(_eventSubscription?.cancel());
    _eventSubscription = null;
    _subscribedClient = client;
    if (client == null) return;
    _eventSubscription = client.events().listen(
      (event) {
        if (!mounted || event.domain != DaemonDomain.vision) return;
        setState(() {
          if (event.type == 'camera.detection') {
            _detections.insert(0, event);
            if (_detections.length > 8) {
              _detections.removeLast();
            }
          } else if (event.type == 'camera.status') {
            _laneA = LaneAState.fromJson(event.payload);
          }
        });
      },
      onError: (_) {
        // A dead event stream is visible in the status line on the
        // next refresh; it must never crash the panel.
      },
    );
  }

  Future<void> _refreshStatus() async {
    final client = _client;
    if (client == null) {
      if (mounted) {
        setState(() {
          _laneA = null;
          _laneB = null;
          _statusError = 'Daemon nicht verbunden';
        });
      }
      return;
    }
    try {
      final status = await client.status();
      if (!mounted) return;
      setState(() {
        _laneA = status.laneStates?.laneA;
        _laneB = status.laneStates?.laneB;
        _statusError = status.laneStates == null
            ? 'Daemon ohne Lane-Status (Phase-1-Stand)'
            : null;
      });
    } on DaemonException catch (error) {
      if (!mounted) return;
      setState(() => _statusError = 'Status nicht lesbar: ${error.message}');
    }
  }

  Future<void> _toggleLaneA() async {
    final client = _client;
    final laneA = _laneA;
    if (client == null || laneA == null || _laneBusy) return;
    setState(() => _laneBusy = true);
    try {
      final next = laneA.cameraOn
          ? await client.stopLaneA()
          : await client.startLaneA();
      if (!mounted) return;
      setState(() {
        _laneA = next;
        _statusError = null;
      });
    } on DaemonException catch (error) {
      if (!mounted) return;
      setState(() => _statusError = error.message);
    } finally {
      if (mounted) setState(() => _laneBusy = false);
    }
  }

  Future<void> _runScreenQuery() async {
    final client = _client;
    if (client == null || _queryBusy) return;
    _queryCounter += 1;
    setState(() {
      _queryBusy = true;
      _queryError = null;
    });
    try {
      final result = await client.screenQuery(
        ScreenQueryRequest(
          requestId: 'panel-$_queryCounter',
          mode: 'fullscreen',
        ),
      );
      if (!mounted) return;
      setState(() => _lastResult = result);
    } on DaemonException catch (error) {
      if (!mounted) return;
      setState(() => _queryError = error.message);
    } finally {
      if (mounted) setState(() => _queryBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.videocam_outlined),
                const SizedBox(width: 8),
                Text(
                  'Desktop-Vision (Phase 2)',
                  style: theme.textTheme.titleMedium,
                ),
              ],
            ),
            if (_statusError != null) ...[
              const SizedBox(height: 8),
              Text(
                _statusError!,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.error),
              ),
            ],
            const SizedBox(height: 12),
            _buildLaneA(context),
            const Divider(height: 24),
            _buildLaneB(context),
          ],
        ),
      ),
    );
  }

  Widget _buildLaneA(BuildContext context) {
    final theme = Theme.of(context);
    final laneA = _laneA;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.circle,
              size: 12,
              color: laneA?.cameraOn == true
                  ? Colors.red
                  : theme.disabledColor,
            ),
            const SizedBox(width: 8),
            Text(
              laneA?.cameraOn == true
                  ? 'Kamera AN — Lane A läuft'
                  : 'Kamera aus',
              style: theme.textTheme.titleSmall,
            ),
            const Spacer(),
            if (laneA != null && laneA.available)
              FilledButton.tonal(
                onPressed: _laneBusy ? null : _toggleLaneA,
                child: Text(laneA.cameraOn ? 'Stoppen' : 'Starten'),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          switch (laneA) {
            null => 'Lane-Status unbekannt',
            LaneAState(available: false) =>
              'Nicht verfügbar: ${laneA.reason ?? 'Adapter fehlt'}',
            LaneAState() =>
              'Engine: ${laneA.engine ?? '—'} · ${laneA.fpsCap.toStringAsFixed(0)} FPS · '
                  'Frames: ${laneA.framesCaptured} (verworfen: ${laneA.framesDropped}) · '
                  'Tracks: ${laneA.activeTracks}',
          },
          style: theme.textTheme.bodySmall,
        ),
        if (_detections.isNotEmpty) ...[
          const SizedBox(height: 8),
          for (final event in _detections)
            Text(
              '• ${event.payload['label']} · ${event.payload['direction']} · '
              '${event.payload['distance_band']} · Track ${event.payload['track_id']}',
              style: theme.textTheme.bodySmall,
            ),
        ],
      ],
    );
  }

  Widget _buildLaneB(BuildContext context) {
    final theme = Theme.of(context);
    final laneB = _laneB;
    final result = _lastResult;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('Bildschirm-Analyse (Lane B)',
                style: theme.textTheme.titleSmall),
            const Spacer(),
            FilledButton.tonal(
              onPressed: laneB?.available == true && !_queryBusy
                  ? _runScreenQuery
                  : null,
              child: Text(_queryBusy ? 'Analysiert …' : 'Analysieren'),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          switch (laneB) {
            null => 'Lane-Status unbekannt',
            LaneBState(available: false) =>
              'Nicht verfügbar: ${laneB.reason ?? 'Adapter fehlt'}',
            LaneBState() =>
              'OCR: ${laneB.engine ?? '—'} · Cache: ${laneB.cacheEntries} Einträge '
                  '(${laneB.cacheHits} Treffer) · VLM: deaktiviert (D5)',
          },
          style: theme.textTheme.bodySmall,
        ),
        if (_queryError != null) ...[
          const SizedBox(height: 8),
          Text(
            _queryError!,
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.error),
          ),
        ],
        if (result != null) ...[
          const SizedBox(height: 8),
          Text(
            'Quelle: ${result.source} · ${result.elapsedMs.toStringAsFixed(0)} ms'
            '${result.cacheHit ? ' · Cache-Treffer' : ''}',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 4),
          SelectableText(
            (result.text == null || result.text!.isEmpty)
                ? '(kein Text erkannt)'
                : result.text!,
            style: theme.textTheme.bodyMedium,
          ),
          if (result.notes.isNotEmpty)
            Text(
              'Hinweise: ${result.notes.join(', ')}',
              style: theme.textTheme.bodySmall,
            ),
        ],
      ],
    );
  }
}
