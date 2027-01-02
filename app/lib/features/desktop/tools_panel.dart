import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/daemon/daemon_client.dart';
import '../../core/daemon/daemon_event.dart';
import '../../core/daemon/daemon_supervisor.dart';
import 'desktop_theme.dart';
import 'speaker_avatar.dart';
import 'tool_confirmation_card.dart';

/// The Phase-3 tools panel in the new desktop design (Aurora Glass):
/// the daemon's tool registry with live availability, one-tap test
/// runs for the safe read-only tools, and the confirmation flow for
/// `window_focus` — invoke, card with countdown, approve/deny,
/// result. Confirmations the daemon announces on the event stream
/// (`confirmation.requested`, e.g. later from the assistant itself)
/// appear here as cards too.
///
/// Shown only where a [DaemonSupervisor] exists (Windows desktop);
/// on Android nothing of this exists. Labels are German scaffold
/// literals like VisionPanel's (i18n keys come in the language
/// phase).
class ToolsPanel extends StatefulWidget {
  const ToolsPanel({super.key, required this.supervisor});

  final DaemonSupervisor supervisor;

  @override
  State<ToolsPanel> createState() => _ToolsPanelState();
}

class _ToolsPanelState extends State<ToolsPanel> {
  List<ToolEntryInfo> _tools = const [];
  final List<ToolConfirmation> _pending = [];
  final List<String> _log = [];
  StreamSubscription<DaemonEvent>? _events;
  bool _loading = true;
  bool _deciding = false;
  String? _error;
  final TextEditingController _expression =
      TextEditingController(text: '2 + 3 * 4');

  DaemonClient? get _client => widget.supervisor.client;

  @override
  void initState() {
    super.initState();
    _events = widget.supervisor.events.listen(_onEvent);
    _reload();
  }

  @override
  void dispose() {
    _events?.cancel();
    _expression.dispose();
    super.dispose();
  }

  void _onEvent(DaemonEvent event) {
    if (event.domain != DaemonDomain.tools) return;
    if (event.type == 'confirmation.requested') {
      final confirmation = ToolConfirmation.fromJson(event.payload);
      if (!_pending.any((c) => c.id == confirmation.id)) {
        setState(() => _pending.add(confirmation));
      }
    } else if (event.type == 'confirmation.resolved') {
      setState(() =>
          _pending.removeWhere((c) => c.id == '${event.payload['id']}'));
    }
  }

  Future<void> _reload() async {
    final client = _client;
    if (client == null) {
      setState(() {
        _loading = false;
        _error = 'Daemon ist nicht verbunden.';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final tools = await client.listTools();
      if (!mounted) return;
      setState(() {
        _tools = tools;
        _loading = false;
      });
    } on DaemonException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error.message;
      });
    }
  }

  void _note(String line) {
    setState(() {
      _log.insert(0, line);
      if (_log.length > 6) _log.removeRange(6, _log.length);
    });
  }

  Future<void> _invoke(ToolEntryInfo tool) async {
    final client = _client;
    if (client == null) return;
    final params = <String, dynamic>{};
    if (tool.name == 'calculator') {
      params['expression'] = _expression.text.trim();
    }
    try {
      final result = await client.invokeTool(tool.name, params);
      if (!mounted) return;
      if (result.needsConfirmation && result.confirmation != null) {
        setState(() {
          _pending.removeWhere((c) => c.id == result.confirmation!.id);
          _pending.add(result.confirmation!);
        });
        _note('${tool.name}: wartet auf deine Bestätigung.');
      } else if (result.isOk) {
        _note('${tool.name}: ${_shortResult(result.result)}');
      } else {
        _note('${tool.name}: ${result.errorCode} — ${result.errorMessage}');
      }
    } on DaemonException catch (error) {
      if (!mounted) return;
      _note('${tool.name}: ${error.message}');
    }
  }

  String _shortResult(Object? result) {
    if (result == null) return 'ok';
    try {
      final text = const JsonEncoder().convert(result);
      return text.length > 160 ? '${text.substring(0, 160)}…' : text;
    } catch (_) {
      return '$result';
    }
  }

  Future<void> _decide(ToolConfirmation confirmation, bool approve) async {
    final client = _client;
    if (client == null || _deciding) return;
    setState(() => _deciding = true);
    try {
      final result =
          await client.decideConfirmation(confirmation.id, approve: approve);
      if (!mounted) return;
      setState(() {
        _pending.removeWhere((c) => c.id == confirmation.id);
        _deciding = false;
      });
      if (result.isOk) {
        _note('${confirmation.tool}: ausgeführt — '
            '${_shortResult(result.result)}');
      } else if (result.status == 'denied') {
        _note('${confirmation.tool}: abgelehnt, nichts ausgeführt.');
      } else {
        _note('${confirmation.tool}: ${result.errorCode} — '
            '${result.errorMessage}');
      }
    } on DaemonException catch (error) {
      if (!mounted) return;
      setState(() {
        _pending.removeWhere((c) => c.id == confirmation.id);
        _deciding = false;
      });
      _note(error.isConfirmationExpired
          ? '${confirmation.tool}: Bestätigung abgelaufen — '
              'nichts ausgeführt.'
          : '${confirmation.tool}: ${error.message}');
    }
  }

  String? _descriptionFor(String toolName) {
    for (final tool in _tools) {
      if (tool.name == toolName) return tool.description;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final speakerState =
        _pending.isNotEmpty ? SpeakerState.listening : SpeakerState.idle;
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
              SpeakerAvatar(state: speakerState, size: 44),
              const SizedBox(width: 12),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Desktop-Werkzeuge',
                      style: TextStyle(
                        color: AuroraGlass.textPrimary,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      'Was der Assistent auf diesem PC tun darf — '
                      'Nebeneffekte nur nach deiner Bestätigung.',
                      style: TextStyle(
                        color: AuroraGlass.textSecondary,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: _loading ? null : _reload,
                icon: const Icon(Icons.refresh,
                    color: AuroraGlass.textSecondary),
                tooltip: 'Aktualisieren',
              ),
            ],
          ),
          const SizedBox(height: 14),
          for (final confirmation in _pending) ...[
            ToolConfirmationCard(
              confirmation: confirmation,
              description: _descriptionFor(confirmation.tool),
              busy: _deciding,
              onApprove: () => _decide(confirmation, true),
              onDeny: () => _decide(confirmation, false),
              onExpired: () {
                if (!mounted) return;
                setState(() =>
                    _pending.removeWhere((c) => c.id == confirmation.id));
                _note('${confirmation.tool}: Bestätigung abgelaufen — '
                    'nichts ausgeführt.');
              },
            ),
            const SizedBox(height: 12),
          ],
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text('Werkzeuge werden geladen …',
                  style: TextStyle(color: AuroraGlass.textSecondary)),
            )
          else if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(_error!,
                  style: const TextStyle(color: AuroraGlass.danger)),
            )
          else
            for (final tool in _tools) ...[
              _toolRow(tool),
              const SizedBox(height: 8),
            ],
          if (_log.isNotEmpty) ...[
            const SizedBox(height: 6),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: AuroraGlass.cardDecoration(),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final line in _log)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 3),
                      child: Text(
                        line,
                        style: const TextStyle(
                          color: AuroraGlass.textSecondary,
                          fontSize: 12,
                          fontFamily: 'Consolas',
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _toolRow(ToolEntryInfo tool) {
    final canTest = tool.available &&
        !tool.isBlocked &&
        (tool.name == 'system_info' ||
            tool.name == 'window_list' ||
            tool.name == 'calculator' ||
            tool.name == 'window_focus');
    return Container(
      decoration: AuroraGlass.cardDecoration(),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  tool.name,
                  style: const TextStyle(
                    color: AuroraGlass.textPrimary,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              AuroraGlass.badge(
                AuroraGlass.riskLabel(tool.riskLevel),
                AuroraGlass.riskColor(tool.riskLevel),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            tool.description,
            style: const TextStyle(
              color: AuroraGlass.textSecondary,
              fontSize: 12.5,
              height: 1.35,
            ),
          ),
          if (!tool.available && tool.unavailableReason != null) ...[
            const SizedBox(height: 4),
            Text(
              'Nicht verfügbar: ${tool.unavailableReason}',
              style: const TextStyle(
                  color: AuroraGlass.textMuted, fontSize: 12),
            ),
          ],
          if (tool.name == 'calculator') ...[
            const SizedBox(height: 8),
            TextField(
              controller: _expression,
              style: const TextStyle(
                  color: AuroraGlass.textPrimary, fontSize: 13),
              decoration: InputDecoration(
                isDense: true,
                labelText: 'Ausdruck',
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
            ),
          ],
          if (canTest) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => _invoke(tool),
                child: Text(
                  tool.needsConfirmation ? 'Testen (fragt nach)' : 'Testen',
                  style: const TextStyle(color: AuroraGlass.accent),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
