import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../app.dart';
import '../../core/device/device_probe.dart';
import '../../core/download/download_manager.dart';
import '../../core/i18n/i18n.dart';
import '../../core/models/model_compatibility.dart';
import '../../core/models/model_registry.dart';
import '../../core/services/app_services.dart';
import '../common/widgets.dart';
import '../updates/updates_screen.dart';

String _mb(double value) => '${value.round()} MB';

/// Model picker: every model of the bundled registry with its traffic-light
/// compatibility for this device, the RAM/storage math behind the verdict
/// (expandable breakdown) and — for blocked models — the largest fitting
/// alternative. Everything runs locally; there is no cloud path.
class ModelsScreen extends StatefulWidget {
  const ModelsScreen({super.key});

  @override
  State<ModelsScreen> createState() => _ModelsScreenState();
}

class _ModelsScreenState extends State<ModelsScreen> {
  bool _fitsOnly = false;
  String? _activatingId;
  String? _downloadingId;
  bool _downloadPaused = false;
  int _downloadedBytes = 0;
  int _totalBytes = 0;
  DownloadControl? _downloadControl;

  Future<void> _activate(AppServices services, ModelSpec model) async {
    setState(() => _activatingId = model.id);
    try {
      await services.activateModel(model);
      if (!mounted) return;
      showAppSnack(context, context.tr('models.active'));
    } catch (error) {
      if (!mounted) return;
      showAppSnack(context, '$error');
    } finally {
      if (mounted) setState(() => _activatingId = null);
    }
  }

  /// Starts (or resumes) the direct download of [model]. A fresh control is
  /// created per run; the download manager resumes the kept `.part` file.
  Future<void> _download(AppServices services, ModelSpec model) async {
    final control = DownloadControl();
    setState(() {
      _downloadingId = model.id;
      _downloadPaused = false;
      _downloadControl = control;
    });
    try {
      await services.downloadModel(
        model,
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
      showAppSnack(context, context.tr('models.download_done'));
    } on DownloadPausedException {
      if (!mounted) return;
      setState(() => _downloadPaused = true);
    } on DownloadCancelledException {
      if (!mounted) return;
      showAppSnack(context, context.tr('common.cancelled'));
    } catch (error) {
      if (!mounted) return;
      showAppSnack(
        context,
        context.tr('models.download_failed', args: {'error': '$error'}),
      );
    } finally {
      if (mounted) {
        setState(() {
          _downloadControl = null;
          if (!_downloadPaused) {
            _downloadingId = null;
            _downloadedBytes = 0;
            _totalBytes = 0;
          }
        });
      }
    }
  }

  Future<void> _deactivate(AppServices services) async {
    await services.deactivateModel();
    if (!mounted) return;
    showAppSnack(context, context.tr('models.deactivated'));
    setState(() {});
  }

  /// Re-measures the device profile (available RAM, free storage,
  /// thermal status) so the compatibility verdicts below rest on
  /// current values, not on the snapshot taken at app start.
  Future<void> _refreshDevice(AppServices services) async {
    await services.refreshDevice();
    if (mounted) setState(() {});
  }

  /// Pack models cannot be downloaded from this card (they ship as
  /// content packs); the honest action is to take the user to the
  /// Updates tab, where the pack install actually happens.
  Future<void> _openUpdates() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => Scaffold(
          appBar: AppBar(title: Text(context.tr('updates.title'))),
          body: const UpdatesScreen(),
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _cancelDownload(AppServices services, ModelSpec model) async {
    final control = _downloadControl;
    if (control != null) {
      // The running download throws DownloadCancelledException, removes the
      // `.part` file itself and clears the state in _download's finally.
      control.cancel();
      return;
    }
    // Paused: no download is running, so discard the kept `.part` file.
    await services.discardModelDownload(model);
    if (!mounted) return;
    setState(() {
      _downloadingId = null;
      _downloadPaused = false;
      _downloadedBytes = 0;
      _totalBytes = 0;
    });
  }

  Widget _buildCard(AppServices services, ModelCompatibility compat) {
    final downloading = _downloadingId == compat.model.id;
    return _ModelCard(
      compat: compat,
      device: services.deviceSpecs,
      warnings: services.compatibility.deviceWarnings(
        compat.model,
        services.deviceSpecs,
      ),
      isActive: services.settings.activeModelId == compat.model.id,
      installed: File(p.join(
        services.dataRoot,
        'models',
        'llm',
        compat.model.fileName,
      )).existsSync(),
      activating: _activatingId == compat.model.id,
      onActivate: () => _activate(services, compat.model),
      onDeactivate: () => _deactivate(services),
      onInstallViaUpdates: _openUpdates,
      downloading: downloading,
      downloadPaused: downloading && _downloadPaused,
      downloadFraction:
          _totalBytes > 0 ? (_downloadedBytes / _totalBytes).clamp(0.0, 1.0) : 0.0,
      onDownload: () => _download(services, compat.model),
      onPauseDownload: () => _downloadControl?.pause(),
      onCancelDownload: () => _cancelDownload(services, compat.model),
    );
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final t = context.tr;
    final theme = Theme.of(context);
    final device = services.deviceSpecs;
    final evaluations = services.compatibility.evaluateAll(device);
    final visible = [
      for (final compat in evaluations)
        if (!_fitsOnly || compat.fits) compat,
    ];
    final optionalEvaluations = services.compatibility.evaluateOptional(device);
    final visibleOptional = [
      for (final compat in optionalEvaluations)
        if (!_fitsOnly || compat.fits) compat,
    ];
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(t('models.title'), style: theme.textTheme.headlineSmall),
        const SizedBox(height: 4),
        Text(t('models.subtitle')),
        const SizedBox(height: 16),
        _DeviceCard(
          device: device,
          onRefresh: () => _refreshDevice(services),
        ),
        const SizedBox(height: 16),
        SegmentedButton<bool>(
          segments: [
            ButtonSegment<bool>(
              value: false,
              icon: const Icon(Icons.list_alt_outlined),
              label: Text(t('models.filter_all')),
            ),
            ButtonSegment<bool>(
              value: true,
              icon: const Icon(Icons.check_circle_outline),
              label: Text(t('models.filter_fit')),
            ),
          ],
          selected: {_fitsOnly},
          onSelectionChanged: (selection) {
            setState(() => _fitsOnly = selection.first);
          },
        ),
        const SizedBox(height: 16),
        if (visible.isEmpty)
          EmptyHint(
            icon: Icons.memory_outlined,
            title: t('models.no_models'),
          )
        else
          for (final compat in visible) ...[
            _buildCard(services, compat),
            const SizedBox(height: 12),
          ],
        if (visibleOptional.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(t('models.optional_title'), style: theme.textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(t('models.optional_subtitle')),
          const SizedBox(height: 12),
          for (final compat in visibleOptional) ...[
            _buildCard(services, compat),
            const SizedBox(height: 12),
          ],
        ],
      ],
    );
  }
}

class _DeviceCard extends StatelessWidget {
  const _DeviceCard({required this.device, required this.onRefresh});

  final DeviceSpecs device;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    final freeFraction = device.totalRamMb > 0
        ? (device.availableRamMb / device.totalRamMb).clamp(0.0, 1.0)
        : 0.0;
    return SectionCard(
      title: device.model,
      subtitle: '${device.platform} · ${device.osVersion}',
      icon: Icons.smartphone_outlined,
      trailing: IconButton(
        tooltip: t('models.refresh'),
        icon: const Icon(Icons.refresh),
        onPressed: onRefresh,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InfoRow(label: t('models.ram_total'), value: _mb(device.totalRamMb)),
          InfoRow(
            label: t('models.ram_available'),
            value: _mb(device.availableRamMb),
          ),
          const SizedBox(height: 6),
          LinearProgressIndicator(value: freeFraction),
          const SizedBox(height: 6),
          InfoRow(
            label: t('models.storage_free'),
            value: _mb(device.freeStorageMb),
          ),
          InfoRow(
            label: t('models.storage_total'),
            value: _mb(device.totalStorageMb),
          ),
          InfoRow(
            label: t('models.thermal'),
            value: t('models.thermal_${device.thermalLabel}'),
          ),
          InfoRow(
            label: t('models.battery'),
            value: device.isCharging
                ? '${device.batteryPercent.round()}% · ${t('models.charging')}'
                : '${device.batteryPercent.round()}%',
          ),
          const SizedBox(height: 6),
          Text(
            t('models.measured_note'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

class _ModelCard extends StatelessWidget {
  const _ModelCard({
    required this.compat,
    required this.device,
    required this.warnings,
    required this.isActive,
    required this.installed,
    required this.activating,
    required this.onActivate,
    required this.onDeactivate,
    required this.onInstallViaUpdates,
    required this.downloading,
    required this.downloadPaused,
    required this.downloadFraction,
    required this.onDownload,
    required this.onPauseDownload,
    required this.onCancelDownload,
  });

  final ModelCompatibility compat;
  final DeviceSpecs device;

  /// Device-profile warnings for this model (Phase 2): honest
  /// expectations from the measured device values, shown on top of
  /// the traffic-light verdict without changing it.
  final List<DeviceWarning> warnings;
  final bool isActive;
  final bool installed;
  final bool activating;
  final VoidCallback onActivate;
  final VoidCallback onDeactivate;
  final VoidCallback onInstallViaUpdates;
  final bool downloading;
  final bool downloadPaused;
  final double downloadFraction;
  final VoidCallback onDownload;
  final VoidCallback onPauseDownload;
  final VoidCallback onCancelDownload;

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    final model = compat.model;
    final statusColor = switch (compat.status) {
      CompatibilityStatus.recommended => Colors.green.shade700,
      CompatibilityStatus.tight => Colors.amber.shade800,
      CompatibilityStatus.blocked => Colors.red.shade700,
    };
    final ramFraction = device.availableRamMb > 0
        ? (compat.requiredRamMb / device.availableRamMb).clamp(0.0, 1.0)
        : 0.0;
    final storageFraction = device.freeStorageMb > 0
        ? (compat.storageRequiredMb / device.freeStorageMb).clamp(0.0, 1.0)
        : 0.0;
    return SectionCard(
      title: model.name,
      subtitle: '${model.family} · ${model.quant} · ${_mb(model.fileSizeMb)}',
      icon: Icons.memory_outlined,
      trailing: StatusPill(label: t(compat.statusKey), color: statusColor),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InfoRow(
            label: t('models.ram_required'),
            value: _mb(compat.requiredRamMb),
          ),
          const SizedBox(height: 4),
          LinearProgressIndicator(value: ramFraction, color: statusColor),
          const SizedBox(height: 8),
          InfoRow(
            label: t('models.storage_required'),
            value: _mb(compat.storageRequiredMb),
          ),
          const SizedBox(height: 4),
          LinearProgressIndicator(value: storageFraction),
          for (final warning in warnings) ...[
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.warning_amber_outlined,
                  size: 18,
                  color: Colors.amber.shade800,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    switch (warning) {
                      DeviceWarning.belowRecommendedTotalRam => t(
                          'models.warn_below_recommended',
                          args: {
                            'recommended':
                                '${(model.recommendedTotalRamMb / 1024).round()} GB',
                          },
                        ),
                      DeviceWarning.thermalElevated => t(
                          'models.warn_thermal',
                          args: {
                            'status':
                                t('models.thermal_${device.thermalLabel}'),
                          },
                        ),
                      DeviceWarning.lowRamDevice => t('models.warn_low_ram'),
                    },
                  ),
                ),
              ],
            ),
          ],
          if (compat.suggestedCtx != null) ...[
            const SizedBox(height: 10),
            Text(t('models.suggestion_ctx', args: {'ctx': '${compat.suggestedCtx}'})),
          ],
          if (compat.recommendedModel != null) ...[
            const SizedBox(height: 10),
            Text(
              t('models.suggestion_model',
                  args: {'model': compat.recommendedModel!.name}),
            ),
          ],
          const SizedBox(height: 6),
          ExpansionTile(
            title: Text(t('models.breakdown')),
            tilePadding: EdgeInsets.zero,
            childrenPadding: EdgeInsets.zero,
            children: [
              InfoRow(label: t('models.weights'), value: _mb(compat.weightsMb)),
              InfoRow(label: t('models.kv_cache'), value: _mb(compat.kvCacheMb)),
              InfoRow(
                label: t('models.runtime_overhead'),
                value: _mb(compat.runtimeOverheadMb),
              ),
              InfoRow(
                label: t('models.os_audio_buffer'),
                value: _mb(compat.osAudioBufferMb),
              ),
              InfoRow(label: t('models.ctx'), value: '${compat.ctx}'),
            ],
          ),
          const Divider(height: 20),
          InfoRow(
            label: installed ? t('models.installed') : t('models.not_installed'),
            value: model.isDirectDownload ? t('models.direct') : t('models.pack'),
          ),
          InfoRow(label: t('models.license'), value: model.license),
          InfoRow(label: t('models.source'), value: model.source),
          if (isActive) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                StatusPill(
                  label: t('models.active'),
                  color: Colors.green.shade700,
                  icon: Icons.check,
                ),
                const Spacer(),
                OutlinedButton.icon(
                  onPressed: onDeactivate,
                  icon: const Icon(Icons.power_settings_new),
                  label: Text(t('models.deactivate')),
                ),
              ],
            ),
          ] else if (downloading) ...[
            const SizedBox(height: 10),
            LinearProgressIndicator(
              value: downloadFraction,
              minHeight: 8,
              borderRadius: BorderRadius.circular(999),
            ),
            const SizedBox(height: 6),
            Text(
              t('models.downloading', args: {
                'model': model.name,
                'percent': '${(downloadFraction * 100).floor()}',
              }),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                if (downloadPaused)
                  FilledButton.icon(
                    onPressed: onDownload,
                    icon: const Icon(Icons.play_arrow),
                    label: Text(t('models.resume')),
                  )
                else
                  OutlinedButton.icon(
                    onPressed: onPauseDownload,
                    icon: const Icon(Icons.pause),
                    label: Text(t('models.pause')),
                  ),
                OutlinedButton.icon(
                  onPressed: onCancelDownload,
                  icon: const Icon(Icons.close),
                  label: Text(t('models.cancel')),
                ),
              ],
            ),
          ] else if (installed && compat.fits) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                onPressed: activating ? null : onActivate,
                child: Text(t('models.activate')),
              ),
            ),
          ] else if (!installed && model.isDirectDownload && compat.fits) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                onPressed: onDownload,
                icon: const Icon(Icons.download),
                label: Text(t('models.download')),
              ),
            ),
          ] else if (!installed && !model.isDirectDownload) ...[
            // Pack model: the download lives in the Updates tab (the
            // model ships inside a content pack). The card must not sit
            // actionless — it takes the user to where the install is.
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.tonalIcon(
                onPressed: onInstallViaUpdates,
                icon: const Icon(Icons.system_update_alt_outlined),
                label: Text(t('models.install_via_updates')),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
