import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart' as sqflite;

import '../audio/audio_playback_backend.dart';
import '../audio/audio_segment_cache.dart';
import '../audio/audio_recorder.dart';
import '../audio/mushaf_audio_controller.dart';
import '../audio/quran_audio_service.dart';
import '../db/app_database.dart';
import '../db/content_repository.dart';
import '../daemon/daemon_supervisor.dart';
import '../device/device_probe.dart';
import '../download/background_downloads.dart';
import '../download/download_manager.dart';
import '../download/pack_installer.dart';
import '../download/pack_manifest.dart';
import '../i18n/i18n.dart';
import '../i18n/language_coverage.dart';
import '../lifecycle/lifecycle_coordinator.dart';
import '../models/model_compatibility.dart';
import '../models/model_registry.dart';
import '../runtime/fast_router.dart';
import '../runtime/chat_engine.dart';
import '../runtime/intent_executor.dart';
import '../runtime/model_lifecycle_manager.dart';
import '../runtime/native_ai_bridge.dart';
import '../runtime/piper_tts.dart';
import '../runtime/resource_arbiter.dart';
import '../runtime/voice_pipeline.dart';
import '../runtime/whisper_stt.dart';
import '../settings/app_settings.dart';
import '../settings/token_store.dart';
import '../update/update_engine.dart';
import 'accessibility.dart';
import 'alert_planner.dart';
import 'chat_history.dart';
import 'guest_session.dart';
import 'kids_lock.dart';
import 'intent_actions.dart';
import 'notification_scheduler.dart';
import 'panic_stop.dart';
import 'prayer_service.dart';
import 'currency_rates.dart';
import 'qibla.dart';
import 'weather.dart';
import 'senior_mode.dart';
import 'step_session.dart';
import 'timer_service.dart';
import 'user_backup.dart';

class StorageUsage {
  const StorageUsage({
    required this.packsMb,
    required this.databaseMb,
    required this.cacheMb,
    required this.freeMb,
    required this.totalMb,
    this.audioCacheMb = 0,
  });

  final double packsMb;
  final double databaseMb;
  final double cacheMb;
  final double freeMb;
  final double totalMb;

  /// Mirror-downloaded Quran audio segments held in the LRU cache
  /// (Phase 2) — counted separately from [packsMb] so a segment is
  /// never double-counted as both pack content and cache.
  final double audioCacheMb;

  double get usedMb => packsMb + databaseMb + cacheMb + audioCacheMb;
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
/// Outcome of a batch install ([AppServices.installPacks]): the packs
/// that installed cleanly and, per failed pack, the error message.
/// Successful installs stay installed — a batch is not a transaction.
class BatchInstallResult {
  const BatchInstallResult({required this.installed, required this.failures});

  final List<String> installed;
  final Map<String, String> failures;

  bool get allOk => failures.isEmpty;
}

class AppServices {
  AppServices._({
    required this.dataRoot,
    required this.i18n,
    required this.settingsController,
    required this.db,
    required this.content,
    required sqflite.DatabaseFactory? dbFactory,
    required this.deviceProbe,
    required this.dialer,
    required this.compass,
    required this.weatherPort,
    required this.exchangeRatePort,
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
    required this.tokenStore,
    required this.backgroundDownloads,
    required this.audioService,
    required this.audioCache,
    required this.audioBackend,
    required this.mushafPlayer,
    required this.guestSession,
    required this.kidsLock,
    required this.stepSessions,
    required this.notifications,
    required this.scheduler,
    required this.timers,
    required this.captions,
    required this.announcer,
    required this.backup,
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

  /// System-dialer opener for the emergency contact (A7).
  final PhoneDialer dialer;

  /// Location + compass port for the Qibla compass (Phase 4).
  final CompassPort compass;

  /// Current-conditions port for the optional briefing weather
  /// (Phase 4; only ever called while the user enabled the widget).
  final WeatherPort weatherPort;

  /// Reference-rate port for the calculator's explicit refresh tap
  /// (Phase 4; only ever called from that tap).
  final ExchangeRatePort exchangeRatePort;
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
  final TokenStore tokenStore;
  final BackgroundDownloads backgroundDownloads;
  final QuranAudioService audioService;

  /// LRU cache over mirror-downloaded audio segments (Phase 2): the
  /// same instance the audio service records accesses into, exposed
  /// for the storage screen's accounting.
  final AudioSegmentCache audioCache;
  final AudioPlaybackBackend audioBackend;
  final MushafAudioController mushafPlayer;

  /// Guest-mode app-shell session lock (persisted, PIN-gated exit).
  /// Restored in [bootstrap] so a restart during guest mode stays locked.
  final GuestSessionController guestSession;

  /// Parent lock for the kids area (A9): salted PIN + session flag.
  final KidsLockController kidsLock;

  /// Registry of the currently open step-wise session (health routine /
  /// recipe cook mode) for the voice executor's step intents.
  final StepSessionControls stepSessions;

  /// Notification delivery backend (OS-level, scheduler change-set).
  final NotificationBackend notifications;

  /// The planner state for all scheduled alerts (prayer, medication,
  /// calendar, timers): persisted, with honest capability flags.
  final ReminderScheduler scheduler;

  /// Voice countdown + sleep timer state (display mirror + effects).
  final TimerService timers;

  /// Live-caption bar state: the text currently being spoken (or
  /// recited), mirrored while `captionsEnabled` is on (change-set 8).
  final CaptionController captions;

  /// Blind-first spoken confirmations for central actions; a no-op
  /// while `blindMode` is off (change-set 8).
  final BlindAnnouncer announcer;

  /// User-data backup (export/import of the user DB, change-set 8).
  final UserBackupService backup;

  /// Windows-desktop daemon supervisor (desktop expansion, Phase 1).
  /// Null on Android, in tests, and until the Windows desktop shell
  /// assigns it — the daemon exists only as the shell's companion, and
  /// the app core never depends on it being present.
  DaemonSupervisor? daemonSupervisor;

  /// Last error seen while deriving alert plans, if any. Planning is
  /// best-effort infrastructure: a failure degrades to "no alerts
  /// planned" (visible in the prayer screen), never to a broken app.
  Object? lastScheduleRefreshError;

  /// Cached per-language coverage (Phase 1 badges). Computed lazily
  /// from the content databases; invalidated whenever the content is
  /// re-opened ([refreshContent]), so a freshly installed language
  /// pack shows up in the pickers without an app restart.
  Future<Map<String, LanguageCoverage>>? _languageCoverage;

  /// UI-registered navigator for the voice executor. The home screen
  /// registers its adapter while it is alive and clears it on dispose;
  /// null means voice navigation answers honestly "not available".
  IntentNavigator? intentNavigator;

  /// The voice intent executor (wired to [voicePipeline] in [bootstrap]).
  late final IntentExecutor intentExecutor;

  /// The currently active LLM as a streaming resource, or null when no
  /// model is active. This is the same instance the voice pipeline uses
  /// for its one-shot answers.
  StreamingLlmResource? get activeChatLlm {
    final llm = voicePipeline.llm;
    return llm is StreamingLlmResource ? llm : null;
  }

  bool get hasActiveChatModel => activeChatLlm != null;

  /// The local-model chat engine (history persisted in the user DB).
  /// Created lazily; its generator resolves the active model per turn
  /// and re-activates it through the arbiter, exactly like the voice
  /// pipeline's LLM path.
  late final ChatEngine chatEngine = ChatEngine(
    generator: ResourceChatGenerator(
      resourceProvider: () => activeChatLlm,
      activate: (resource) => lifecycle.activate(resource),
    ),
    store: DbChatHistoryStore(db),
  );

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
    PhoneDialer? dialer,
    CompassPort? compass,
    WeatherPort? weatherPort,
    ExchangeRatePort? exchangeRatePort,
    DownloadManager? downloadManager,
    UpdateService? updateService,
    TtsBackend? tts,
    SttBackend? stt,
    AssetBundle? bundle,
    bool enableWal = true,
    bool restoreActiveModel = true,
    TokenStore? tokenStore,
    BackgroundDownloads? backgroundDownloads,
    AudioPlaybackBackend? audioBackend,
    bool positionPolling = true,
    NotificationBackend? notificationBackend,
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
    final tokens = tokenStore ?? SecureTokenStore();
    final settingsController = SettingsController(DbSettingsStore(db));
    await settingsController.load();
    // Capture the device system language once (input for the language-pack
    // suggestion). It never overrides the user's chosen language.
    if (settingsController.value.systemLang.isEmpty) {
      final systemLang = detectSystemLanguage();
      if (systemLang.isNotEmpty) {
        await settingsController.setSystemLang(systemLang);
      }
    }

    final guestSession = GuestSessionController(
      read: db.getUpdateState,
      write: db.setUpdateState,
    );
    await guestSession.restore();
    final kidsLock = KidsLockController(
      read: db.getUpdateState,
      write: db.setUpdateState,
    );
    await kidsLock.restore();
    await _migrateGithubToken(settingsController, tokens);

    final content = await ContentRepository.open(
      contentDir: p.join(dataRoot, 'databases'),
      factory: dbFactory,
    );

    final probe = deviceProbe ?? MethodChannelDeviceProbe();
    final specs = await probe.read();

    final downloads = downloadManager ?? DownloadManager();
    final updates = updateService ?? UpdateService();
    final arbiter = ResourceArbiter();
    final lifecycle = ModelLifecycleManager(arbiter);
    // One native bridge shared by the speech composites below (same
    // method channel; the resource classes keep their own state).
    final aiBridge = NativeAiBridge();
    // One shared text-to-speech service for the whole app: the local
    // Piper voice from the installed voice pack when it can serve, the
    // device voice as the honest fallback. Tests inject their own
    // backend and skip the composite entirely.
    final TtsBackend ttsBackend;
    if (tts != null) {
      ttsBackend = tts;
    } else {
      final piperBackend = PiperTtsBackend(
        voiceLocator: PiperVoiceLocator(dataRoot),
        synthesizerFactory: (voicePath) => NativeTtsResource(
          id: 'voice.piper',
          voicePath: voicePath,
          bridge: aiBridge,
        ),
        player: PlatformAudioPlaybackBackend(
          channel: const MethodChannel('com.fouaadai.liveflow/tts_audio'),
        ),
        langProvider: () => settingsController.value.lang,
        activate: (resource) => lifecycle.activate(resource),
        synthDir: () async {
          final dir = Directory(p.join(dataRoot, '.staging', 'tts'));
          await dir.create(recursive: true);
          return dir;
        },
        nativeProbe: () async {
          final status = await aiBridge.runtimeStatus();
          return status['piper'] == true;
        },
      );
      ttsBackend = CompositeTtsBackend(
        primary: piperBackend,
        fallback: FlutterTtsBackend(),
        // Per-language engine choice (Phase 1): the composite reads
        // the persisted overrides live on every utterance, so a change
        // in the settings takes effect without a re-wiring.
        langProvider: () => settingsController.value.lang,
        preferenceProvider: (lang) => ttsEngineOverrideFor(
          lang,
          settingsController.value.ttsEngineOverrides,
        ),
      );
    }
    // The shared backend speaks for the whole app: push the persisted
    // global speech-rate factor into it so every TTS path (Kids, Reader,
    // Diary, Senior, Emergency, Mushaf, voice answers) uses the same,
    // deliberately slower tempo.
    ttsBackend.setRateFactor(settingsController.value.speechRateFactor);
    // Live captions (change-set 8): the shared backend reports its
    // utterance boundaries; while captions are enabled, the spoken text
    // is mirrored into the caption bar — the Python core's
    // VisualAlertEngine wrapping announce(), on the app's TTS path.
    final captions = CaptionController();
    if (ttsBackend is TtsUtteranceReporter) {
      final reporter = ttsBackend as TtsUtteranceReporter;
      reporter.onSpeakStart = (text) {
        if (settingsController.value.captionsEnabled) {
          captions.show(text, source: CaptionSource.speech);
        }
      };
      reporter.onSpeakEnd = captions.clearSpeech;
    }
    // Blind-first spoken confirmations (change-set 8), gated on the
    // persisted blindMode flag at call time.
    final announcer = BlindAnnouncer(
      tts: ttsBackend,
      enabled: () => settingsController.value.blindMode,
      lang: () => settingsController.value.lang,
    );
    // One shared speech-to-text service for the whole app (voice sheet,
    // Scribe dictation, chat input): the local Whisper model when its
    // pack is installed, the device recognizer as the honest fallback.
    // Tests inject their own backend and skip the composite entirely.
    final SttBackend sttBackend;
    if (stt != null) {
      sttBackend = stt;
    } else {
      final whisperBackend = WhisperSttBackend(
        modelLocator: WhisperModelLocator(dataRoot),
        transcriberFactory: (modelPath) => NativeSttResource(
          id: 'model.whisper',
          modelPath: modelPath,
          bridge: aiBridge,
        ),
        recorder: PlatformAudioRecorder(),
        langProvider: () => settingsController.value.lang,
        activate: (resource) => lifecycle.activate(resource),
        releaseResource: () => arbiter.release(ResourceKind.stt),
        recordingsDir: () async {
          final dir = Directory(p.join(dataRoot, '.staging', 'stt'));
          await dir.create(recursive: true);
          return dir;
        },
        nativeProbe: () async {
          final status = await aiBridge.runtimeStatus();
          return status['whisper'] == true;
        },
      );
      sttBackend = CompositeSttBackend(
        primary: whisperBackend,
        fallback: SpeechToTextBackend(),
      );
    }

    PackManifest? remoteManifest;
    final cachedManifest = await db.getUpdateState('remote_manifest');
    if (cachedManifest != null && cachedManifest.isNotEmpty) {
      try {
        remoteManifest = PackManifest.parse(cachedManifest);
      } catch (_) {
        remoteManifest = null;
      }
    }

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
      lang: settingsController.value.lang,
    );

    final backgroundDownloadsBackend =
        backgroundDownloads ?? PlatformBackgroundDownloads();
    final audioCache = AudioSegmentCache(
      dataRoot: dataRoot,
      packOwnedPaths: () => services.packOwnedAudioPaths(),
    );
    final quranAudio = QuranAudioService(
      dataRoot: dataRoot,
      contentProvider: () => services.content,
      downloadManager: downloads,
      settingsProvider: () => services.settings,
      headersProvider: () => services.authHeaders(),
      cache: audioCache,
    );
    final playbackBackend = audioBackend ?? PlatformAudioPlaybackBackend();
    final player = MushafAudioController(
      contentProvider: () => services.content,
      audioService: quranAudio,
      backend: playbackBackend,
      ttsFallback: (text, {lang}) => ttsBackend.speak(text, lang: lang),
      positionPolling: positionPolling,
    );

    // Scheduler infrastructure (prayer alerts, medication/calendar
    // reminders, voice timers). The backend is injectable so tests run
    // without a platform; the production backend is the local
    // notifications plugin — AlarmManager delivery, fully on-device.
    final notifications = notificationBackend ??
        PluginNotificationBackend(
          alertsChannelName: i18n.resolve(
            'scheduler.channel_alerts',
            settingsController.value.lang,
          ),
          silentChannelName: i18n.resolve(
            'scheduler.channel_silent',
            settingsController.value.lang,
          ),
        );
    final scheduler = ReminderScheduler(
      backend: notifications,
      read: db.getUpdateState,
      write: db.setUpdateState,
    );
    final timers = TimerService(
      scheduler: scheduler,
      readState: db.getUpdateState,
      writeState: db.setUpdateState,
      onSleepExpired: () async {
        // The sleep timer's one job: stop whatever is playing
        // (recitation and read-aloud), nothing else.
        await player.stop();
        await ttsBackend.stop();
      },
    );

    final sessionId = 'session-${DateTime.now().toUtc().millisecondsSinceEpoch}';
    final coordinator = LifecycleCoordinator(
      db: db,
      lifecycle: lifecycle,
      sessionId: sessionId,
      stopWorkers: [() => player.stop()],
    );

    services = AppServices._(
      dataRoot: dataRoot,
      i18n: i18n,
      settingsController: settingsController,
      db: db,
      content: content,
      dbFactory: dbFactory,
      deviceProbe: probe,
      dialer: dialer ?? MethodChannelPhoneDialer(),
      compass: compass ?? MethodChannelCompassPort(),
      weatherPort: weatherPort ?? OpenMeteoWeatherPort(),
      exchangeRatePort: exchangeRatePort ?? EcbExchangeRatePort(),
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
      tokenStore: tokens,
      backgroundDownloads: backgroundDownloadsBackend,
      audioService: quranAudio,
      audioCache: audioCache,
      audioBackend: playbackBackend,
      mushafPlayer: player,
      guestSession: guestSession,
      kidsLock: kidsLock,
      stepSessions: StepSessionControls(),
      notifications: notifications,
      scheduler: scheduler,
      timers: timers,
      captions: captions,
      announcer: announcer,
      backup: UserBackupService(db),
      bundledManifest: bundledManifest,
      remoteManifest: remoteManifest,
      sessionId: sessionId,
    );
    services.lifecycleCoordinator.addStopWorker(() => ttsBackend.stop());
    services.lifecycleCoordinator.addStopWorker(() => sttBackend.stop());

    // Voice intent execution: the router's answers become real actions.
    // The navigator is registered later by the home screen (UI port);
    // until then navigation intents answer honestly.
    final executor = IntentExecutor(
      actions: AppIntentActions(services),
      stepSessions: services.stepSessions,
      navigatorProvider: () => services.intentNavigator,
    );
    services.intentExecutor = executor;
    voicePipeline.executor = executor;
    voicePipeline.resolver = (key, lang, args) =>
        services.i18n.resolve(key, lang, args: args);

    // Scheduler start-up: restore the persisted plan, re-adopt timer
    // state and derive fresh plans from the current data. Every step
    // degrades honestly (degraded scheduler state) instead of failing
    // the bootstrap — an app that starts without alerts beats an app
    // that does not start.
    await scheduler.initialize();
    if (scheduler.isInitialized) {
      try {
        await timers.restore();
      } catch (_) {
        // Timer display state is a mirror; the alert plan is intact.
      }
      await services.refreshScheduledAlerts();
    }

    if (restoreActiveModel) {
      await services._restoreActiveModel();
    }
    return services;
  }

  /// Moves a legacy plaintext `github_token` row out of SQLite into [tokens]
  /// (Android Keystore) and loads the current token into memory.
  static Future<void> _migrateGithubToken(
    SettingsController controller,
    TokenStore tokens,
  ) async {
    final legacy = controller.value.githubToken.trim();
    String stored = '';
    try {
      stored = (await tokens.read()).trim();
    } catch (_) {}
    if (legacy.isEmpty && stored.isEmpty) return;
    var token = stored;
    if (legacy.isNotEmpty && stored.isEmpty) {
      try {
        await tokens.write(legacy);
      } catch (_) {}
      token = legacy;
    }
    // The token is not part of `AppSettings.toMap()`, so this update also
    // removes the legacy `github_token` row from `app_settings`.
    await controller.update(controller.value.copyWith(githubToken: token));
  }

  /// True when the token is protected by the platform secure store (Android
  /// Keystore). False for in-memory fallbacks in tests/desktops.
  bool get tokenStoredSecurely => tokenStore.isSecure;

  /// Writes or clears the GitHub token in [tokenStore]; SQLite never sees it.
  Future<void> setGithubToken(String token) async {
    final trimmed = token.trim();
    if (trimmed.isEmpty) {
      await tokenStore.clear();
    } else {
      await tokenStore.write(trimmed);
    }
    await settingsController.update(
      settingsController.value.copyWith(githubToken: trimmed),
    );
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
    _languageCoverage = null;
  }

  /// Per-language content coverage for the language pickers' badges
  /// (Phase 1): derived from the device's real data — the i18n bundle
  /// and the content databases — and cached until the content changes.
  Future<Map<String, LanguageCoverage>> languageCoverage() {
    return _languageCoverage ??= computeLanguageCoverage(
      languages: i18n.languages,
      uiLanguages: i18n.languages.toSet(),
      content: content,
    );
  }

  Future<Map<String, String>> installedVersions() async {
    final rows = await db.listInstalledPacks();
    return {
      for (final row in rows) row['pack_id'] as String: row['version'] as String,
    };
  }

  /// Manifest target paths owned by installed packs (archive members
  /// and direct files). The audio segment cache treats exactly these
  /// paths as pack property: an installed archive pack's recitation
  /// files are never evicted as "cache", whatever their access times.
  Future<Set<String>> packOwnedAudioPaths() async {
    final rows = await db.listInstalledPacks();
    final owned = <String>{};
    for (final row in rows) {
      final packId = row['pack_id'] as String?;
      if (packId == null) continue;
      final pack = _packFromRow(row) ?? manifest.packById(packId);
      if (pack == null) continue;
      for (final archive in pack.archives) {
        for (final member in archive.members) {
          owned.add(member.targetPath.replaceAll('\\', '/'));
        }
      }
      for (final file in pack.files) {
        owned.add(file.targetPath.replaceAll('\\', '/'));
      }
    }
    return owned;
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
        quranAudioMirrorConfigured: current.quranAudioMirrorConfigured,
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
    await backgroundDownloads.begin(
      title: 'Downloading ${pack.titleFor(settings.lang)}',
      text: '${pack.id} ${pack.version}',
    );
    try {
      final PackInstallResult result;
      if (pack.audio != null) {
        for (final required in pack.requires) {
          if (!ids.contains(required)) {
            throw PackInstallException('Pack ${pack.id} requires $required');
          }
        }
        onProgress?.call(InstallProgress(
          stage: InstallStage.checking,
          packId: pack.id,
        ));
        final audioResult = await audioService.installPack(
          pack,
          control: control,
          onProgress: (progress) {
            backgroundDownloads.update(
              text: '${pack.titleFor(settings.lang)}: ${progress.percent}%',
              progressPercent: progress.percent,
            );
            onProgress?.call(InstallProgress(
              stage: InstallStage.downloading,
              packId: pack.id,
              partName: progress.fileRelPath,
              downloadedBytes: progress.downloadedBytes,
              totalBytes: progress.totalBytes,
            ));
          },
        );
        result = PackInstallResult(
          packId: pack.id,
          version: pack.version,
          targets: audioResult.targets,
          totalBytes: audioResult.totalBytes,
          downloadedBytes: audioResult.downloadedBytes,
        );
        onProgress?.call(InstallProgress(
          stage: InstallStage.done,
          packId: pack.id,
          downloadedBytes: audioResult.downloadedBytes,
          totalBytes: audioResult.totalBytes,
        ));
      } else {
        result = await installer.install(
          pack,
          control: control,
          onProgress: (progress) {
            backgroundDownloads.update(
              text: '${pack.titleFor(settings.lang)}: ${progress.stage.name}',
              progressPercent: (progress.fraction * 100).floor(),
            );
            onProgress?.call(progress);
          },
          installedPackIds: ids,
        );
      }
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
    } finally {
      await backgroundDownloads.end();
    }
  }

  /// Ids of installed packs whose `requires` list contains [packId]
  /// (reverse dependencies — e.g. `quran.ar` requires `db.content`).
  Future<List<String>> packsRequiring(String packId) async {
    final rows = await db.listInstalledPacks();
    final dependents = <String>[];
    for (final row in rows) {
      final id = row['pack_id'] as String?;
      if (id == null || id == packId) continue;
      final pack = _packFromRow(row) ?? manifest.packById(id);
      if (pack != null && pack.requires.contains(packId)) {
        dependents.add(id);
      }
    }
    return dependents..sort();
  }

  /// Installs [packs] sequentially — the batch path behind the
  /// language-pack multi-select. A failure is collected and reported for
  /// its pack; the rest of the batch still runs.
  Future<BatchInstallResult> installPacks(
    List<Pack> packs, {
    DownloadControl? control,
    void Function(Pack pack, InstallProgress progress)? onProgress,
  }) async {
    final installed = <String>[];
    final failures = <String, String>{};
    for (final pack in packs) {
      try {
        await installPack(
          pack,
          control: control,
          onProgress: onProgress == null
              ? null
              : (progress) => onProgress(pack, progress),
        );
        installed.add(pack.id);
      } catch (error) {
        failures[pack.id] = '$error';
      }
    }
    return BatchInstallResult(installed: installed, failures: failures);
  }

  Future<void> deletePack(String packId) async {
    // Reverse-dependency guard: a pack that other installed packs
    // require (language packs require `db.content`) must not be removed
    // from under them.
    final dependents = await packsRequiring(packId);
    if (dependents.isNotEmpty) {
      throw PackInstallException(
        'Pack $packId is required by ${dependents.join(', ')}',
      );
    }
    final row = await db.getInstalledPack(packId);
    final pack = _packFromRow(row) ?? manifest.packById(packId);
    final isDatabase = pack?.type == 'database' || row?['channel'] == 'databases';
    // Release read-only content DB handles first so their files can be
    // deleted on every platform (Windows keeps open files locked).
    if (isDatabase) await content.close();
    if (pack != null) {
      if (pack.audio != null) {
        await audioService.removePackFiles(pack);
      } else {
        await installer.removePackFiles(pack);
      }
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

  /// Downloads a direct-download model ([ModelSpec.isDirectDownload]) into
  /// `models/llm/`, verified against the registry SHA-256. The download
  /// manager resumes an interrupted `.part` file and skips the network
  /// entirely when the verified file is already in place. The registry's
  /// `file_size_mb` is a rounded planning value, so the byte-exact hash —
  /// not a derived size — is the verification anchor.
  Future<DownloadResult> downloadModel(
    ModelSpec model, {
    DownloadControl? control,
    void Function(DownloadProgress progress)? onProgress,
  }) async {
    if (!model.isDirectDownload) {
      throw StateError(
        'Model ${model.id} is delivered by pack ${model.packId}, not directly',
      );
    }
    final destination = p.join(dataRoot, 'models', 'llm', model.fileName);
    await backgroundDownloads.begin(
      title: 'Downloading ${model.name}',
      text: model.id,
    );
    try {
      final result = await downloadManager.download(
        urls: model.downloadUrls,
        destination: destination,
        expectedSha256: model.sha256,
        control: control,
        onProgress: (progress) {
          backgroundDownloads.update(
            text: '${model.name}: ${progress.percent}%',
            progressPercent: progress.percent,
          );
          onProgress?.call(progress);
        },
      );
      await db.recordRuntimeEvent('model.downloaded', model.id);
      return result;
    } finally {
      await backgroundDownloads.end();
    }
  }

  /// Removes the `.part` file of a paused or interrupted model download, so
  /// a discarded download does not resume later by accident.
  Future<void> discardModelDownload(ModelSpec model) async {
    final destination = p.join(dataRoot, 'models', 'llm', model.fileName);
    final part = File(DownloadManager.partPathFor(destination));
    if (part.existsSync()) {
      await part.delete();
    }
  }

  Future<void> activateModel(ModelSpec model) async {
    final compat = compatibility.evaluate(model, deviceSpecs);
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
      ctx: compatibility.selectCtx(model, deviceSpecs),
      family: model.family,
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
        ctx: compatibility.selectCtx(model, deviceSpecs),
        family: model.family,
      );
      await lifecycle.activate(resource);
      voicePipeline.llm = resource;
    } catch (error) {
      voicePipeline.llm = null;
      await db.recordRuntimeEvent('model.restore_failed', '$error');
    }
  }

  Future<void> onModuleChanged(String moduleId) async {
    // Leaving the Mushaf module stops recitation immediately; the arbiter then
    // releases whatever the new module does not need.
    if (moduleId != 'mushaf') {
      await mushafPlayer.stop();
    }
    await lifecycle.onModuleChanged(moduleId);
  }

  /// "Stop everything" sweep: TTS, STT and media playback (Mushaf player
  /// + raw audio backend) through the idempotent [PanicStop] registry —
  /// the same registrations the emergency screen uses. A fresh registry
  /// per call (exactly like the emergency screen), so a repeated panic
  /// command sweeps again instead of reporting a stale "already done".
  Future<PanicStopReport> panicStopAll() async {
    final panic = PanicStop()
      ..registerTts(() => tts.stop())
      ..register('stt', () => stt.stop())
      ..registerMediaPlayer(() async {
        await mushafPlayer.stop();
        await audioBackend.stop();
      });
    // Desktop expansion (privacy rules D4): on Windows the daemon is a
    // PanicStop component too — a panic command stops it (and with it,
    // from Phase 2 on, every vision lane) like any other component.
    // panicStop() cuts the lanes first (immediate lane-level stop) and
    // then runs the full clean daemon shutdown.
    final supervisor = daemonSupervisor;
    if (supervisor != null) {
      panic.register('daemon', supervisor.panicStop);
    }
    return panic.stopAll();
  }

  /// The effective prayer settings with the one precedence used
  /// everywhere (prayer screen, voice `prayer_times`, alert planning):
  /// user settings (update-state KV) > content-DB `prayer_settings`
  /// snapshot > app defaults.
  Future<EffectivePrayerSettings> resolvePrayerSettings() async {
    PrayerSettingsSnapshot? contentRow;
    try {
      contentRow = await content.getPrayerSettings();
    } catch (_) {
      contentRow = null;
    }
    UserPrayerSettings? user;
    final stored = await db.getUpdateState('prayer.settings');
    if (stored != null && stored.isNotEmpty) {
      user = UserPrayerSettings.tryParse(stored);
    }
    return EffectivePrayerSettings.resolve(content: contentRow, user: user);
  }

  /// Re-derives every derived alert plan (prayer, medication, calendar)
  /// from the current data and hands it to the [scheduler]. Called at
  /// bootstrap and after every mutation that changes the inputs
  /// (prayer settings saved, medication added/confirmed, calendar
  /// event added). Best-effort: failures are recorded in
  /// [lastScheduleRefreshError] and leave the previous plan untouched
  /// in the scheduler's records where the derivation itself failed.
  Future<void> refreshScheduledAlerts() async {
    if (!scheduler.isInitialized) return;
    try {
      final lang = settings.lang;
      final now = DateTime.now();
      final effective = await resolvePrayerSettings();
      await scheduler.replaceDerived(
        'prayer',
        PrayerAlertPlanner.plan(
          service: const PrayerService(),
          settings: effective,
          now: now,
          tzOffsetHours: now.timeZoneOffset.inMinutes / 60.0,
          titleFor: (name) => i18n.resolve('prayer.$name', lang),
          bodyFor: (name, times) => times.clockForLang(name, lang),
        ),
      );

      final senior = SeniorModeService(
        read: db.getUpdateState,
        write: db.setUpdateState,
      );
      await senior.load();
      await scheduler.replaceDerived(
        'medication',
        MedicationAlertPlanner.plan(
          medications: senior.medications,
          now: now,
          title: i18n.resolve('scheduler.med_title', lang),
          bodyFor: (name) =>
              i18n.resolve('scheduler.med_body', lang, args: {'name': name}),
        ),
      );

      final events = await db.listUpcomingEvents(limit: 50);
      await scheduler.replaceDerived(
        'calendar',
        CalendarAlertPlanner.plan(
          events: events,
          now: now,
          title: i18n.resolve('scheduler.event_reminder', lang),
          bodyFor: (title, startAt) => i18n.resolve(
            'scheduler.event_body',
            lang,
            args: {
              'title': title,
              'time':
                  '${startAt.hour.toString().padLeft(2, '0')}:${startAt.minute.toString().padLeft(2, '0')}',
            },
          ),
        ),
      );
      lastScheduleRefreshError = null;
    } catch (error) {
      lastScheduleRefreshError = error;
    }
  }

  Future<void> syncVoiceSettings() async {
    voicePipeline.lang = settings.lang;
    tts.setRateFactor(settings.speechRateFactor);
  }

  /// Blind-first spoken confirmation of a central action (change-set
  /// 8). A strict no-op while blind mode is off, so call sites never
  /// branch on the setting; [force] is for the blind-mode toggle
  /// itself, whose on/off confirmations must be heard either way.
  Future<void> announceBlind(String text, {bool force = false}) =>
      announcer.announce(text, force: force);

  /// Publishes a recitation caption (the ayah currently being played),
  /// honoring the persisted captions switch. Speech captions do not go
  /// through here — they are wired to the TTS backend's utterance
  /// callbacks in [bootstrap].
  void showRecitationCaption(String text) {
    if (!settings.captionsEnabled) return;
    captions.show(text, source: CaptionSource.recitation);
  }

  /// Ends the recitation caption (playback stopped / screen left).
  void clearRecitationCaption() =>
      captions.clearSource(CaptionSource.recitation);

  /// Builds the user-data backup file (ZIP bytes) for saving/sharing.
  Future<Uint8List> exportUserBackup() => backup.buildArchive();

  /// Verifies a backup file and reports its content, without changing
  /// anything. Throws [BackupException] with the precise reason.
  BackupInspection inspectUserBackup(Uint8List bytes) =>
      backup.inspect(bytes);

  /// Imports a verified backup (merge or replace — see
  /// [UserBackupService]) and then re-reads everything the import may
  /// have changed: settings, the guest-session lock state and the
  /// derived alert plans (prayer/medication/calendar).
  Future<BackupImportReport> importUserBackup(
    Uint8List bytes,
    BackupImportMode mode,
  ) async {
    final report = await backup.import(bytes, mode: mode);
    await settingsController.load();
    await syncVoiceSettings();
    await guestSession.restore();
    await kidsLock.restore();
    await refreshScheduledAlerts();
    return report;
  }

  Future<StorageUsage> storageUsage() async {
    final installedRows = await db.listInstalledPacks();
    final audioCacheBytes = (await audioCache.usage()).totalBytes;
    var packBytes = 0;
    for (final row in installedRows) {
      final packId = row['pack_id'] as String;
      final pack = _packFromRow(row) ?? manifest.packById(packId);
      if (pack == null) continue;
      if (pack.audio != null) {
        // Descriptor (lazy) audio pack: its directory holds the
        // mirror-downloaded segments, which the audio cache accounts
        // separately — count only the remainder here so no byte is
        // reported twice.
        final reciter = pack.audio!.reciterId;
        final dirBytes = _directorySize(
          Directory(p.join(dataRoot, 'quran', 'audio', reciter)),
        );
        final cacheBytes =
            (await audioCache.usage(reciterId: reciter)).totalBytes;
        packBytes += dirBytes > cacheBytes ? dirBytes - cacheBytes : 0;
        continue;
      }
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
      audioCacheMb: audioCacheBytes / mb,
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
    captions.clear();
    guestSession.dispose();
    kidsLock.dispose();
    await lifecycleCoordinator.onShutdown();
    try {
      await audioBackend.dispose();
    } catch (_) {}
    try {
      mushafPlayer.dispose();
    } catch (_) {}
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
