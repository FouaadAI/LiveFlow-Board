import 'dart:async';

import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/i18n/number_format.dart';

/// Live status of the voice timers (scheduler change-set): the running
/// countdown and/or sleep timer with remaining time and a stop button.
/// Shown on the home screen and in the voice sheet; renders nothing
/// when no timer is active. Ticks once per second while visible.
class TimerStatus extends StatefulWidget {
  const TimerStatus({super.key});

  @override
  State<TimerStatus> createState() => _TimerStatusState();
}

class _TimerStatusState extends State<TimerStatus> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  /// Remaining time via the stage-0 number format (localized digits)
  /// instead of hand-rolled Latin-only padding (final screen audit).
  static String _remaining(Duration d, String lang) =>
      formatTimerForLang(d, lang);

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final timers = services.timers;
    final t = context.tr;
    return ListenableBuilder(
      listenable: timers,
      builder: (context, _) {
        final rows = <Widget>[];
        if (timers.countdownActive) {
          rows.add(_TimerRow(
            icon: Icons.timer_outlined,
            label: t('timer.countdown'),
            remaining: _remaining(
              timers.countdownRemaining ?? Duration.zero,
              services.settings.lang,
            ),
            stopTooltip: t('common.stop'),
            onStop: () => timers.cancelCountdown(),
          ));
        }
        if (timers.sleepActive) {
          rows.add(_TimerRow(
            icon: Icons.bedtime_outlined,
            label: t('timer.sleep'),
            remaining: _remaining(
              timers.sleepRemaining ?? Duration.zero,
              services.settings.lang,
            ),
            stopTooltip: t('common.stop'),
            onStop: () => timers.cancelSleepTimer(),
          ));
        }
        if (rows.isEmpty) return const SizedBox.shrink();
        return Card(
          margin: const EdgeInsets.only(bottom: 12),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Column(mainAxisSize: MainAxisSize.min, children: rows),
          ),
        );
      },
    );
  }
}

class _TimerRow extends StatelessWidget {
  const _TimerRow({
    required this.icon,
    required this.label,
    required this.remaining,
    required this.stopTooltip,
    required this.onStop,
  });

  final IconData icon;
  final String label;
  final String remaining;
  final String stopTooltip;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Icon(icon, size: 20, color: theme.colorScheme.primary),
        const SizedBox(width: 10),
        Expanded(child: Text(label, style: theme.textTheme.bodyLarge)),
        Text(
          remaining,
          style: theme.textTheme.bodyLarge?.copyWith(
            fontWeight: FontWeight.w600,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        IconButton(
          tooltip: stopTooltip,
          onPressed: onStop,
          icon: const Icon(Icons.stop_circle_outlined),
        ),
      ],
    );
  }
}
