import 'package:flutter/foundation.dart';

import '../runtime/voice_pipeline.dart' show TtsSpeechRate;

/// The device system language as a language tag (e.g. `de-DE`), read from
/// the platform dispatcher. Captured once into [AppSettings.systemLang]
/// as an input for the language-pack suggestion; empty when the platform
/// reports nothing usable.
String detectSystemLanguage() {
  try {
    return PlatformDispatcher.instance.locale.toLanguageTag();
  } catch (_) {
    return '';
  }
}

/// Persisted app settings. Stored in `liveflow.db` table `app_settings`.
@immutable
class AppSettings {
  const AppSettings({
    this.lang = 'en',
    this.systemLang = '',
    this.themeMode = 'auto',
    this.fontScale = 'normal',
    this.speechRateFactor = TtsSpeechRate.defaultFactor,
    this.blindMode = false,
    this.captionsEnabled = true,
    this.seniorMode = false,
    this.readingRuler = false,
    this.showTransliteration = false,
    this.onboardingDone = false,
    this.activeModelId,
    this.cloudFallbackOptIn = false,
    this.manifestUrl =
        'https://raw.githubusercontent.com/FouaadAI/LiveFlow-Board/main/app/assets/data/liveflow_manifest.json',
    this.githubToken = '',
    this.quranAudioBaseUrl = '',
    this.quranAudioHashManifestUrl = '',
    this.lastUpdateCheck,
    this.lastManifestEtag,
  });

  final String lang;

  /// Device system language captured at first start (language tag, e.g.
  /// `de-DE`); an input for the language-pack suggestion, never an
  /// override of the user's chosen [lang]. Empty when never captured.
  final String systemLang;
  final String themeMode; // light | dark | auto | high_contrast
  final String fontScale; // normal | large | xl

  /// Global TTS speed factor (1.0 = neutral, smaller = slower). Applied to
  /// the shared TTS backend, so it covers every spoken output in the app.
  /// Defaults to [TtsSpeechRate.defaultFactor] (0.8 — noticeably slower
  /// than the OS default, which users found too fast in all languages).
  final double speechRateFactor;
  final bool blindMode;
  final bool captionsEnabled;

  /// Senior start screen: when on, the app starts on the reduced,
  /// extra-large senior home (medication confirm, emergency, daily
  /// routine, prayer times) instead of the full module grid — the
  /// Python core's senior mode as the app's start mode (change-set 8).
  final bool seniorMode;
  final bool readingRuler;

  /// Mushaf: show the per-ayah transliteration under the Arabic text.
  /// Only offered when transliteration data exists for the app language
  /// (the Mushaf checks `ContentRepository.hasTransliteration`); the
  /// flag itself is just the user's persisted choice.
  final bool showTransliteration;
  final bool onboardingDone;
  final String? activeModelId;
  final bool cloudFallbackOptIn;
  final String manifestUrl;

  /// Held in memory only (loaded from [TokenStore]); never persisted to
  /// SQLite by [toMap].
  final String githubToken;

  /// Comma/newline separated base URLs serving `quran/audio/...` files. Empty
  /// by default because assets-v1 ships no audio mirror.
  final String quranAudioBaseUrl;

  /// Optional URL of the SHA-256 hash manifest (`quran/afasy_manifest.json`).
  final String quranAudioHashManifestUrl;

  final String? lastUpdateCheck;
  final String? lastManifestEtag;

  static const themeModes = ['light', 'dark', 'auto', 'high_contrast'];
  static const fontScales = ['normal', 'large', 'xl'];

  double get fontScaleFactor => switch (fontScale) {
        'large' => 1.2,
        'xl' => 1.4,
        _ => 1.0,
      };

  /// True when at least one usable (http/https) Quran audio mirror base URL
  /// is configured. Mirrors the parsing rule of
  /// `QuranAudioService.configuredBaseUrls`, so UI gating and the download
  /// path agree on what "configured" means.
  bool get quranAudioMirrorConfigured => quranAudioBaseUrl
      .split(RegExp(r'[\s,]+'))
      .map((part) => part.trim())
      .any((part) => part.startsWith('http://') || part.startsWith('https://'));

  AppSettings copyWith({
    String? lang,
    String? systemLang,
    String? themeMode,
    String? fontScale,
    double? speechRateFactor,
    bool? blindMode,
    bool? captionsEnabled,
    bool? seniorMode,
    bool? readingRuler,
    bool? showTransliteration,
    bool? onboardingDone,
    Object? activeModelId = _unset,
    bool? cloudFallbackOptIn,
    String? manifestUrl,
    String? githubToken,
    String? quranAudioBaseUrl,
    String? quranAudioHashManifestUrl,
    Object? lastUpdateCheck = _unset,
    Object? lastManifestEtag = _unset,
  }) {
    return AppSettings(
      lang: lang ?? this.lang,
      systemLang: systemLang ?? this.systemLang,
      themeMode: themeMode ?? this.themeMode,
      fontScale: fontScale ?? this.fontScale,
      speechRateFactor: speechRateFactor == null
          ? this.speechRateFactor
          : TtsSpeechRate.clampFactor(speechRateFactor),
      blindMode: blindMode ?? this.blindMode,
      captionsEnabled: captionsEnabled ?? this.captionsEnabled,
      seniorMode: seniorMode ?? this.seniorMode,
      readingRuler: readingRuler ?? this.readingRuler,
      showTransliteration: showTransliteration ?? this.showTransliteration,
      onboardingDone: onboardingDone ?? this.onboardingDone,
      activeModelId: identical(activeModelId, _unset)
          ? this.activeModelId
          : activeModelId as String?,
      cloudFallbackOptIn: cloudFallbackOptIn ?? this.cloudFallbackOptIn,
      manifestUrl: manifestUrl ?? this.manifestUrl,
      githubToken: githubToken ?? this.githubToken,
      quranAudioBaseUrl: quranAudioBaseUrl ?? this.quranAudioBaseUrl,
      quranAudioHashManifestUrl:
          quranAudioHashManifestUrl ?? this.quranAudioHashManifestUrl,
      lastUpdateCheck: identical(lastUpdateCheck, _unset)
          ? this.lastUpdateCheck
          : lastUpdateCheck as String?,
      lastManifestEtag: identical(lastManifestEtag, _unset)
          ? this.lastManifestEtag
          : lastManifestEtag as String?,
    );
  }

  Map<String, String> toMap() => {
        'lang': lang,
        'system_lang': systemLang,
        'theme_mode': themeMode,
        'font_scale': fontScale,
        'speech_rate_factor': speechRateFactor.toString(),
        'blind_mode': blindMode.toString(),
        'captions_enabled': captionsEnabled.toString(),
        'senior_mode': seniorMode.toString(),
        'reading_ruler': readingRuler.toString(),
        'show_transliteration': showTransliteration.toString(),
        'onboarding_done': onboardingDone.toString(),
        'active_model_id': ?activeModelId,
        'cloud_fallback_opt_in': cloudFallbackOptIn.toString(),
        'manifest_url': manifestUrl,
        // The GitHub token is intentionally NOT persisted here; it lives in
        // the platform secure store (Android Keystore). `fromMap` still reads
        // a legacy `github_token` row once so bootstrap can migrate it.
        'quran_audio_base_url': quranAudioBaseUrl,
        'quran_audio_hash_manifest_url': quranAudioHashManifestUrl,
        'last_update_check': ?lastUpdateCheck,
        'last_manifest_etag': ?lastManifestEtag,
      };

  factory AppSettings.fromMap(Map<String, String> map) {
    bool flag(String key, bool fallback) {
      final raw = map[key];
      if (raw == null) return fallback;
      return raw == 'true' || raw == '1';
    }

    return AppSettings(
      lang: map['lang'] ?? 'en',
      systemLang: map['system_lang'] ?? '',
      themeMode: themeModes.contains(map['theme_mode'])
          ? map['theme_mode']!
          : 'auto',
      fontScale: fontScales.contains(map['font_scale'])
          ? map['font_scale']!
          : 'normal',
      speechRateFactor: TtsSpeechRate.clampFactor(
        double.tryParse(map['speech_rate_factor'] ?? '') ??
            TtsSpeechRate.defaultFactor,
      ),
      blindMode: flag('blind_mode', false),
      captionsEnabled: flag('captions_enabled', true),
      seniorMode: flag('senior_mode', false),
      readingRuler: flag('reading_ruler', false),
      showTransliteration: flag('show_transliteration', false),
      onboardingDone: flag('onboarding_done', false),
      activeModelId: map['active_model_id'],
      cloudFallbackOptIn: flag('cloud_fallback_opt_in', false),
      manifestUrl: map['manifest_url'] ?? const AppSettings().manifestUrl,
      githubToken: map['github_token'] ?? '',
      quranAudioBaseUrl: map['quran_audio_base_url'] ?? '',
      quranAudioHashManifestUrl: map['quran_audio_hash_manifest_url'] ?? '',
      lastUpdateCheck: map['last_update_check'],
      lastManifestEtag: map['last_manifest_etag'],
    );
  }

  static const Object _unset = Object();
}

abstract class SettingsStore {
  Future<Map<String, String>> loadAll();
  Future<void> putAll(Map<String, String> values);
}

class MemorySettingsStore implements SettingsStore {
  MemorySettingsStore([Map<String, String>? initial])
      : _values = {...?initial};

  final Map<String, String> _values;

  @override
  Future<Map<String, String>> loadAll() async => {..._values};

  @override
  Future<void> putAll(Map<String, String> values) async {
    _values
      ..clear()
      ..addAll(values);
  }
}

class SettingsController extends ChangeNotifier {
  SettingsController(this._store, {AppSettings? initial})
      : _value = initial ?? const AppSettings();

  final SettingsStore _store;
  AppSettings _value;

  AppSettings get value => _value;

  Future<void> load() async {
    final map = await _store.loadAll();
    _value = AppSettings.fromMap(map);
    notifyListeners();
  }

  Future<void> update(AppSettings next) async {
    _value = next;
    await _store.putAll(next.toMap());
    notifyListeners();
  }

  Future<void> setLanguage(String lang) => update(_value.copyWith(lang: lang));

  Future<void> setSystemLang(String lang) =>
      update(_value.copyWith(systemLang: lang));

  Future<void> setTheme(String theme) =>
      update(_value.copyWith(themeMode: theme));

  Future<void> setFontScale(String scale) =>
      update(_value.copyWith(fontScale: scale));

  Future<void> setSpeechRateFactor(double factor) =>
      update(_value.copyWith(speechRateFactor: factor));

  Future<void> setBlindMode(bool enabled) =>
      update(_value.copyWith(blindMode: enabled));

  Future<void> setCaptions(bool enabled) =>
      update(_value.copyWith(captionsEnabled: enabled));

  Future<void> setSeniorMode(bool enabled) =>
      update(_value.copyWith(seniorMode: enabled));

  Future<void> setReadingRuler(bool enabled) =>
      update(_value.copyWith(readingRuler: enabled));

  Future<void> setShowTransliteration(bool enabled) =>
      update(_value.copyWith(showTransliteration: enabled));

  Future<void> setCloudFallback(bool enabled) =>
      update(_value.copyWith(cloudFallbackOptIn: enabled));

  Future<void> setActiveModel(String? id) =>
      update(_value.copyWith(activeModelId: id));

  Future<void> completeOnboarding() =>
      update(_value.copyWith(onboardingDone: true));

  Future<void> reset() async {
    _value = const AppSettings();
    await _store.putAll(_value.toMap());
    notifyListeners();
  }
}
