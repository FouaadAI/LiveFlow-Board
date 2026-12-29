import 'package:flutter/material.dart';

import '../../core/i18n/i18n.dart';
import '../../core/i18n/language_coverage.dart';

/// The five per-language coverage badges (UI / Quran / Adhkar / Kids /
/// Recipes) shown in the language pickers (settings + onboarding,
/// Phase 1). Every badge is always rendered: a covered area is filled
/// and emphasized, a missing one stays a muted outline — the picker
/// shows what a language really carries on this device instead of
/// only listing the highlights.
class LanguageCoverageBadges extends StatelessWidget {
  const LanguageCoverageBadges({super.key, required this.coverage});

  final LanguageCoverage coverage;

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    final theme = Theme.of(context);
    final entries = <(String, bool)>[
      (t('coverage.ui'), coverage.ui),
      (t('coverage.quran'), coverage.quran),
      (t('coverage.adhkar'), coverage.adhkar),
      (t('coverage.kids'), coverage.kids),
      (t('coverage.recipes'), coverage.recipes),
    ];
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [
        for (final (label, present) in entries)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: present
                  ? theme.colorScheme.primaryContainer
                  : Colors.transparent,
              border: Border.all(
                color: present
                    ? theme.colorScheme.primary.withValues(alpha: 0.45)
                    : theme.colorScheme.outlineVariant,
              ),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              label,
              style: theme.textTheme.labelSmall?.copyWith(
                color: present
                    ? theme.colorScheme.onPrimaryContainer
                    : theme.colorScheme.onSurfaceVariant
                        .withValues(alpha: 0.7),
                fontWeight: present ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ),
      ],
    );
  }
}
