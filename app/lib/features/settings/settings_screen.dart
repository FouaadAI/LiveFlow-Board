import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/runtime/voice_pipeline.dart'
    show TtsEngine, TtsEngineReporter, TtsSpeechRate;
import '../common/widgets.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final TextEditingController _manifestController = TextEditingController();
  final TextEditingController _tokenController = TextEditingController();
  final TextEditingController _audioBaseController = TextEditingController();
  final TextEditingController _audioHashController = TextEditingController();
  bool _initialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    _initialized = true;
    final settings = AppScope.of(context).settings;
    _manifestController.text = settings.manifestUrl;
    _tokenController.text = settings.githubToken;
    _audioBaseController.text = settings.quranAudioBaseUrl;
    _audioHashController.text = settings.quranAudioHashManifestUrl;
  }

  @override
  void dispose() {
    _manifestController.dispose();
    _tokenController.dispose();
    _audioBaseController.dispose();
    _audioHashController.dispose();
    super.dispose();
  }

  Future<void> _pickLanguage() async {
    final services = AppScope.of(context);
    final i18n = services.i18n;
    final languages = [...i18n.languages]
      ..sort((a, b) => i18n.languageName(a).compareTo(i18n.languageName(b)));
    final selected = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('settings.language')),
        content: SizedBox(
          width: double.maxFinite,
          height: 420,
          child: ListView.builder(
            itemCount: languages.length,
            itemBuilder: (context, index) {
              final lang = languages[index];
              return ListTile(
                dense: true,
                title: Text(i18n.languageName(lang)),
                subtitle: Text(lang),
                trailing: services.settings.lang == lang ? const Icon(Icons.check) : null,
                onTap: () => Navigator.of(context).pop(lang),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(context.tr('common.cancel')),
          ),
        ],
      ),
    );
    if (selected != null) {
      await services.settingsController.setLanguage(selected);
      await services.syncVoiceSettings();
    }
  }

  Future<void> _saveNetwork() async {
    final services = AppScope.of(context);
    final t = context.tr;
    await services.settingsController.update(
      services.settings.copyWith(
        manifestUrl: _manifestController.text.trim(),
      ),
    );
    await services.setGithubToken(_tokenController.text.trim());
    if (!mounted) return;
    showAppSnack(context, t('settings.saved'));
  }

  Future<void> _saveAudio() async {
    final services = AppScope.of(context);
    final t = context.tr;
    await services.settingsController.update(
      services.settings.copyWith(
        quranAudioBaseUrl: _audioBaseController.text.trim(),
        quranAudioHashManifestUrl: _audioHashController.text.trim(),
      ),
    );
    if (!mounted) return;
    showAppSnack(context, t('settings.saved'));
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final settings = services.settings;
    final t = context.tr;
    final i18n = services.i18n;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        Text(t('settings.title'), style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 12),
        SectionCard(
          title: t('settings.language'),
          icon: Icons.language,
          trailing: TextButton(
            onPressed: _pickLanguage,
            child: Text(i18n.languageName(settings.lang)),
          ),
          child: Text(
            '${i18n.languageName(settings.lang)} (${settings.lang}) · ${i18n.isRtl(settings.lang) ? t('common.rtl') : t('common.ltr')}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
        SectionCard(
          title: t('settings.theme'),
          icon: Icons.palette_outlined,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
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
              const SizedBox(height: 16),
              Text(t('settings.font_scale'), style: Theme.of(context).textTheme.titleSmall),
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
          ),
        ),
        SectionCard(
          title: t('settings.accessibility'),
          icon: Icons.accessibility_new,
          child: Column(
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(t('settings.blind_mode')),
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
              const Divider(height: 8),
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        t('settings.speech_rate'),
                        style: Theme.of(context).textTheme.bodyLarge,
                      ),
                    ),
                    Text(
                      '${(settings.speechRateFactor * 100).round()}%',
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ],
                ),
              ),
              Slider(
                value: settings.speechRateFactor,
                min: TtsSpeechRate.minFactor,
                max: TtsSpeechRate.maxFactor,
                divisions: 10,
                onChanged: (value) async {
                  await services.settingsController.setSpeechRateFactor(value);
                  await services.syncVoiceSettings();
                },
              ),
              // Which voice actually spoke last (offline Piper voice
              // from the pack vs. device voice) — shown only when the
              // shared TTS service reports it and something was spoken.
              if (services.tts is TtsEngineReporter)
                StreamBuilder<TtsEngine>(
                  stream:
                      (services.tts as TtsEngineReporter).spokenEngines,
                  initialData:
                      (services.tts as TtsEngineReporter).lastSpokenEngine,
                  builder: (context, snapshot) {
                    final engine = snapshot.data;
                    if (engine == null) return const SizedBox.shrink();
                    return Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        t(engine == TtsEngine.piper
                            ? 'settings.tts_engine_piper'
                            : 'settings.tts_engine_device'),
                        style:
                            Theme.of(context).textTheme.bodySmall?.copyWith(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                                ),
                      ),
                    );
                  },
                ),
            ],
          ),
        ),
        SectionCard(
          title: t('settings.privacy'),
          icon: Icons.privacy_tip_outlined,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(t('settings.cloud_fallback')),
                subtitle: Text(t('models.cloud_fallback')),
                value: settings.cloudFallbackOptIn,
                onChanged: (value) async {
                  await services.settingsController.setCloudFallback(value);
                  await services.syncVoiceSettings();
                },
              ),
              const SizedBox(height: 8),
              Text(t('settings.offline_note'), style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
        SectionCard(
          title: t('updates.manifest_url'),
          icon: Icons.link,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _manifestController,
                decoration: InputDecoration(labelText: t('updates.manifest_url')),
                keyboardType: TextInputType.url,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _tokenController,
                decoration: InputDecoration(labelText: t('settings.github_token')),
                obscureText: true,
              ),
              const SizedBox(height: 8),
              Text(
                services.tokenStoredSecurely
                    ? t('settings.token_stored_secure')
                    : t('settings.offline_note'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _saveNetwork,
                icon: const Icon(Icons.save_outlined),
                label: Text(t('settings.save')),
              ),
            ],
          ),
        ),
        SectionCard(
          title: t('settings.quran_audio'),
          icon: Icons.headphones_outlined,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _audioBaseController,
                decoration: InputDecoration(
                  labelText: t('settings.quran_audio_base_url'),
                ),
                keyboardType: TextInputType.url,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _audioHashController,
                decoration: InputDecoration(
                  labelText: t('settings.quran_audio_hash_url'),
                ),
                keyboardType: TextInputType.url,
              ),
              const SizedBox(height: 8),
              Text(
                t('settings.quran_audio_hint'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _saveAudio,
                icon: const Icon(Icons.save_outlined),
                label: Text(t('settings.save')),
              ),
            ],
          ),
        ),
        SectionCard(
          title: t('settings.about'),
          icon: Icons.info_outline,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              InfoRow(label: t('common.version'), value: '1.0.0+1'),
              InfoRow(label: t('common.language_count'), value: '${i18n.languages.length}'),
              InfoRow(label: t('common.model'), value: '${services.registry.models.length}'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => services.settingsController
                        .update(services.settings.copyWith(onboardingDone: false)),
                    icon: const Icon(Icons.replay),
                    label: Text(t('settings.onboarding')),
                  ),
                  OutlinedButton.icon(
                    onPressed: () async {
                      await services.settingsController.reset();
                      await services.setGithubToken('');
                      await services.syncVoiceSettings();
                      if (!context.mounted) return;
                      _manifestController.text = services.settings.manifestUrl;
                      _tokenController.text = services.settings.githubToken;
                      _audioBaseController.text =
                          services.settings.quranAudioBaseUrl;
                      _audioHashController.text =
                          services.settings.quranAudioHashManifestUrl;
                      showAppSnack(context, t('settings.saved'));
                    },
                    icon: const Icon(Icons.restart_alt),
                    label: Text(t('settings.reset')),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}
