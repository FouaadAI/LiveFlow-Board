import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/download/download_manager.dart';
import '../../core/download/pack_manifest.dart';
import '../../core/i18n/i18n.dart';
import '../../core/services/app_services.dart';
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
            if (item.hasUpdate) _buildUpdateCard(context, item),
        ],
      ],
    );
  }

  Widget _buildUpdateCard(BuildContext context, UpdateItem item) {
    final t = context.tr;
    final pack = item.pack;
    final installing = _installingPackId == pack.id;
    final fraction = _totalBytes > 0 ? (_downloadedBytes / _totalBytes).clamp(0.0, 1.0) : 0.0;
    final blocked = item.blockedReason;

    return SectionCard(
      title: pack.title,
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
