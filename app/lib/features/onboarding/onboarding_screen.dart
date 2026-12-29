import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/i18n/language_coverage.dart';
import '../../core/services/app_services.dart';
import '../../core/settings/app_settings.dart';
import '../../core/update/language_pack_suggester.dart';
import '../common/coverage_badges.dart';
import '../common/widgets.dart';

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  int _step = 0;
  static const int _totalSteps = 5;

  /// Language-pack step state (step 3, design §3.3 of the language-pack
  /// architecture): the suggester's explained proposal, pre-checked.
  /// Nothing is downloaded without the explicit install button, and
  /// onboarding can always continue without installing.
  Map<String, List<LangSuggestion>>? _suggestions;
  Set<String> _packSelection = const {};
  bool _packsInstalling = false;
  bool _packsInstalled = false;
  String? _packsError;

  /// Per-language coverage for the language step's badges (Phase 1):
  /// what the selected language really carries on this device,
  /// derived from the content databases. Null until loaded — the
  /// panel appears only with real data, never with a guessed state.
  Map<String, LanguageCoverage>? _coverage;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadCoverage());
  }

  Future<void> _loadCoverage() async {
    final services = AppScope.of(context);
    final coverage = await services.languageCoverage();
    if (!mounted) return;
    setState(() => _coverage = coverage);
  }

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
                  3 => _packsStep(context, services),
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
                        if (_step == 3) _preparePackStep(services);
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
        // Coverage of the SELECTED language (Phase 1): the five
        // badges state openly what exists for it on this device —
        // filled where content is really there, muted where it is
        // not. Switching the chip above switches this panel with it.
        if (_coverage?[settings.lang] != null) ...[
          const SizedBox(height: 20),
          SectionCard(
            title:
                '${t('coverage.title')}: ${i18n.languageName(settings.lang)}',
            icon: Icons.fact_check_outlined,
            child: LanguageCoverageBadges(
              coverage: _coverage![settings.lang]!,
            ),
          ),
        ],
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

  /// Computes the suggester's proposal for the pack step (installed
  /// packs are excluded by the suggester itself).
  Future<void> _preparePackStep(AppServices services) async {
    if (_suggestions != null) return;
    final installed = await services.installedVersions();
    final suggestions = const LanguagePackSuggester().suggest(
      LangSuggestionInput(
        appLang: services.settings.lang,
        systemLang:
            services.settings.systemLang.isEmpty
                ? null
                : services.settings.systemLang,
        installedPackIds: installed.keys.toSet(),
        availablePacks: services.manifest.packs,
        freeStorageMb: services.deviceSpecs.freeStorageMb,
      ),
    );
    if (!mounted) return;
    setState(() {
      _suggestions = suggestions;
      _packSelection = {
        for (final list in suggestions.values)
          for (final s in list) s.pack.id,
      };
    });
  }

  Future<void> _installSelectedPacks(AppServices services) async {
    final t = context.tr;
    final selected = [
      for (final list in _suggestions!.values)
        for (final s in list)
          if (_packSelection.contains(s.pack.id)) s.pack,
    ];
    if (selected.isEmpty || _packsInstalling) return;
    setState(() {
      _packsInstalling = true;
      _packsError = null;
    });
    final result = await services.installPacks(selected);
    if (!mounted) return;
    setState(() {
      _packsInstalling = false;
      _packsInstalled = result.failures.isEmpty;
      _packsError = result.failures.isEmpty
          ? null
          : t('onboarding.packs_failed',
              args: {'count': '${result.failures.length}'});
    });
  }

  /// Step 4: the language-pack proposal (language-pack architecture
  /// §3.3). Pre-checked suggestions with a reason per pack; the user
  /// can trim the selection ("only my language") and installs ONLY via
  /// the explicit button — continuing without installing is always
  /// possible, and failures are shown, not hidden.
  Widget _packsStep(BuildContext context, AppServices services) {
    final t = context.tr;
    final theme = Theme.of(context);
    final suggestions = _suggestions;
    final allSuggestions = [
      for (final list in suggestions?.values ?? const <List<LangSuggestion>>[])
        ...list,
    ];
    final selectedPacks = [
      for (final s in allSuggestions)
        if (_packSelection.contains(s.pack.id)) s.pack,
    ];
    final totalBytes =
        selectedPacks.fold<int>(0, (sum, p) => sum + p.sizeBytes);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.language, size: 44),
        const SizedBox(height: 12),
        Text(t('onboarding.packs_title'), style: theme.textTheme.headlineSmall),
        const SizedBox(height: 6),
        Text(t('onboarding.packs_note'), style: theme.textTheme.bodyLarge),
        const SizedBox(height: 16),
        if (suggestions == null)
          const LinearProgressIndicator(minHeight: 2)
        else if (allSuggestions.isEmpty)
          Text(t('onboarding.packs_none'), style: theme.textTheme.bodyMedium)
        else ...[
          for (final entry in suggestions.entries) ...[
            Text(
              t('packs.area.${entry.key}'),
              style: theme.textTheme.titleSmall,
            ),
            for (final s in entry.value)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: _packSelection.contains(s.pack.id),
                onChanged: _packsInstalling || _packsInstalled
                    ? null
                    : (value) => setState(() {
                          final next = {..._packSelection};
                          if (value ?? false) {
                            next.add(s.pack.id);
                          } else {
                            next.remove(s.pack.id);
                          }
                          _packSelection = next;
                        }),
                title: Text(services.i18n.languageName(s.pack.lang!)),
                subtitle: Text(
                  '${t('packs.reason.${s.reason.key}')} · '
                  '${formatBytes(s.pack.sizeBytes)}',
                ),
              ),
          ],
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _packsInstalling || _packsInstalled
                    ? null
                    : () => setState(() {
                          _packSelection = {
                            for (final s in allSuggestions)
                              if (s.reason ==
                                  SuggestionReason.chosenLanguage)
                                s.pack.id,
                          };
                        }),
                icon: const Icon(Icons.person_outline),
                label: Text(t('onboarding.packs_only_mine')),
              ),
              FilledButton.icon(
                onPressed: selectedPacks.isEmpty ||
                        _packsInstalling ||
                        _packsInstalled
                    ? null
                    : () => _installSelectedPacks(services),
                icon: _packsInstalling
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.download),
                label: Text(
                  t('packs.install_selected',
                      args: {'count': '${selectedPacks.length}'}),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            t('onboarding.packs_total',
                args: {'size': formatBytes(totalBytes)}),
            style: theme.textTheme.bodySmall,
          ),
          if (_packsInstalled) ...[
            const SizedBox(height: 8),
            Text(
              t('onboarding.packs_done'),
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: theme.colorScheme.primary),
            ),
          ],
          if (_packsError != null) ...[
            const SizedBox(height: 8),
            Text(
              _packsError!,
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: theme.colorScheme.error),
            ),
          ],
        ],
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
