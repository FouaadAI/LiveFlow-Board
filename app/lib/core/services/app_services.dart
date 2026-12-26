import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart' as sqflite;

import '../db/app_database.dart';
import '../db/content_repository.dart';
import '../device/device_probe.dart';
import '../download/download_manager.dart';
import '../download/pack_installer.dart';
import '../download/pack_manifest.dart';
import '../i18n/i18n.dart';
import '../lifecycle/lifecycle_coordinator.dart';
import '../models/model_compatibility.dart';
import '../models/model_registry.dart';
import '../runtime/fast_router.dart';
import '../runtime/model_lifecycle_manager.dart';
import '../runtime/native_ai_bridge.dart';
import '../runtime/resource_arbiter.dart';
import '../runtime/voice_pipeline.dart';
import '../settings/app_settings.dart';
import '../update/update_engine.dart';

class StorageUsage {
  const StorageUsage({
    required this.packsMb,
    required this.databaseMb,
    required this.cacheMb,
    required this.freeMb,
    required this.totalMb,
  });

  final double packsMb;
  final double databaseMb;
  final double cacheMb;
  final double freeMb;
  final double totalMb;

  double get usedMb => packsMb + databaseMb + cacheMb;
}

class UpdateCheckOutcome {
  const UpdateCheckOutcome({
    required this.notModified,
    this.plan,
    this.etag,
    this.error,
  });

  final bool notModified;
  final UpdatePlan? plan;
  final String? etag;
  final String? error;

  bool get ok => error == null;
}

/// Central composition root for the offline-first app.
///
/// Everything is injectable so tests can run fully offline with fakes and
/// `sqflite_common_ffi`.
class AppServices {
  AppServices._({
    required this.dataRoot,
    required this.i18n,
    required this.settingsController,
    required this.db,
    required this.content,
    required sqflite.DatabaseFactory? dbFactory,
    required this.deviceProbe,
    required this.deviceSpecs,
    required this.registry,
    required this.compatibility,
    required this.downloadManager,
    required this.installer,
    required this.updateService,
    required this.updateEngine,
    required this.arbiter,
    required this.lifecycle,
    required this.router,
    required this.tts,
    required this.stt,
    required this.voicePipeline,
    required this.lifecycleCoordinator,
    required PackManifest bundledManifest,
    PackManifest? remoteManifest,
    required this.sessionId,
  })  : _bundledManifest = bundledManifest,
        _remoteManifest = remoteManifest,
        _dbFactory = dbFactory;

  final String dataRoot;
  final LiveFlowI18n i18n;
  final SettingsController settingsController;
  final AppDatabase db;
  ContentRepository content;
  final sqflite.DatabaseFactory? _dbFactory;
  final DeviceProbe deviceProbe;
  DeviceSpecs deviceSpecs;
  final ModelRegistry registry;
  final ModelCompatibilityEngine compatibility;
  final DownloadManager downloadManager;
  final PackInstaller installer;
  final UpdateService updateService;
  final UpdateEngine updateEngine;
  final ResourceArbiter arbiter;
  final ModelLifecycleManager lifecycle;
  final FastRouter router;
  final TtsBackend tts;
  final SttBackend stt;
  final VoicePipeline voicePipeline;
  final LifecycleCoordinator lifecycleCoordinator;
  final PackManifest _bundledManifest;
  PackManifest? _remoteManifest;
  final String sessionId;

  PackManifest get manifest => _remoteManifest ?? _bundledManifest;
  PackManifest get bundledManifest => _bundledManifest;
  AppSettings get settings => settingsController.value;

  static Future<AppServices> bootstrap({
    required String dataRoot,
    sqflite.DatabaseFactory? dbFactory,
    DeviceProbe? deviceProbe,
    DownloadManager? downloadManager,
    UpdateService? updateService,
    TtsBackend? tts,
    SttBackend? stt,
    AssetBundle? bundle,
    bool enableWal = true,
    bool restoreActiveModel = true,
  }) async {
    Directory(dataRoot).createSync(recursive: true);
    final assets = bundle ?? rootBundle;

    final i18n = await LiveFlowI18n.load(bundle: assets);
    final registry = await ModelRegistry.load(bundle: assets);
    final router = await FastRouter.load(bundle: assets);
    final bundledManifest = PackManifest.parse(
      await assets.loadString('assets/data/liveflow_manifest.json'),
    );

    final db = await AppDatabase.open(
      path: p.join(dataRoot, 'liveflow.db'),
      factory: dbFactory,
      enableWal: enableWal,
    );
    final settingsController = SettingsController(DbSettingsStore(db));
    await settingsController.load();

    final content = await ContentRepository.open(
      contentDir: p.join(dataRoot, 'databases'),
      factory: dbFactory,
    );

    final probe = deviceProbe ?? MethodChannelDeviceProbe();
    final specs = await probe.read();

    final downloads = downloadManager ?? DownloadManager();
    final updates = updateService ?? UpdateService();
    final ttsBackend = tts ?? FlutterTtsBackend();
    final sttBackend = stt ?? SpeechToTextBackend();

    PackManifest? remoteManifest;
    final cachedManifest = await db.getUpdateState('remote_manifest');
    if (cachedManifest != null && cachedManifest.isNotEmpty) {
      try {
        remoteManifest = PackManifest.parse(cachedManifest);
      } catch (_) {
        remoteManifest = null;
      }
    }

    final arbiter = ResourceArbiter();
    final lifecycle = ModelLifecycleManager(arbiter);
    final compatibility = ModelCompatibilityEngine(registry);

    late final AppServices services;
    final installer = PackInstaller(
      dataRoot: dataRoot,
      downloadManager: downloads,
      freeStorageMb: () async => (await probe.read()).freeStorageMb,
      headersProvider: () => services.authHeaders(),
    );

    final voicePipeline = VoicePipeline(
      router: router,
      lifecycle: lifecycle,
      tts: ttsBackend,
      stt: sttBackend,
      cloudFallbackOptIn: settingsController.value.cloudFallbackOptIn,
      lang: settingsController.value.lang,
    );

    final sessionId = 'session-${DateTime.now().toUtc().millisecondsSinceEpoch}';
    final coordinator = LifecycleCoordinator(
      db: db,
      lifecycle: lifecycle,
      sessionId: sessionId,
    );

    services = AppServices._(
      dataRoot: dataRoot,
      i18n: i18n,
      settingsController: settingsController,
      db: db,
      content: content,
      dbFactory: dbFactory,
      deviceProbe: probe,
      deviceSpecs: specs,
      registry: registry,
      compatibility: compatibility,
      downloadManager: downloads,
      installer: installer,
      updateService: updates,
      updateEngine: UpdateEngine(),
      arbiter: arbiter,
      lifecycle: lifecycle,
      router: router,
      tts: ttsBackend,
      stt: sttBackend,
      voicePipeline: voicePipeline,
      lifecycleCoordinator: coordinator,
      bundledManifest: bundledManifest,
      remoteManifest: remoteManifest,
      sessionId: sessionId,
    );

    if (restoreActiveModel) {
      await services._restoreActiveModel();
    }
    return services;
  }

  Map<String, String> authHeaders() {
    final token = settings.githubToken.trim();
    if (token.isEmpty) return const {};
    return {'Authorization': 'Bearer $token'};
  }

  Future<void> refreshDevice() async {
    deviceSpecs = await deviceProbe.read();
  }

  Future<void> refreshContent() async {
    await content.close();
    content = await ContentRepository.open(
      contentDir: p.join(dataRoot, 'databases'),
      factory: _dbFactory,
    );
  }

  Future<Map<String, String>> installedVersions() async {
    final rows = await db.listInstalledPacks();
    return {
      for (final row in rows) row['pack_id'] as String: row['version'] as String,
    };
  }

  Future<UpdateCheckOutcome> checkForUpdates() async {
    final current = settings;
    try {
      final result = await updateService.fetchManifest(
        url: current.manifestUrl,
        etag: current.lastManifestEtag,
        headers: authHeaders(),
      );
      final now = DateTime.now().toUtc().toIso8601String();
      if (result.notModified) {
        await settingsController.update(current.copyWith(lastUpdateCheck: now));
        return UpdateCheckOutcome(notModified: true, etag: result.etag);
      }
      final remote = result.manifest!;
      _remoteManifest = remote;
      await db.setUpdateState('remote_manifest', jsonEncode(remote.toJson()));
      if (result.etag != null) {
        await db.setUpdateState('remote_etag', result.etag!);
      }
      await settingsController.update(current.copyWith(
        lastUpdateCheck: now,
        lastManifestEtag: result.etag ?? current.lastManifestEtag,
      ));
      final plan = updateEngine.diff(
        remote: remote,
        installedVersions: await installedVersions(),
        device: deviceSpecs,
      );
      return UpdateCheckOutcome(notModified: false, plan: plan, etag: result.etag);
    } catch (error) {
      return UpdateCheckOutcome(notModified: false, error: '$error');
    }
  }

  Future<PackInstallResult> installPack(
    Pack pack, {
    DownloadControl? control,
    void Function(InstallProgress progress)? onProgress,
  }) async {
    final installed = await installedVersions();
    final ids = installed.keys.toSet()
      ..addAll(manifest.packs.where((p) => p.bundled).map((p) => p.id));
    final result = await installer.install(
      pack,
      control: control,
      onProgress: onProgress,
      installedPackIds: ids,
    );
    await db.upsertInstalledPack(
      packId: pack.id,
      version: pack.version,
      channel: pack.channel,
      sizeBytes: pack.sizeBytes,
      manifestJson: jsonEncode(pack.toJson()),
    );
    if (pack.type == 'database') {
      await refreshContent();
    }
    return result;
  }

  Future<void> deletePack(String packId) async {
    final row = await db.getInstalledPack(packId);
    final pack = _packFromRow(row) ?? manifest.packById(packId);
    final isDatabase = pack?.type == 'database' || row?['channel'] == 'databases';
    // Release read-only content DB handles first so their files can be
    // deleted on every platform (Windows keeps open files locked).
    if (isDatabase) await content.close();
    if (pack != null) {
      await installer.removePackFiles(pack);
    }
    await db.deleteInstalledPack(packId);
    if (isDatabase) {
      await refreshContent();
    }
    final activeId = settings.activeModelId;
    final activeModel = registry.byId(activeId);
    if (activeModel != null && activeModel.packId == packId) {
      await deactivateModel();
    }
  }

  /// Rebuilds a pack definition from an `installed_packs` row, so packs that
  /// are no longer part of the active manifest can still be accounted for and
  /// removed.
  Pack? _packFromRow(Map<String, Object?>? row) {
    final raw = row?['manifest_json'];
    if (raw is! String || raw.isEmpty) return null;
    try {
      return Pack.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  Future<void> activateModel(ModelSpec model) async {
    final compat = compatibility.evaluate(
      model,
      deviceSpecs,
      cloudFallbackOptIn: settings.cloudFallbackOptIn,
    );
    if (compat.isBlocked) {
      throw StateError('Model ${model.id} does not fit: ${compat.reason}');
    }
    final modelPath = p.join(dataRoot, 'models', 'llm', model.fileName);
    if (!File(modelPath).existsSync()) {
      throw StateError('Model file not installed: $modelPath');
    }
    final resource = NativeLlmResource(
      id: model.id,
      modelPath: modelPath,
      ctx: model.ctxDefault,
    );
    await lifecycle.activate(resource);
    voicePipeline.llm = resource;
    await settingsController.setActiveModel(model.id);
    await db.recordRuntimeEvent('model.activated', model.id);
  }

  Future<void> deactivateModel() async {
    await lifecycle.unloadAll();
    voicePipeline.llm = null;
    await settingsController.setActiveModel(null);
    await db.recordRuntimeEvent('model.deactivated');
  }

  Future<void> _restoreActiveModel() async {
    final model = registry.byId(settings.activeModelId);
    if (model == null) return;
    final modelPath = p.join(dataRoot, 'models', 'llm', model.fileName);
    if (!File(modelPath).existsSync()) {
      await settingsController.setActiveModel(null);
      return;
    }
    try {
      final resource = NativeLlmResource(
        id: model.id,
        modelPath: modelPath,
        ctx: model.ctxDefault,
      );
      await lifecycle.activate(resource);
      voicePipeline.llm = resource;
    } catch (error) {
      voicePipeline.llm = null;
      await db.recordRuntimeEvent('model.restore_failed', '$error');
    }
  }

  Future<void> onModuleChanged(String moduleId) async {
    await lifecycle.onModuleChanged(moduleId);
  }

  Future<void> syncVoiceSettings() async {
    voicePipeline.cloudFallbackOptIn = settings.cloudFallbackOptIn;
    voicePipeline.lang = settings.lang;
  }

  Future<StorageUsage> storageUsage() async {
    final installedRows = await db.listInstalledPacks();
    var packBytes = 0;
    for (final row in installedRows) {
      final packId = row['pack_id'] as String;
      final pack = _packFromRow(row) ?? manifest.packById(packId);
      if (pack == null) continue;
      final targets = <String>{
        for (final archive in pack.archives)
          for (final member in archive.members) member.targetPath,
        for (final file in pack.files) file.targetPath,
      };
      for (final target in targets) {
        final file = File(p.join(dataRoot, target));
        if (file.existsSync()) packBytes += file.lengthSync();
      }
    }
    var dbBytes = 0;
    for (final suffix in ['', '-wal', '-shm']) {
      final file = File(p.join(dataRoot, 'liveflow.db$suffix'));
      if (file.existsSync()) dbBytes += file.lengthSync();
    }
    var cacheBytes = 0;
    for (final dirName in ['.staging', '.backup']) {
      cacheBytes += _directorySize(Directory(p.join(dataRoot, dirName)));
    }
    const mb = 1024 * 1024;
    final specs = deviceSpecs;
    return StorageUsage(
      packsMb: packBytes / mb,
      databaseMb: dbBytes / mb,
      cacheMb: cacheBytes / mb,
      freeMb: specs.freeStorageMb,
      totalMb: specs.totalStorageMb,
    );
  }

  Future<void> clearCache() async {
    for (final dirName in ['.staging', '.backup']) {
      final dir = Directory(p.join(dataRoot, dirName));
      if (dir.existsSync()) {
        try {
          dir.deleteSync(recursive: true);
        } catch (_) {}
      }
    }
  }

  int _directorySize(Directory dir) {
    if (!dir.existsSync()) return 0;
    var total = 0;
    try {
      for (final entity in dir.listSync(recursive: true, followLinks: false)) {
        if (entity is File) total += entity.lengthSync();
      }
    } catch (_) {}
    return total;
  }

  Future<void> shutdown() async {
    await lifecycleCoordinator.onShutdown();
    try {
      await content.close();
    } catch (_) {}
    try {
      downloadManager.close();
    } catch (_) {}
    try {
      updateService.close();
    } catch (_) {}
  }
}
