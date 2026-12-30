import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/download/download_manager.dart';
import '../../core/download/pack_manifest.dart';
import '../../core/i18n/i18n.dart';
import '../../core/services/app_services.dart';
import '../../core/update/language_pack_suggester.dart';
import '../../core/update/update_engine.dart';
import '../common/widgets.dart';

class UpdatesScreen extends StatefulWidget {
  const UpdatesScreen({super.key});

  @override
  State<UpdatesScreen> createState() => _UpdatesScreenState();
}

class _UpdatesScreenState extends State<UpdatesScreen> {
  bool _checking = false;
  UpdateCheckOutcome? _outcome;
  String? _installingPackId;
  bool _paused = false;
  int _downloadedBytes = 0;
  int _totalBytes = 0;
  DownloadControl? _control;

  /// Language-pack multi-select. Null = follow the suggester's proposal;
  /// the first manual toggle freezes the then-effective selection.
  Set<String>? _langSelection;

  Future<void> _check() async {
    final services = AppScope.of(context);
    setState(() => _checking = true);
    try {
      final outcome = await services.checkForUpdates();
      if (!mounted) return;
      setState(() => _outcome = outcome);
      if (!outcome.ok) {
        showAppSnack(context, context.tr('updates.offline'));
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _install(Pack pack) async {
    final services = AppScope.of(context);
    final t = context.tr;
    final control = DownloadControl();
    setState(() {
      _installingPackId = pack.id;
      _paused = false;
      _downloadedBytes = 0;
      _totalBytes = pack.sizeBytes;
      _control = control;
    });
    try {
      await services.installPack(
        pack,
        control: control,
        onProgress: (progress) {
          if (!mounted) return;
          setState(() {
            _downloadedBytes = progress.downloadedBytes;
            _totalBytes = progress.totalBytes;
          });
        },
      );
      if (!mounted) return;
      showAppSnack(context, t('updates.install_success'));
      await _refreshPlan();
    } on DownloadPausedException {
      if (!mounted) return;
      setState(() => _paused = true);
    } on DownloadCancelledException {
      if (!mounted) return;
      showAppSnack(context, t('common.cancelled'));
    } catch (error) {
      if (!mounted) return;
      showAppSnack(context, t('updates.failed', args: {'error': '$error'}));
    } finally {
      if (mounted) {
        setState(() {
          _installingPackId = null;
          _control = null;
        });
      }
    }
  }

  Future<void> _refreshPlan() async {
    final services = AppScope.of(context);
    final plan = services.updateEngine.diff(
      remote: services.manifest,
      installedVersions: await services.installedVersions(),
      device: services.deviceSpecs,
      quranAudioMirrorConfigured: services.settings.quranAudioMirrorConfigured,
    );
    if (!mounted) return;
    setState(() {
      _outcome = UpdateCheckOutcome(
        notModified: false,
        plan: plan,
        etag: _outcome?.etag,
      );
    });
  }

  Future<void> _installAll(UpdatePlan plan) async {
    for (final item in plan.updates.where((i) => i.canInstall)) {
      if (!mounted) return;
      await _install(item.pack);
      if (_paused) break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final t = context.tr;
    final settings = services.settings;
    final outcome = _outcome;
    final plan = outcome?.plan;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        Text(t('updates.title'), style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 4),
        Text(
          t('updates.subtitle'),
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
        ),
        const SizedBox(height: 12),
        SectionCard(
          title: t('updates.manifest_url'),
          icon: Icons.link,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText(settings.manifestUrl, style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 8),
              InfoRow(label: t('updates.etag'), value: settings.lastManifestEtag ?? t('common.none')),
              InfoRow(label: t('updates.last_checked'), value: settings.lastUpdateCheck ?? t('common.none')),
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: _checking ? null : _check,
                icon: _checking
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.refresh),
                label: Text(_checking ? t('updates.checking') : t('updates.check')),
              ),
            ],
          ),
        ),
        if (outcome != null && !outcome.ok)
          SectionCard(
            title: t('updates.offline'),
            icon: Icons.cloud_off,
            child: Text(outcome.error ?? t('common.unknown_error')),
          ),
        if (outcome != null && outcome.ok && outcome.notModified)
          SectionCard(
            title: t('updates.not_modified'),
            icon: Icons.check_circle_outline,
            child: Text(t('updates.up_to_date')),
          ),
        if (plan != null) ...[
          SectionCard(
            title: plan.upToDate
                ? t('updates.up_to_date')
                : t('updates.available', args: {'count': '${plan.updates.length}'}),
            icon: plan.upToDate ? Icons.verified_outlined : Icons.system_update,
            trailing: plan.updates.any((i) => i.canInstall) && _installingPackId == null
                ? FilledButton(
                    onPressed: () => _installAll(plan),
                    child: Text(t('updates.install_all')),
                  )
                : null,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final channel in packChannels)
                      StatusPill(
                        label:
                            '${t('updates.channel.$channel')}: ${plan.updateCountByChannel[channel] ?? 0}',
                        color: (plan.updateCountByChannel[channel] ?? 0) > 0
                            ? Theme.of(context).colorScheme.primary
                            : Colors.blueGrey,
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                InfoRow(label: t('updates.download_size'), value: formatBytes(plan.totalDownloadBytes)),
                InfoRow(
                  label: t('updates.storage_needed'),
                  value: formatMb(plan.totalStorageNeededMb.toDouble()),
                ),
              ],
            ),
          ),
          for (final item in plan.items)
            if (item.hasUpdate && !item.pack.isLanguagePack)
              _buildUpdateCard(context, item),
          if (plan.items.any((i) => i.pack.isLanguagePack))
            _buildLanguagePackSection(context, plan),
        ],
      ],
    );
  }

  /// Language packs get their own section (design §3.3): grouped by
  /// content area, with the suggester's explained proposal pre-selected,
  /// free multi-select, an expert "all languages" bulk action per area
  /// (with the storage warning), and one batch install for the selection.
  Widget _buildLanguagePackSection(BuildContext context, UpdatePlan plan) {
    final services = AppScope.of(context);
    final t = context.tr;
    final settings = services.settings;
    final langItems =
        plan.items.where((i) => i.pack.isLanguagePack).toList();
    final installedIds = {
      for (final item in plan.items)
        if (item.currentVersion != null) item.pack.id,
    };
    final suggestions = const LanguagePackSuggester().suggest(
      LangSuggestionInput(
        appLang: settings.lang,
        systemLang: settings.systemLang.isEmpty ? null : settings.systemLang,
        installedPackIds: installedIds,
        availablePacks: plan.items.map((i) => i.pack).toList(),
        freeStorageMb: services.deviceSpecs.freeStorageMb,
      ),
    );
    final suggestedIds = {
      for (final list in suggestions.values)
        for (final s in list) s.pack.id,
    };
    final selection = _langSelection ?? suggestedIds;
    final selectable = langItems
        .where((i) => i.hasUpdate && i.canInstall)
        .map((i) => i.pack)
        .toList();
    final selectedPacks =
        selectable.where((p) => selection.contains(p.id)).toList();

    void toggle(String packId, bool checked) {
      setState(() {
        final next = {...selection};
        if (checked) {
          next.add(packId);
        } else {
          next.remove(packId);
        }
        _langSelection = next;
      });
    }

    return SectionCard(
      title: t('packs.language_packs'),
      icon: Icons.language,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (suggestedIds.isNotEmpty) ...[
            Text(t('packs.suggested_for_you'),
                style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final entry in suggestions.entries)
                  for (final s in entry.value)
                    Chip(
                      avatar: const Icon(Icons.auto_awesome, size: 16),
                      label: Text(
                        '${context.i18n.languageName(s.pack.lang!)} · '
                        '${t('packs.reason.${s.reason.key}')}',
                      ),
                    ),
              ],
            ),
            const SizedBox(height: 8),
          ],
          for (final area in contentAreas) ...[
            if (langItems.any((i) => i.pack.contentArea == area)) ...[
              Row(
                children: [
                  Expanded(
                    child: Text(
                      t('packs.area.$area'),
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  ),
                  TextButton(
                    onPressed: _installingPackId == null
                        ? () => _selectAllInArea(
                              area,
                              langItems
                                  .where((i) => i.pack.contentArea == area)
                                  .toList(),
                              selection,
                            )
                        : null,
                    child: Text(t('packs.bulk_all_languages')),
                  ),
                ],
              ),
              for (final item in langItems.where(
                (i) => i.pack.contentArea == area,
              ))
                if (item.currentVersion != null && !item.hasUpdate)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.check_circle_outline),
                    title: Text(context.i18n.languageName(item.pack.lang!)),
                    subtitle: Text(
                      '${item.pack.id} · ${formatBytes(item.pack.sizeBytes)}',
                    ),
                  )
                else if (item.hasUpdate)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: selection.contains(item.pack.id),
                    onChanged: item.canInstall && _installingPackId == null
                        ? (value) => toggle(item.pack.id, value ?? false)
                        : null,
                    title: Text(context.i18n.languageName(item.pack.lang!)),
                    subtitle: Text(
                      '${item.pack.id} · ${formatBytes(item.pack.sizeBytes)}'
                      '${item.blockedReason != null ? ' · ${t('common.not_available')}' : ''}',
                    ),
                  ),
            ],
          ],
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: selectedPacks.isNotEmpty && _installingPackId == null
                ? () => _installSelected(selectedPacks)
                : null,
            icon: const Icon(Icons.download),
            label: Text(
              t('packs.install_selected',
                  args: {'count': '${selectedPacks.length}'}),
            ),
          ),
        ],
      ),
    );
  }

  /// Expert bulk action: select every installable pack of one area —
  /// only after the storage warning when the suggester's thresholds bite.
  Future<void> _selectAllInArea(
    String area,
    List<UpdateItem> items,
    Set<String> currentSelection,
  ) async {
    final services = AppScope.of(context);
    final t = context.tr;
    final packs = items
        .where((i) => i.hasUpdate && i.canInstall)
        .map((i) => i.pack)
        .toList();
    if (packs.isEmpty) return;
    final assessment = const LanguagePackSuggester().assessBulk(
      packs,
      freeStorageMb: services.deviceSpecs.freeStorageMb,
    );
    if (assessment.warn) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(t('packs.bulk_all_languages')),
          content: Text(
            t('packs.bulk_warning',
                args: {'size': formatBytes(assessment.totalBytes)}),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(t('common.no_keep')),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(t('common.continue')),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }
    if (!mounted) return;
    setState(() {
      _langSelection = {...currentSelection, for (final p in packs) p.id};
    });
  }

  Future<void> _installSelected(List<Pack> packs) async {
    for (final pack in packs) {
      if (!mounted) return;
      await _install(pack);
      if (_paused) break;
    }
    if (mounted) setState(() => _langSelection = null);
  }

  Widget _buildUpdateCard(BuildContext context, UpdateItem item) {
    final t = context.tr;
    final pack = item.pack;
    final installing = _installingPackId == pack.id;
    final fraction = _totalBytes > 0 ? (_downloadedBytes / _totalBytes).clamp(0.0, 1.0) : 0.0;
    final blocked = item.blockedReason;

    return SectionCard(
      title: pack.titleFor(context.lang),
      subtitle: '${t('updates.channel.${pack.channel}')} · ${pack.id}',
      icon: Icons.inventory_2_outlined,
      trailing: StatusPill(
        label: item.kind == UpdateKind.newPack ? t('updates.latest') : '${item.currentVersion} → ${pack.version}',
        color: Theme.of(context).colorScheme.primary,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (pack.changelog.isNotEmpty) ...[
            Text(t('updates.changelog'), style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 2),
            Text(pack.changelog),
            const SizedBox(height: 8),
          ],
          InfoRow(label: t('updates.size'), value: formatBytes(pack.sizeBytes)),
          InfoRow(label: t('updates.current'), value: item.currentVersion ?? t('common.not_installed')),
          InfoRow(label: t('updates.latest'), value: pack.version),
          InfoRow(label: t('updates.ram_check'), value: formatMb(pack.minFreeRamMb.toDouble())),
          InfoRow(label: t('updates.storage_needed'), value: formatMb(pack.minFreeStorageMb.toDouble())),
          if (pack.requires.isNotEmpty)
            InfoRow(label: t('updates.requires'), value: pack.requires.join(', ')),
          if (blocked != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                blocked == 'requires'
                    ? '${t('updates.requires')}: ${item.missingRequirements.join(', ')}'
                    : blocked == 'mirror'
                        ? t('updates.mirror_not_configured')
                        : blocked == 'storage'
                            ? t('models.storage_insufficient')
                            : t('common.ram_insufficient'),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.error,
                    ),
              ),
            ),
          const SizedBox(height: 10),
          if (installing) ...[
            LinearProgressIndicator(value: fraction, minHeight: 8, borderRadius: BorderRadius.circular(999)),
            const SizedBox(height: 6),
            Text('${(fraction * 100).floor()}%', style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                if (!_paused)
                  OutlinedButton.icon(
                    onPressed: () => _control?.pause(),
                    icon: const Icon(Icons.pause),
                    label: Text(t('models.pause')),
                  ),
                OutlinedButton.icon(
                  onPressed: () => _control?.cancel(),
                  icon: const Icon(Icons.close),
                  label: Text(t('models.cancel')),
                ),
              ],
            ),
          ] else
            FilledButton.icon(
              onPressed: item.canInstall && _installingPackId == null
                  ? () => _install(pack)
                  : null,
              icon: Icon(_paused ? Icons.play_arrow : Icons.download),
              label: Text(_paused ? t('models.resume') : t('updates.install')),
            ),
        ],
      ),
    );
  }
}
