import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/daemon/daemon_client.dart';
import 'desktop_theme.dart';
import 'speaker_avatar.dart';

/// The confirmation card of the desktop design: when the daemon's
/// policy gate holds a `side_effect_confirm` tool, this card is the
/// moment the user decides. It shows exactly what would run — the
/// tool and its full parameters — with a live 60-second countdown.
/// Running out of time is a denial (decision D3): the card locks
/// itself and reports [onExpired] so the panel can clear it.
///
/// Labels follow the scaffold convention of the desktop panels
/// (German literals for now; they become i18n keys in the language
/// phase, like VisionPanel's).
class ToolConfirmationCard extends StatefulWidget {
  const ToolConfirmationCard({
    super.key,
    required this.confirmation,
    required this.onApprove,
    required this.onDeny,
    this.onExpired,
    this.description,
    this.busy = false,
    this.nowOverride,
  });

  final ToolConfirmation confirmation;

  /// The tool's registry description, shown under the tool name.
  final String? description;

  final Future<void> Function() onApprove;
  final Future<void> Function() onDeny;
  final VoidCallback? onExpired;

  /// While a decision is being sent, both buttons lock.
  final bool busy;

  /// Test seam: replaces the wall clock for the countdown.
  final DateTime Function()? nowOverride;

  @override
  State<ToolConfirmationCard> createState() => _ToolConfirmationCardState();
}

class _ToolConfirmationCardState extends State<ToolConfirmationCard> {
  Timer? _ticker;
  bool _expiredNotified = false;

  DateTime get _now => widget.nowOverride?.call() ?? DateTime.now();

  Duration get _remaining => widget.confirmation.remainingAt(_now);

  Duration get _total => widget.confirmation.expiresAt
      .difference(widget.confirmation.createdAt);

  bool get _expired => _remaining <= Duration.zero;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (!mounted) return;
      if (_expired && !_expiredNotified) {
        _expiredNotified = true;
        widget.onExpired?.call();
      }
      setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  String get _paramsText {
    const encoder = JsonEncoder.withIndent('  ');
    try {
      return encoder.convert(widget.confirmation.params);
    } catch (_) {
      return '${widget.confirmation.params}';
    }
  }

  @override
  Widget build(BuildContext context) {
    final confirmation = widget.confirmation;
    final totalSeconds = _total.inMilliseconds / 1000.0;
    final remainingSeconds = _remaining.inMilliseconds / 1000.0;
    final fraction = totalSeconds <= 0
        ? 0.0
        : (remainingSeconds / totalSeconds).clamp(0.0, 1.0);
    final locked = widget.busy || _expired;

    return Container(
      decoration: AuroraGlass.cardDecoration(fill: AuroraGlass.surfaceRaised),
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              const SpeakerAvatar(state: SpeakerState.listening, size: 40),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Der Assistent möchte etwas ausführen',
                      style: TextStyle(
                        color: AuroraGlass.textSecondary,
                        fontSize: 12.5,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      confirmation.tool,
                      style: const TextStyle(
                        color: AuroraGlass.textPrimary,
                        fontSize: 19,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              AuroraGlass.badge(
                AuroraGlass.riskLabel(confirmation.riskLevel),
                AuroraGlass.riskColor(confirmation.riskLevel),
              ),
            ],
          ),
          if (widget.description != null) ...[
            const SizedBox(height: 10),
            Text(
              widget.description!,
              style: const TextStyle(
                color: AuroraGlass.textSecondary,
                fontSize: 13.5,
                height: 1.35,
              ),
            ),
          ],
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AuroraGlass.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AuroraGlass.hairline),
            ),
            child: Text(
              _paramsText,
              style: const TextStyle(
                color: AuroraGlass.textPrimary,
                fontFamily: 'Consolas',
                fontSize: 12.5,
                height: 1.45,
              ),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Icon(
                Icons.timer_outlined,
                size: 16,
                color: _expired
                    ? AuroraGlass.danger
                    : AuroraGlass.attention,
              ),
              const SizedBox(width: 6),
              Text(
                _expired
                    ? 'Zeit abgelaufen — nichts wurde ausgeführt.'
                    : 'Noch ${remainingSeconds.ceil()} Sekunden — '
                        'ohne Entscheidung passiert nichts.',
                style: TextStyle(
                  color: _expired
                      ? AuroraGlass.danger
                      : AuroraGlass.textSecondary,
                  fontSize: 12.5,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: fraction,
              minHeight: 5,
              backgroundColor: AuroraGlass.surface,
              color: _expired ? AuroraGlass.danger : AuroraGlass.attention,
            ),
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              OutlinedButton(
                onPressed: locked ? null : () => widget.onDeny(),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AuroraGlass.textPrimary,
                  side: const BorderSide(color: AuroraGlass.hairline),
                  padding: const EdgeInsets.symmetric(
                      horizontal: 18, vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: const Text('Abbrechen'),
              ),
              const SizedBox(width: 10),
              FilledButton(
                onPressed: locked ? null : () => widget.onApprove(),
                style: FilledButton.styleFrom(
                  backgroundColor: AuroraGlass.attention,
                  foregroundColor: const Color(0xFF1A1206),
                  padding: const EdgeInsets.symmetric(
                      horizontal: 18, vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: const Text('Ausführen'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
