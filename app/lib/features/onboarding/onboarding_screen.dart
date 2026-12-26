import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/services/app_services.dart';
import '../../core/settings/app_settings.dart';

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  int _step = 0;
  static const int _totalSteps = 4;

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final settings = services.settingsController.value;
    final i18n = services.i18n;
    final t = context.tr;

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
              child: Row(
                children: [
                  Expanded(
                    child: LinearProgressIndicator(
                      value: (_step + 1) / _totalSteps,
                      minHeight: 6,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    t('onboarding.step', args: {
                      'current': '${_step + 1}',
                      'total': '$_totalSteps',
                    }),
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                ],
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: switch (_step) {
                  0 => _languageStep(context, services, settings, i18n),
                  1 => _themeStep(context, services, settings),
                  2 => _blindStep(context, services, settings),
                  _ => _finishStep(context),
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
              child: Row(
                children: [
                  if (_step > 0)
                    OutlinedButton.icon(
                      onPressed: () => setState(() => _step--),
                      icon: const Icon(Icons.arrow_back),
                      label: Text(t('onboarding.back')),
                    ),
                  const Spacer(),
                  FilledButton.icon(
                    onPressed: () async {
                      if (_step < _totalSteps - 1) {
                        setState(() => _step++);
                      } else {
                        await services.settingsController.completeOnboarding();
                      }
                    },
                    icon: Icon(_step == _totalSteps - 1 ? Icons.check : Icons.arrow_forward),
                    label: Text(
                      _step == _totalSteps - 1 ? t('onboarding.finish') : t('onboarding.next'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _languageStep(
    BuildContext context,
    AppServices services,
    AppSettings settings,
    LiveFlowI18n i18n,
  ) {
    final t = context.tr;
    final languages = [...i18n.languages]
      ..sort((a, b) => i18n.languageName(a).compareTo(i18n.languageName(b)));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.language, size: 44),
        const SizedBox(height: 12),
        Text(t('onboarding.welcome'), style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 6),
        Text(t('onboarding.subtitle'), style: Theme.of(context).textTheme.bodyLarge),
        const SizedBox(height: 20),
        Text(t('onboarding.choose_language'), style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final lang in languages)
              ChoiceChip(
                label: Text(i18n.languageName(lang)),
                selected: settings.lang == lang,
                onSelected: (_) => services.settingsController.setLanguage(lang),
              ),
          ],
        ),
      ],
    );
  }

  Widget _themeStep(BuildContext context, AppServices services, AppSettings settings) {
    final t = context.tr;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.palette_outlined, size: 44),
        const SizedBox(height: 12),
        Text(t('onboarding.choose_theme'), style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 20),
        Text(t('settings.theme'), style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final mode in ['light', 'dark', 'auto', 'high_contrast'])
              ChoiceChip(
                label: Text(t('settings.theme_$mode')),
                selected: settings.themeMode == mode,
                onSelected: (_) => services.settingsController.setTheme(mode),
              ),
          ],
        ),
        const SizedBox(height: 24),
        Text(t('settings.font_scale'), style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            for (final scale in ['normal', 'large', 'xl'])
              ChoiceChip(
                label: Text(t('settings.font_$scale')),
                selected: settings.fontScale == scale,
                onSelected: (_) => services.settingsController.setFontScale(scale),
              ),
          ],
        ),
      ],
    );
  }

  Widget _blindStep(BuildContext context, AppServices services, AppSettings settings) {
    final t = context.tr;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.accessibility_new, size: 44),
        const SizedBox(height: 12),
        Text(t('settings.accessibility'), style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 12),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(t('onboarding.blind_question')),
          subtitle: Text(t('settings.offline_note')),
          value: settings.blindMode,
          onChanged: (value) => services.settingsController.setBlindMode(value),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(t('settings.captions')),
          value: settings.captionsEnabled,
          onChanged: (value) => services.settingsController.setCaptions(value),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(t('settings.reading_ruler')),
          value: settings.readingRuler,
          onChanged: (value) => services.settingsController.setReadingRuler(value),
        ),
      ],
    );
  }

  Widget _finishStep(BuildContext context) {
    final t = context.tr;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.check_circle_outline, size: 44),
        const SizedBox(height: 12),
        Text(t('onboarding.done'), style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 12),
        Text(t('settings.offline_note'), style: Theme.of(context).textTheme.bodyLarge),
        const SizedBox(height: 12),
        Text(t('common.language_count'), style: Theme.of(context).textTheme.bodyMedium),
      ],
    );
  }
}
