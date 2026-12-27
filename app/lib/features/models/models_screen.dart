import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../app.dart';
import '../../core/device/device_probe.dart';
import '../../core/i18n/i18n.dart';
import '../../core/models/model_compatibility.dart';
import '../../core/models/model_registry.dart';
import '../../core/services/app_services.dart';
import '../common/widgets.dart';

String _mb(double value) => '${value.round()} MB';

/// Model picker: every model of the bundled registry with its traffic-light
/// compatibility for this device, the RAM/storage math behind the verdict
/// (expandable breakdown) and — for blocked models — the largest fitting
/// alternative. The cloud-fallback hint only appears for blocked models
/// when the user explicitly opted in in Settings.
class ModelsScreen extends StatefulWidget {
  const ModelsScreen({super.key});

  @override
  State<ModelsScreen> createState() => _ModelsScreenState();
}

class _ModelsScreenState extends State<ModelsScreen> {
  bool _fitsOnly = false;
  String? _activatingId;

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

  Widget _buildCard(AppServices services, ModelCompatibility compat) {
    return _ModelCard(
      compat: compat,
      device: services.deviceSpecs,
      isActive: services.settings.activeModelId == compat.model.id,
      installed: File(p.join(
        services.dataRoot,
        'models',
        'llm',
        compat.model.fileName,
      )).existsSync(),
      activating: _activatingId == compat.model.id,
      onActivate: () => _activate(services, compat.model),
    );
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final t = context.tr;
    final theme = Theme.of(context);
    final device = services.deviceSpecs;
    final settings = services.settings;
    final evaluations = services.compatibility.evaluateAll(
      device,
      cloudFallbackOptIn: settings.cloudFallbackOptIn,
    );
    final visible = [
      for (final compat in evaluations)
        if (!_fitsOnly || compat.fits) compat,
    ];
    final optionalEvaluations = services.compatibility.evaluateOptional(
      device,
      cloudFallbackOptIn: settings.cloudFallbackOptIn,
    );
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
        _DeviceCard(device: device),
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
  const _DeviceCard({required this.device});

  final DeviceSpecs device;

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    final freeFraction = device.totalRamMb > 0
        ? (device.availableRamMb / device.totalRamMb).clamp(0.0, 1.0)
        : 0.0;
    return SectionCard(
      title: device.model,
      subtitle: device.platform,
      icon: Icons.smartphone_outlined,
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
        ],
      ),
    );
  }
}

class _ModelCard extends StatelessWidget {
  const _ModelCard({
    required this.compat,
    required this.device,
    required this.isActive,
    required this.installed,
    required this.activating,
    required this.onActivate,
  });

  final ModelCompatibility compat;
  final DeviceSpecs device;
  final bool isActive;
  final bool installed;
  final bool activating;
  final VoidCallback onActivate;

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
          if (compat.cloudFallbackHint) ...[
            const SizedBox(height: 10),
            Text(t('models.cloud_fallback')),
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
            StatusPill(
              label: t('models.active'),
              color: Colors.green.shade700,
              icon: Icons.check,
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
          ],
        ],
      ),
    );
  }
}
