import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/services/app_services.dart';
import '../common/widgets.dart';

class StorageScreen extends StatefulWidget {
  const StorageScreen({super.key});

  @override
  State<StorageScreen> createState() => _StorageScreenState();
}

class _StorageScreenState extends State<StorageScreen> {
  StorageUsage? _usage;
  List<Map<String, Object?>> _installed = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final services = AppScope.of(context);
    if (!mounted) return;
    setState(() => _loading = true);
    await services.refreshDevice();
    final usage = await services.storageUsage();
    final installed = await services.db.listInstalledPacks();
    if (!mounted) return;
    setState(() {
      _usage = usage;
      _installed = installed;
      _loading = false;
    });
  }

  Future<void> _deletePack(String packId, String name) async {
    final services = AppScope.of(context);
    final t = context.tr;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t('common.are_you_sure')),
        content: Text(t('storage.delete_confirm', args: {'name': name})),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(t('common.no_keep')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(t('common.yes_delete')),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await services.deletePack(packId);
    if (!mounted) return;
    showAppSnack(context, t('storage.deleted', args: {'name': name}));
    await _load();
  }

  Future<void> _deleteModelFile(String modelId, String name, String path) async {
    final services = AppScope.of(context);
    final t = context.tr;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t('common.are_you_sure')),
        content: Text(t('storage.delete_confirm', args: {'name': name})),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(t('common.no_keep')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(t('common.yes_delete')),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (services.settings.activeModelId == modelId) {
      await services.deactivateModel();
    }
    final file = File(path);
    if (file.existsSync()) file.deleteSync();
    if (!mounted) return;
    showAppSnack(context, t('storage.deleted', args: {'name': name}));
    await _load();
  }

  Future<void> _clearCache() async {
    final services = AppScope.of(context);
    final t = context.tr;
    await services.clearCache();
    if (!mounted) return;
    showAppSnack(context, t('storage.cache_cleared'));
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final t = context.tr;
    final usage = _usage;
    final installedIds = _installed.map((row) => row['pack_id'] as String).toSet();
    final localModels = services.registry.all.where((model) {
      final path = p.join(services.dataRoot, 'models', 'llm', model.fileName);
      return File(path).existsSync();
    }).toList();

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          Text(t('storage.title'), style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 4),
          Text(
            t('storage.subtitle'),
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
          ),
          const SizedBox(height: 12),
          if (_loading && usage == null)
            const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
          else if (usage != null)
            SectionCard(
              title: t('storage.used'),
              icon: Icons.pie_chart_outline,
              trailing: OutlinedButton.icon(
                onPressed: _clearCache,
                icon: const Icon(Icons.cleaning_services_outlined),
                label: Text(t('storage.clear_cache')),
              ),
              child: Column(
                children: [
                  LinearProgressIndicator(
                    value: usage.totalMb <= 0 ? 0 : (usage.usedMb / usage.totalMb).clamp(0.0, 1.0),
                    minHeight: 8,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  const SizedBox(height: 10),
                  InfoRow(label: t('storage.packs'), value: formatMb(usage.packsMb)),
                  InfoRow(label: t('storage.databases'), value: formatMb(usage.databaseMb)),
                  InfoRow(label: t('storage.clear_cache'), value: formatMb(usage.cacheMb)),
                  InfoRow(label: t('storage.free'), value: formatMb(usage.freeMb)),
                  InfoRow(label: t('storage.total'), value: formatMb(usage.totalMb)),
                ],
              ),
            ),
          const SizedBox(height: 8),
          SectionCard(
            title: t('storage.packs'),
            icon: Icons.inventory_2_outlined,
            child: _installed.isEmpty
                ? Text(t('storage.empty'))
                : Column(
                    children: [
                      for (final row in _installed)
                        Builder(builder: (context) {
                          final packId = row['pack_id'] as String;
                          final pack = services.manifest.packById(packId);
                          final title = pack?.title ?? packId;
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.inventory_2_outlined),
                            title: Text(title),
                            subtitle: Text('${row['version']} · ${formatBytes((row['size_bytes'] as num).toInt())}'),
                            trailing: pack?.bundled == true
                                ? StatusPill(label: t('updates.bundled'), color: Colors.blueGrey)
                                : IconButton(
                                    tooltip: t('storage.delete'),
                                    icon: const Icon(Icons.delete_outline),
                                    onPressed: () => _deletePack(packId, title),
                                  ),
                          );
                        }),
                    ],
                  ),
          ),
          SectionCard(
            title: t('storage.models'),
            icon: Icons.memory,
            child: localModels.isEmpty
                ? Text(t('storage.empty'))
                : Column(
                    children: [
                      for (final model in localModels)
                        Builder(builder: (context) {
                          final path = p.join(services.dataRoot, 'models', 'llm', model.fileName);
                          final size = File(path).lengthSync();
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.auto_awesome),
                            title: Text(model.name),
                            subtitle: Text('${model.quant} · ${formatBytes(size)}'),
                            trailing: IconButton(
                              tooltip: t('storage.delete'),
                              icon: const Icon(Icons.delete_outline),
                              onPressed: () => _deleteModelFile(model.id, model.name, path),
                            ),
                          );
                        }),
                    ],
                  ),
          ),
          if (installedIds.isEmpty && localModels.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: EmptyHint(
                icon: Icons.storage,
                title: t('storage.empty'),
                message: t('settings.offline_note'),
              ),
            ),
        ],
      ),
    );
  }
}
