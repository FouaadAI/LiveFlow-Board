import 'package:flutter/material.dart';

import '../../core/settings/app_settings.dart';

String formatMb(double mb) {
  if (mb >= 1024) return '${(mb / 1024).toStringAsFixed(1)} GB';
  return '${mb.round()} MB';
}

String formatBytes(int bytes) {
  if (bytes >= 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '$bytes B';
}

void showAppSnack(BuildContext context, String message) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

class SectionCard extends StatelessWidget {
  const SectionCard({
    super.key,
    this.title,
    this.subtitle,
    this.icon,
    this.trailing,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.highlighted = false,
  });

  final String? title;
  final String? subtitle;
  final IconData? icon;
  final Widget? trailing;
  final Widget child;
  final EdgeInsetsGeometry padding;

  /// Whole-card emphasis (primary border + tinted surface). Used e.g. for
  /// the ayah that is currently being recited in the Mushaf, so the active
  /// card stands out as one block instead of a thin overlay line.
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      color: highlighted
          ? theme.colorScheme.primaryContainer.withValues(alpha: 0.35)
          : null,
      shape: highlighted
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: theme.colorScheme.primary, width: 1.5),
            )
          : null,
      child: Padding(
        padding: padding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (title != null || trailing != null)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (icon != null) ...[
                    Icon(icon, color: theme.colorScheme.primary),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (title != null)
                          Text(title!, style: theme.textTheme.titleMedium),
                        if (subtitle != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              subtitle!,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  ?trailing,
                ],
              ),
            if (title != null || trailing != null) const SizedBox(height: 12),
            child,
          ],
        ),
      ),
    );
  }
}

class StatusPill extends StatelessWidget {
  const StatusPill({super.key, required this.label, required this.color, this.icon});

  final String label;
  final Color color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w700,
                ),
          ),
        ],
      ),
    );
  }
}

class EmptyHint extends StatelessWidget {
  const EmptyHint({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String? message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(title, style: theme.textTheme.titleMedium, textAlign: TextAlign.center),
            if (message != null) ...[
              const SizedBox(height: 6),
              Text(
                message!,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
            ],
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 16),
              FilledButton(onPressed: onAction, child: Text(actionLabel!)),
            ],
          ],
        ),
      ),
    );
  }
}

/// Reading ruler overlay for accessibility (dyslexia-friendly reading
/// aid), following the Python core's reading_ruler spec: the band is
/// centered on a position the user sets in 5-% steps (0–100 %), and the
/// surroundings above and below the band are dimmed so only the focused
/// lines stay at full brightness. In low-stimulus mode the band renders
/// in a neutral grey instead of the theme's primary color.
///
/// The overlay only renders when the user switched the ruler on, and
/// screens pause it while audio plays (the playing content guides the
/// eye instead). It never intercepts touches ([IgnorePointer]).
class ReadingRulerOverlay extends StatelessWidget {
  const ReadingRulerOverlay({
    super.key,
    required this.enabled,
    required this.child,
    this.positionPercent = 40,
    this.dim = true,
    this.neutral = false,
  });

  /// Builds the overlay from the persisted ruler settings; [active] is
  /// the screen's own condition (e.g. "not while playback runs"), the
  /// ruler switch itself comes from the settings.
  ReadingRulerOverlay.fromSettings({
    super.key,
    required AppSettings settings,
    required bool active,
    required this.child,
  })  : enabled = settings.readingRuler && active,
        positionPercent = settings.readingRulerPosition,
        dim = settings.readingRulerDim,
        neutral = settings.lowStimulusMode;

  final bool enabled;
  final Widget child;

  /// Band center in percent of the available height (0–100, 5-% grid).
  final int positionPercent;

  /// Dim the surroundings above/below the band.
  final bool dim;

  /// Neutral (grey) band instead of the primary color — low-stimulus.
  final bool neutral;

  /// Height of the focused band in logical pixels.
  static const double bandHeight = 44;

  /// Opacity of the dim layer over the surroundings.
  static const double dimAlpha = 0.45;

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    final scheme = Theme.of(context).colorScheme;
    final color = neutral ? scheme.onSurfaceVariant : scheme.primary;
    return Stack(
      children: [
        child,
        Positioned.fill(
          child: IgnorePointer(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final height = constraints.maxHeight;
                final center = height * (positionPercent / 100);
                final top =
                    (center - bandHeight / 2).clamp(0.0, height - bandHeight);
                return Stack(
                  children: [
                    if (dim && top > 0)
                      Positioned(
                        left: 0,
                        right: 0,
                        top: 0,
                        height: top,
                        child: const DecoratedBox(
                          decoration: BoxDecoration(
                            color: Color.fromRGBO(0, 0, 0, dimAlpha),
                          ),
                        ),
                      ),
                    if (dim && top + bandHeight < height)
                      Positioned(
                        left: 0,
                        right: 0,
                        top: top + bandHeight,
                        bottom: 0,
                        child: const DecoratedBox(
                          decoration: BoxDecoration(
                            color: Color.fromRGBO(0, 0, 0, dimAlpha),
                          ),
                        ),
                      ),
                    Positioned(
                      left: 0,
                      right: 0,
                      top: top,
                      height: bandHeight,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: color.withValues(alpha: 0.10),
                          border: Border.symmetric(
                            horizontal: BorderSide(
                                color: color.withValues(alpha: 0.55),
                                width: 1.5),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

class InfoRow extends StatelessWidget {
  const InfoRow({super.key, required this.label, required this.value, this.icon});

  final String label;
  final String value;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 18, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Text(
              label,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              value,
              style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
              textAlign: TextAlign.end,
            ),
          ),
        ],
      ),
    );
  }
}
