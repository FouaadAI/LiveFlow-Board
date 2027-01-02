import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/i18n/number_format.dart';
import '../../core/runtime/piper_tts.dart'
    show piperPinnedToDevice, piperVoiceDirFor, ttsEngineOverrideFor;
import '../../core/runtime/voice_pipeline.dart'
    show TtsEngine, TtsEngineReporter, TtsSpeechRate;
import '../../core/services/accessibility.dart';
import '../../core/settings/app_settings.dart';
import '../../core/services/app_services.dart';
import '../../core/services/user_backup.dart';
import '../common/coverage_badges.dart';
import '../common/widgets.dart';
import '../desktop/scanner_panel.dart';
import '../desktop/tools_panel.dart';
import '../desktop/vision_panel.dart';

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
    // Coverage badges (Phase 1): what each language really carries on
    // this device, derived from the content databases — loaded before
    // the dialog opens so the rows never flash a guessed state.
    final coverage = await services.languageCoverage();
    if (!mounted) return;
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
              final langCoverage = coverage[lang];
              return ListTile(
                dense: true,
                title: Text(i18n.languageName(lang)),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(lang),
                    if (langCoverage != null) ...[
                      const SizedBox(height: 4),
                      LanguageCoverageBadges(coverage: langCoverage),
                    ],
                  ],
                ),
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

  /// Opens the per-language voice-engine list (Phase 1): every
  /// language shows its real state — a choice where an offline voice
  /// exists, an honest "device voice only" where the pack carries
  /// none (hr/ms), and the pinned note where the phonemizer dictionary
  /// is not bundled (ja/zh).
  Future<void> _pickVoiceEngines() async {
    final services = AppScope.of(context);
    await showDialog<void>(
      context: context,
      builder: (context) => _VoiceEnginesDialog(services: services),
    );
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

  /// Blind-first toggle: the mode confirms ITSELF by voice — turning
  /// it on speaks the confirmation in the now-active mode; turning it
  /// off speaks first (while the mode is still on) and then flips.
  Future<void> _setBlindMode(bool value) async {
    final services = AppScope.of(context);
    final t = context.tr;
    if (value) {
      await services.settingsController.setBlindMode(true);
      await services.announceBlind(t('a11y.blind_on'), force: true);
    } else {
      await services.announceBlind(t('a11y.blind_off'), force: true);
      await services.settingsController.setBlindMode(false);
    }
  }

  /// Captions toggle: enabling shows the caption bar once with its
  /// own label, so the effect is visible before anything is spoken.
  Future<void> _setCaptions(bool value) async {
    final services = AppScope.of(context);
    final label = context.tr('settings.captions');
    await services.settingsController.setCaptions(value);
    if (value) {
      services.captions.show(label, source: CaptionSource.speech);
      Future<void>.delayed(const Duration(seconds: 3), () {
        services.captions.clearSpeech(label);
      });
    }
  }

  // --- User-data backup (change-set 8) --------------------------------

  Future<void> _exportBackup() async {
    final services = AppScope.of(context);
    final t = context.tr;
    try {
      final bytes = await services.exportUserBackup();
      final now = DateTime.now();
      String two(int v) => v.toString().padLeft(2, '0');
      final name =
          'liveflow-backup-${now.year}${two(now.month)}${two(now.day)}.zip';
      final path = await FilePicker.platform.saveFile(
        dialogTitle: t('backup.title'),
        fileName: name,
        bytes: bytes,
      );
      if (!mounted) return;
      if (path != null) showAppSnack(context, t('backup.export_done'));
    } catch (_) {
      if (mounted) showAppSnack(context, t('backup.failed'));
    }
  }

  Future<void> _importBackup() async {
    final services = AppScope.of(context);
    final t = context.tr;
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['zip'],
      withData: true,
    );
    if (!mounted) return;
    final file = picked?.files.singleOrNull;
    if (file == null) return;
    Uint8List? bytes = file.bytes;
    if (bytes == null && file.path != null) {
      try {
        bytes = await File(file.path!).readAsBytes();
      } catch (_) {
        bytes = null;
      }
    }
    if (!mounted) return;
    if (bytes == null) {
      showAppSnack(context, t('backup.invalid_file'));
      return;
    }
    final BackupInspection inspection;
    try {
      inspection = services.inspectUserBackup(bytes);
    } on BackupException catch (error) {
      if (!mounted) return;
      showAppSnack(
        context,
        t(switch (error.error) {
          BackupError.unsupportedVersion => 'backup.unsupported_version',
          BackupError.checksumMismatch ||
          BackupError.missingTableData =>
            'backup.checksum_failed',
          _ => 'backup.invalid_file',
        }),
      );
      return;
    }
    if (!mounted) return;
    final mode = await _chooseImportMode(inspection);
    if (mode == null || !mounted) return;
    if (mode == BackupImportMode.replace) {
      // Replace deletes the current data first: a second, explicit
      // confirmation stands between the choice and the deed.
      final confirmed = await _confirmReplace();
      if (confirmed != true || !mounted) return;
    }
    try {
      final report = await services.importUserBackup(bytes, mode);
      if (!mounted) return;
      showAppSnack(
        context,
        mode == BackupImportMode.replace
            ? t('backup.import_replaced',
                args: {'rows': '${report.insertedRows}'})
            : t('backup.import_merged', args: {
                'added': '${report.insertedRows}',
                'skipped': '${report.skippedRows}',
              }),
      );
    } catch (_) {
      if (mounted) showAppSnack(context, t('backup.failed'));
    }
  }

  Future<BackupImportMode?> _chooseImportMode(
    BackupInspection inspection,
  ) {
    final t = context.tr;
    final created = inspection.createdAt?.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    final dateText = created == null
        ? '—'
        : '${two(created.day)}.${two(created.month)}.${created.year} '
            '${two(created.hour)}:${two(created.minute)}';
    return showDialog<BackupImportMode>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t('backup.import_title')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(t('backup.import_info', args: {
              'date': dateText,
              'tables': '${inspection.tableCount}',
              'rows': '${inspection.totalRows}',
            })),
            const SizedBox(height: 12),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.merge_type_outlined),
              title: Text(t('backup.merge')),
              subtitle: Text(t('backup.merge_hint')),
              onTap: () =>
                  Navigator.of(context).pop(BackupImportMode.merge),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.restart_alt),
              title: Text(t('backup.replace')),
              subtitle: Text(t('backup.replace_hint')),
              onTap: () =>
                  Navigator.of(context).pop(BackupImportMode.replace),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(t('common.cancel')),
          ),
        ],
      ),
    );
  }

  Future<bool?> _confirmReplace() {
    final t = context.tr;
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t('backup.replace_confirm_title')),
        content: Text(t('backup.replace_confirm_body')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(t('common.cancel')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(t('backup.replace_confirm_action')),
          ),
        ],
      ),
    );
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
        // Windows only (desktop expansion Phase 2): the vision lanes
        // panel. Android has no daemon supervisor, so nothing is shown.
        if (services.daemonSupervisor != null) ...[
          VisionPanel(supervisor: services.daemonSupervisor!),
          const SizedBox(height: 12),
          // Phase 3: the tool registry + confirmation flow, in the
          // new Aurora Glass desktop design (Fouaad's directive
          // 2027-01-02 — the desktop design is its own language,
          // not a port of the mobile look).
          ToolsPanel(supervisor: services.daemonSupervisor!),
          const SizedBox(height: 12),
          // Phase 4: Lane C background screen scanner + resource
          // guard, same Aurora Glass desktop design.
          ScannerPanel(supervisor: services.daemonSupervisor!),
          const SizedBox(height: 12),
        ],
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
                onChanged: _setBlindMode,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(t('settings.captions')),
                value: settings.captionsEnabled,
                onChanged: _setCaptions,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(t('settings.senior_mode')),
                value: settings.seniorMode,
                onChanged: (value) =>
                    services.settingsController.setSeniorMode(value),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(t('settings.reading_ruler')),
                value: settings.readingRuler,
                onChanged: (value) => services.settingsController.setReadingRuler(value),
              ),
              if (settings.readingRuler) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          t('settings.reading_ruler_position'),
                          style: Theme.of(context).textTheme.bodyLarge,
                        ),
                      ),
                      Text(
                        '${formatIntForLang(settings.readingRulerPosition, context.lang)} %',
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    ],
                  ),
                ),
                Slider(
                  value: settings.readingRulerPosition.toDouble(),
                  min: 0,
                  max: 100,
                  divisions: 20,
                  onChanged: (value) => services.settingsController
                      .setReadingRulerPosition(value.round()),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(t('settings.reading_ruler_dim')),
                  value: settings.readingRulerDim,
                  onChanged: (value) =>
                      services.settingsController.setReadingRulerDim(value),
                ),
              ],
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(t('settings.low_stimulus')),
                subtitle: Text(t('settings.low_stimulus_note')),
                value: settings.lowStimulusMode,
                onChanged: (value) async {
                  await services.settingsController.setLowStimulusMode(value);
                  await services.syncVoiceSettings();
                },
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
          title: t('settings.voice_engines'),
          icon: Icons.record_voice_over_outlined,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                t('settings.voice_fallback_note'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _pickVoiceEngines,
                icon: const Icon(Icons.tune),
                label: Text(t('settings.voice_engines')),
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
              DropdownButtonFormField<int>(
                initialValue: settings.audioCacheLimitMb,
                decoration: InputDecoration(
                  labelText: t('settings.quran_audio_cache_limit'),
                ),
                items: [
                  for (final mb in AppSettings.audioCacheLimitOptionsMb)
                    DropdownMenuItem(
                      value: mb,
                      child: Text(
                        mb == 0
                            ? t('settings.cache_unlimited')
                            : '$mb MB',
                      ),
                    ),
                ],
                onChanged: (value) {
                  if (value == null) return;
                  unawaited(
                    services.settingsController.setAudioCacheLimitMb(value),
                  );
                },
              ),
              const SizedBox(height: 8),
              Text(
                t('settings.quran_audio_cache_hint'),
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
          title: t('backup.title'),
          icon: Icons.save_alt_outlined,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                t('backup.about'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: _exportBackup,
                    icon: const Icon(Icons.upload_file_outlined),
                    label: Text(t('backup.export')),
                  ),
                  OutlinedButton.icon(
                    onPressed: _importBackup,
                    icon: const Icon(Icons.file_download_outlined),
                    label: Text(t('backup.import')),
                  ),
                ],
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

/// The per-language voice-engine list (Phase 1). One row per app
/// language, each showing the language's REAL state:
///
/// - a stored/default engine choice where the voice pack carries an
///   offline voice — tapping opens the two-option choice;
/// - "device voice only" where the pack carries NO voice (hr/ms) —
///   no choice is offered, because there is nothing to choose;
/// - the pinned note where the voice exists but its phonemizer
///   dictionary is not bundled (ja/zh) — speech is pinned to the
///   device voice before the gate, and the row says why.
///
/// The list rebuilds from the settings controller, so a choice made
/// in the sub-dialog is visible as soon as it is stored.
class _VoiceEnginesDialog extends StatefulWidget {
  const _VoiceEnginesDialog({required this.services});

  final AppServices services;

  @override
  State<_VoiceEnginesDialog> createState() => _VoiceEnginesDialogState();
}

class _VoiceEnginesDialogState extends State<_VoiceEnginesDialog> {
  @override
  void initState() {
    super.initState();
    widget.services.settingsController.addListener(_onSettingsChanged);
  }

  @override
  void dispose() {
    widget.services.settingsController.removeListener(_onSettingsChanged);
    super.dispose();
  }

  void _onSettingsChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _choose(String lang) async {
    final services = widget.services;
    final t = context.tr;
    final current = ttsEngineOverrideFor(
          lang,
          services.settings.ttsEngineOverrides,
        ) ??
        TtsEngine.piper;
    final chosen = await showDialog<TtsEngine>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(services.i18n.languageName(lang)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final engine in TtsEngine.values)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  engine == current
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                ),
                title: Text(
                  t(engine == TtsEngine.piper
                      ? 'settings.voice_engine_piper'
                      : 'settings.voice_engine_device'),
                ),
                onTap: () => Navigator.of(context).pop(engine),
              ),
            const SizedBox(height: 8),
            Text(
              t('settings.voice_fallback_note'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(t('common.cancel')),
          ),
        ],
      ),
    );
    if (chosen != null) {
      await services.settingsController
          .setTtsEngineOverride(lang, chosen.name);
    }
  }

  @override
  Widget build(BuildContext context) {
    final services = widget.services;
    final i18n = services.i18n;
    final t = context.tr;
    final languages = [...i18n.languages]
      ..sort((a, b) => i18n.languageName(a).compareTo(i18n.languageName(b)));
    return AlertDialog(
      title: Text(t('settings.voice_engines')),
      content: SizedBox(
        width: double.maxFinite,
        height: 420,
        child: ListView.builder(
          itemCount: languages.length,
          itemBuilder: (context, index) {
            final lang = languages[index];
            final pinned = piperPinnedToDevice(lang);
            final hasVoice = piperVoiceDirFor(lang) != null;
            final String subtitle;
            final bool choosable;
            if (pinned) {
              subtitle = t('settings.voice_pinned');
              choosable = false;
            } else if (!hasVoice) {
              subtitle = t('settings.voice_no_offline');
              choosable = false;
            } else {
              final choice = ttsEngineOverrideFor(
                    lang,
                    services.settings.ttsEngineOverrides,
                  ) ??
                  TtsEngine.piper;
              subtitle = t(choice == TtsEngine.piper
                  ? 'settings.voice_engine_piper'
                  : 'settings.voice_engine_device');
              choosable = true;
            }
            return ListTile(
              dense: true,
              title: Text(i18n.languageName(lang)),
              subtitle: Text(subtitle),
              trailing: Icon(
                choosable ? Icons.edit_outlined : Icons.phone_android,
                size: 18,
              ),
              onTap: choosable ? () => _choose(lang) : null,
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(t('common.done')),
        ),
      ],
    );
  }
}
