import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/daemon/daemon_client.dart';
import '../../core/daemon/daemon_event.dart';
import '../../core/daemon/daemon_supervisor.dart';
import 'desktop_theme.dart';

/// The Phase-4 scanner panel in the Aurora Glass desktop design:
/// Lane C (the background screen scanner) with its start/stop
/// control, a manual scan, the last scan's findings, the index
/// counters and the index search — plus the resource guard's
/// degradation level, shown honestly instead of failing silently.
///
/// Shown only where a [DaemonSupervisor] exists (Windows desktop);
/// on Android nothing of this exists. Labels are German scaffold
/// literals like the other desktop panels' (i18n keys come in the
/// language phase).
///
/// Refresh/event pattern follows VisionPanel: the status is read
/// through the client on supervisor state changes, and completed
/// background scans arrive as `screen.scan` events (domain vision)
/// on the client's event stream.
class ScannerPanel extends StatefulWidget {
  const ScannerPanel({super.key, required this.supervisor});

  final DaemonSupervisor supervisor;

  @override
  State<ScannerPanel> createState() => _ScannerPanelState();
}

class _ScannerPanelState extends State<ScannerPanel> {
  LaneCState? _laneC;
  ResourceInfo? _resources;
  int _degradationLevel = 0;
  String? _statusError;
  bool _laneBusy = false;
  bool _scanBusy = false;
  ScreenScan? _lastScan;
  DateTime? _lastScanAt;
  String? _scanError;
  final TextEditingController _searchText = TextEditingController();
  List<ScreenSearchResult> _searchResults = const [];
  bool _searchBusy = false;
  bool _searched = false;
  String? _searchError;

  StreamSubscription<DaemonSupervisorState>? _stateSubscription;
  StreamSubscription<DaemonEvent>? _eventSubscription;
  DaemonClient? _subscribedClient;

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
    _searchText.dispose();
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
        if (!mounted) return;
        if (event.isScreenScan) {
          setState(() {
            _lastScan = ScreenScan.fromJson(event.payload);
            _lastScanAt = event.ts.toLocal();
          });
          unawaited(_refreshStatus());
        } else if (event.isDaemonStatus) {
          unawaited(_refreshStatus());
        }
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
          _laneC = null;
          _resources = null;
          _statusError = 'Daemon nicht verbunden';
        });
      }
      return;
    }
    try {
      final status = await client.status();
      if (!mounted) return;
      setState(() {
        _laneC = status.laneStates?.laneC;
        _resources = status.resources;
        _degradationLevel = status.resources?.level ?? status.degradationLevel;
        _statusError = switch (status.laneStates) {
          null => 'Daemon ohne Lane-Status (Phase-1-Stand)',
          DaemonLaneStates(laneC: null) =>
            'Daemon ohne Lane C (Stand vor Phase 4)',
          _ => null,
        };
      });
    } on DaemonException catch (error) {
      if (!mounted) return;
      setState(() => _statusError = 'Status nicht lesbar: ${error.message}');
    }
  }

  Future<void> _toggleLaneC() async {
    final client = _client;
    final laneC = _laneC;
    if (client == null || laneC == null || _laneBusy) return;
    setState(() => _laneBusy = true);
    try {
      final next = laneC.state == 'scanning' || laneC.state == 'paused'
          ? await client.stopLaneC()
          : await client.startLaneC();
      if (!mounted) return;
      setState(() {
        _laneC = next;
        _statusError = null;
      });
    } on DaemonException catch (error) {
      if (!mounted) return;
      setState(() => _statusError = error.message);
    } finally {
      if (mounted) setState(() => _laneBusy = false);
    }
  }

  Future<void> _runManualScan() async {
    final client = _client;
    if (client == null || _scanBusy) return;
    setState(() {
      _scanBusy = true;
      _scanError = null;
    });
    try {
      final scan = await client.triggerScreenScan();
      if (!mounted) return;
      setState(() {
        _lastScan = scan;
        _lastScanAt = DateTime.now();
      });
      unawaited(_refreshStatus());
    } on DaemonException catch (error) {
      if (!mounted) return;
      setState(() => _scanError = error.message);
    } finally {
      if (mounted) setState(() => _scanBusy = false);
    }
  }

  Future<void> _runSearch() async {
    final client = _client;
    final query = _searchText.text.trim();
    if (client == null || _searchBusy || query.isEmpty) return;
    setState(() {
      _searchBusy = true;
      _searchError = null;
    });
    try {
      final results = await client.searchScreenIndex(query);
      if (!mounted) return;
      setState(() {
        _searchResults = results;
        _searched = true;
      });
    } on DaemonException catch (error) {
      if (!mounted) return;
      setState(() => _searchError = error.message);
    } finally {
      if (mounted) setState(() => _searchBusy = false);
    }
  }

  static String _time(DateTime value) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(value.hour)}:${two(value.minute)}:${two(value.second)}';
  }

  @override
  Widget build(BuildContext context) {
    final laneC = _laneC;
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: AuroraGlass.backdropGradient,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.all(Radius.circular(24)),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.document_scanner_outlined,
                  color: AuroraGlass.textPrimary),
              const SizedBox(width: 10),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Bildschirm-Scanner (Lane C)',
                      style: TextStyle(
                        color: AuroraGlass.textPrimary,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      'Beobachtet Bildschirmänderungen lokal und liest '
                      'Text per OCR — ohne Cloud.',
                      style: TextStyle(
                        color: AuroraGlass.textSecondary,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
              if (laneC != null) _stateBadge(laneC.state),
              IconButton(
                onPressed: _refreshStatus,
                icon: const Icon(Icons.refresh,
                    color: AuroraGlass.textSecondary),
                tooltip: 'Aktualisieren',
              ),
            ],
          ),
          if (_degradationLevel > 0) ...[
            const SizedBox(height: 12),
            _degradationCard(),
          ],
          if (_statusError != null) ...[
            const SizedBox(height: 10),
            Text(
              _statusError!,
              style: const TextStyle(color: AuroraGlass.danger, fontSize: 13),
            ),
          ],
          const SizedBox(height: 14),
          _controlsCard(laneC),
          const SizedBox(height: 10),
          _indexCard(laneC),
          const SizedBox(height: 10),
          _lastScanCard(),
          const SizedBox(height: 10),
          _searchCard(),
          const SizedBox(height: 10),
          _honestyCard(),
        ],
      ),
    );
  }

  Widget _stateBadge(String state) {
    final (label, color) = switch (state) {
      'scanning' => ('SCANNT', AuroraGlass.ok),
      'paused' => ('PAUSIERT', AuroraGlass.attention),
      'off' => ('AUS', AuroraGlass.textMuted),
      'unavailable' => ('NICHT VERFÜGBAR', AuroraGlass.danger),
      'error' => ('FEHLER', AuroraGlass.danger),
      _ => (state.toUpperCase(), AuroraGlass.textMuted),
    };
    return AuroraGlass.badge(label, color);
  }

  Widget _degradationCard() {
    final level = _degradationLevel;
    final color = level >= 2 ? AuroraGlass.danger : AuroraGlass.attention;
    final text = switch (level) {
      1 => 'Ressourcen-Wächter, Stufe 1: Scanner pausiert.',
      2 => 'Ressourcen-Wächter, Stufe 2: Kamera-FPS gedrosselt.',
      _ => 'Ressourcen-Wächter, Stufe 3: Kamera gestoppt.',
    };
    final resources = _resources;
    String pct(double? value) =>
        value == null ? '—' : '${value.toStringAsFixed(0)} %';
    return Container(
      width: double.infinity,
      decoration: AuroraGlass.cardDecoration(),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              AuroraGlass.badge('STUFE $level', color),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  text,
                  style: const TextStyle(
                    color: AuroraGlass.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          if (resources != null) ...[
            const SizedBox(height: 6),
            Text(
              'CPU: ${pct(resources.cpuPercent)} · RAM: '
              '${pct(resources.ramPercent)} · GPU: ${pct(resources.gpuPercent)}'
              ' · Messung: ${resources.sampler}',
              style: const TextStyle(
                color: AuroraGlass.textSecondary,
                fontSize: 12,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _controlsCard(LaneCState? laneC) {
    final running =
        laneC != null && (laneC.state == 'scanning' || laneC.state == 'paused');
    return Container(
      width: double.infinity,
      decoration: AuroraGlass.cardDecoration(),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            switch (laneC) {
              null => 'Lane-Status unbekannt',
              LaneCState(available: false) =>
                'Nicht verfügbar: ${laneC.reason ?? 'Adapter fehlt'}',
              LaneCState() =>
                'Capture: ${laneC.captureEngine ?? '—'} · OCR: '
                    '${laneC.ocrEngine ?? '—'}'
                    '${laneC.pausedByGuard ? ' · vom Ressourcen-Wächter pausiert' : ''}'
                    '${laneC.reason != null ? ' · ${laneC.reason}' : ''}',
            },
            style: const TextStyle(
              color: AuroraGlass.textSecondary,
              fontSize: 12.5,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              TextButton(
                onPressed:
                    laneC?.available == true && !_laneBusy ? _toggleLaneC : null,
                child: Text(
                  running ? 'Stoppen' : 'Starten',
                  style: const TextStyle(color: AuroraGlass.accent),
                ),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed:
                    laneC?.available == true && !_scanBusy ? _runManualScan : null,
                child: Text(
                  _scanBusy ? 'Scannt …' : 'Jetzt scannen',
                  style: const TextStyle(color: AuroraGlass.accent),
                ),
              ),
            ],
          ),
          if (_scanError != null) ...[
            const SizedBox(height: 4),
            Text(
              _scanError!,
              style: const TextStyle(color: AuroraGlass.danger, fontSize: 12.5),
            ),
          ],
        ],
      ),
    );
  }

  Widget _indexCard(LaneCState? laneC) {
    final mb = laneC == null
        ? '—'
        : (laneC.indexBytes / (1024 * 1024)).toStringAsFixed(2);
    return Container(
      width: double.infinity,
      decoration: AuroraGlass.cardDecoration(),
      padding: const EdgeInsets.all(12),
      child: Text(
        laneC == null
            ? 'Index: unbekannt'
            : 'Index: ${laneC.indexEntries} Einträge · $mb MB · '
                'Scans abgeschlossen: ${laneC.scansCompleted} · '
                'Ruhe-Ticks: ${laneC.quietTicks} · '
                'Tiles gescannt: ${laneC.tilesScanned} · '
                'Findings gesamt: ${laneC.findingsTotal}'
                '${laneC.lastScanAt != null ? ' · Letzter Scan: ${laneC.lastScanAt}' : ''}',
        style: const TextStyle(
          color: AuroraGlass.textSecondary,
          fontSize: 12.5,
          height: 1.4,
        ),
      ),
    );
  }

  static Color _kindColor(String kind) {
    return switch (kind) {
      'error' => AuroraGlass.danger,
      'dialog' => AuroraGlass.attention,
      'input' => const Color(0xFF38BDF8),
      'text' => AuroraGlass.textSecondary,
      _ => AuroraGlass.textMuted,
    };
  }

  Widget _findingRow(String kind, String location, String excerpt) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AuroraGlass.badge(kind.toUpperCase(), _kindColor(kind)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  location,
                  style: const TextStyle(
                    color: AuroraGlass.textMuted,
                    fontSize: 11.5,
                  ),
                ),
                Text(
                  excerpt.isEmpty ? '(kein Text)' : excerpt,
                  style: const TextStyle(
                    color: AuroraGlass.textPrimary,
                    fontSize: 12.5,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _lastScanCard() {
    final scan = _lastScan;
    return Container(
      width: double.infinity,
      decoration: AuroraGlass.cardDecoration(),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Letzter Scan',
            style: TextStyle(
              color: AuroraGlass.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          if (scan == null)
            const Text(
              'Noch kein Scan in dieser Sitzung.',
              style: TextStyle(
                color: AuroraGlass.textSecondary,
                fontSize: 12.5,
              ),
            )
          else ...[
            Text(
              'Scan #${scan.scanId} · ${scan.tilesChanged} von '
              '${scan.tilesTotal} Tiles geändert · '
              '${scan.findings.length} Findings'
              '${_lastScanAt != null ? ' · ${_time(_lastScanAt!)} Uhr' : ''}',
              style: const TextStyle(
                color: AuroraGlass.textSecondary,
                fontSize: 12.5,
              ),
            ),
            if (scan.findings.isNotEmpty) ...[
              const SizedBox(height: 10),
              for (final finding in scan.findings)
                _findingRow(
                  finding.kind,
                  'Tile ${finding.col}, ${finding.row}',
                  finding.textExcerpt,
                ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _searchCard() {
    return Container(
      width: double.infinity,
      decoration: AuroraGlass.cardDecoration(),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Im Scan-Index suchen',
            style: TextStyle(
              color: AuroraGlass.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchText,
                  style: const TextStyle(
                      color: AuroraGlass.textPrimary, fontSize: 13),
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: 'Suchbegriff',
                    labelStyle:
                        const TextStyle(color: AuroraGlass.textMuted),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide:
                          const BorderSide(color: AuroraGlass.hairline),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide:
                          const BorderSide(color: AuroraGlass.accent),
                    ),
                  ),
                  onSubmitted: (_) => _runSearch(),
                ),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: _searchBusy ? null : _runSearch,
                child: Text(
                  _searchBusy ? 'Sucht …' : 'Suchen',
                  style: const TextStyle(color: AuroraGlass.accent),
                ),
              ),
            ],
          ),
          if (_searchError != null) ...[
            const SizedBox(height: 8),
            Text(
              _searchError!,
              style:
                  const TextStyle(color: AuroraGlass.danger, fontSize: 12.5),
            ),
          ],
          if (_searched && _searchError == null) ...[
            const SizedBox(height: 10),
            if (_searchResults.isEmpty)
              const Text(
                'Keine Treffer im Index.',
                style: TextStyle(
                  color: AuroraGlass.textSecondary,
                  fontSize: 12.5,
                ),
              )
            else
              for (final result in _searchResults)
                _findingRow(
                  result.kind,
                  'Scan #${result.scanId} · ${result.ts} · '
                      'Tile ${result.col}, ${result.row}',
                  result.textExcerpt,
                ),
          ],
        ],
      ),
    );
  }

  Widget _honestyCard() {
    const lines = [
      'Alles läuft auf diesem Rechner — keine Cloud, keine Übertragung.',
      'Der Scanner liest Text per OCR und einfachen '
          'Schlüsselwort-Heuristiken. Er versteht keine Oberflächen; '
          'die Finding-Arten sind Schätzungen, keine Deutung.',
      'VLM ist deaktiviert (Entscheidung D5).',
      'Kamera-Entfernungen sind Bänder (nah/mittel/fern), keine Meter.',
      'Fenster-Werkzeuge brauchen das echte Windows-Backend; ohne '
          'es bleiben sie als nicht verfügbar markiert.',
      'Der Ressourcen-Wächter drosselt oder pausiert Lanes bei hoher '
          'Last, statt still zu scheitern — die Stufe steht oben.',
    ];
    return Container(
      width: double.infinity,
      decoration: AuroraGlass.cardDecoration(),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Was lokal läuft — und was nicht',
            style: TextStyle(
              color: AuroraGlass.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          for (final line in lines)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                '• $line',
                style: const TextStyle(
                  color: AuroraGlass.textSecondary,
                  fontSize: 12.5,
                  height: 1.4,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
