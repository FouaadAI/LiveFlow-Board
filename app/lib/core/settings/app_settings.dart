import 'dart:convert';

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
    this.ttsEngineOverrides = const {},
    this.blindMode = false,
    this.captionsEnabled = true,
    this.weatherEnabled = false,
    this.seniorMode = false,
    this.readingRuler = false,
    this.readingRulerPosition = 40,
    this.readingRulerDim = true,
    this.lowStimulusMode = false,
    this.showTransliteration = false,
    this.onboardingDone = false,
    this.activeModelId,
    this.manifestUrl =
        'https://raw.githubusercontent.com/FouaadAI/LiveFlow-Board/main/app/assets/data/liveflow_manifest.json',
    this.githubToken = '',
    this.quranAudioBaseUrl = '',
    this.quranAudioHashManifestUrl = '',
    this.audioCacheLimitMb = defaultAudioCacheLimitMb,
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

  /// Per-language speech-engine choice (Phase 1): language code ->
  /// `piper` (offline voice first) or `device` (device voice always).
  /// Only languages the user explicitly chose appear here; absence
  /// means the default (offline voice first, where it can serve).
  /// Languages without a pack voice (hr/ms) and the pinned languages
  /// (ja/zh, phonemizer dictionary not bundled) never gain an entry —
  /// the settings UI offers no choice for them and the composite
  /// resolves them to the device voice regardless.
  final Map<String, String> ttsEngineOverrides;
  final bool blindMode;
  final bool captionsEnabled;

  /// Optional weather line in the morning briefing (Phase 4). OFF by
  /// default: while off, the app makes NO weather request at all.
  /// While on, the briefing fetches the current conditions for the
  /// prayer-location coordinates from Open-Meteo (keyless), caches
  /// them with a timestamp, and shows the value WITH its age; offline
  /// or failed fetches show the last cached value with its age or an
  /// honest "unavailable" line — never an invented value.
  final bool weatherEnabled;

  /// Senior start screen: when on, the app starts on the reduced,
  /// extra-large senior home (medication confirm, emergency, daily
  /// routine, prayer times) instead of the full module grid — the
  /// Python core's senior mode as the app's start mode (change-set 8).
  final bool seniorMode;
  final bool readingRuler;

  /// Reading-ruler band position in percent of the screen height
  /// (0–100, kept in 5-% steps — the Python reading_ruler module's
  /// clamp). The band is centered on this position.
  final int readingRulerPosition;

  /// Reading ruler: dim everything outside the band (the core spec's
  /// "Umfeld-Abdunkelung"), so only the focused lines stay bright.
  final bool readingRulerDim;

  /// Low-stimulus mode (core spec §5.4, "Reizarm-Modus in einem
  /// Schritt"): one switch that calms the whole presentation — muted
  /// neutral colors instead of the teal seed, the ruler band rendered
  /// neutral with dimmed surroundings, and the speech rate set to the
  /// core's slow reading speed 0.75× when the mode is switched on.
  final bool lowStimulusMode;

  /// Mushaf: show the per-ayah transliteration under the Arabic text.
  /// Only offered when transliteration data exists for the app language
  /// (the Mushaf checks `ContentRepository.hasTransliteration`); the
  /// flag itself is just the user's persisted choice.
  final bool showTransliteration;
  final bool onboardingDone;
  final String? activeModelId;
  final String manifestUrl;

  /// Held in memory only (loaded from [TokenStore]); never persisted to
  /// SQLite by [toMap].
  final String githubToken;

  /// Comma/newline separated base URLs serving `quran/audio/...` files. Empty
  /// by default because assets-v1 ships no audio mirror.
  final String quranAudioBaseUrl;

  /// Optional URL of the SHA-256 hash manifest (`quran/afasy_manifest.json`).
  final String quranAudioHashManifestUrl;

  /// Size limit (MiB) of the LRU cache for mirror-downloaded Quran
  /// audio segments (Phase 2). Downloaded segments are a cache: when
  /// the total passes the limit, the least recently played segments
  /// are removed and can be downloaded again. Files of an installed
  /// archive pack are never part of the cache. 0 means no limit.
  ///
  /// The default (500 MiB) holds roughly 60 % of the complete Alafasy
  /// recitation (~826 MiB) — generous for everyday listening while
  /// keeping a misconfigured mirror from silently filling the device
  /// with all 6,236 segments.
  final int audioCacheLimitMb;

  /// The selectable cache limits (MiB); 0 = no limit.
  static const List<int> audioCacheLimitOptionsMb = [0, 100, 250, 500, 1024, 2048];

  static const int defaultAudioCacheLimitMb = 500;

  /// Snaps an arbitrary stored value to the nearest selectable limit,
  /// so a corrupt or foreign value can never produce a limit the UI
  /// cannot display.
  static int clampAudioCacheLimitMb(int mb) {
    if (audioCacheLimitOptionsMb.contains(mb)) return mb;
    var best = defaultAudioCacheLimitMb;
    for (final option in audioCacheLimitOptionsMb) {
      if ((option - mb).abs() < (best - mb).abs()) best = option;
    }
    return best;
  }

  final String? lastUpdateCheck;
  final String? lastManifestEtag;

  static const themeModes = ['light', 'dark', 'auto', 'high_contrast'];
  static const fontScales = ['normal', 'large', 'xl'];

  /// The reading ruler's slow read-aloud speed (core spec: 0.75×),
  /// applied to the speech rate when low-stimulus mode is switched on.
  static const double lowStimulusSpeechRate = 0.75;

  /// Clamps a ruler position to the core spec's grid: 0–100 % in
  /// 5-% steps.
  static int clampRulerPosition(int percent) {
    final clamped = percent.clamp(0, 100);
    return (clamped / 5).round() * 5;
  }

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
    Map<String, String>? ttsEngineOverrides,
    bool? blindMode,
    bool? captionsEnabled,
    bool? weatherEnabled,
    bool? seniorMode,
    bool? readingRuler,
    int? readingRulerPosition,
    bool? readingRulerDim,
    bool? lowStimulusMode,
    bool? showTransliteration,
    bool? onboardingDone,
    Object? activeModelId = _unset,
    String? manifestUrl,
    String? githubToken,
    String? quranAudioBaseUrl,
    String? quranAudioHashManifestUrl,
    int? audioCacheLimitMb,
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
      ttsEngineOverrides: ttsEngineOverrides ?? this.ttsEngineOverrides,
      blindMode: blindMode ?? this.blindMode,
      captionsEnabled: captionsEnabled ?? this.captionsEnabled,
      weatherEnabled: weatherEnabled ?? this.weatherEnabled,
      seniorMode: seniorMode ?? this.seniorMode,
      readingRuler: readingRuler ?? this.readingRuler,
      readingRulerPosition: readingRulerPosition == null
          ? this.readingRulerPosition
          : clampRulerPosition(readingRulerPosition),
      readingRulerDim: readingRulerDim ?? this.readingRulerDim,
      lowStimulusMode: lowStimulusMode ?? this.lowStimulusMode,
      showTransliteration: showTransliteration ?? this.showTransliteration,
      onboardingDone: onboardingDone ?? this.onboardingDone,
      activeModelId: identical(activeModelId, _unset)
          ? this.activeModelId
          : activeModelId as String?,
      manifestUrl: manifestUrl ?? this.manifestUrl,
      githubToken: githubToken ?? this.githubToken,
      quranAudioBaseUrl: quranAudioBaseUrl ?? this.quranAudioBaseUrl,
      quranAudioHashManifestUrl:
          quranAudioHashManifestUrl ?? this.quranAudioHashManifestUrl,
      audioCacheLimitMb: audioCacheLimitMb == null
          ? this.audioCacheLimitMb
          : clampAudioCacheLimitMb(audioCacheLimitMb),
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
        'tts_engine_overrides': jsonEncode(ttsEngineOverrides),
        'blind_mode': blindMode.toString(),
        'captions_enabled': captionsEnabled.toString(),
        'weather_enabled': weatherEnabled.toString(),
        'senior_mode': seniorMode.toString(),
        'reading_ruler': readingRuler.toString(),
        'reading_ruler_position': readingRulerPosition.toString(),
        'reading_ruler_dim': readingRulerDim.toString(),
        'low_stimulus_mode': lowStimulusMode.toString(),
        'show_transliteration': showTransliteration.toString(),
        'onboarding_done': onboardingDone.toString(),
        'active_model_id': ?activeModelId,
        'manifest_url': manifestUrl,
        // The GitHub token is intentionally NOT persisted here; it lives in
        // the platform secure store (Android Keystore). `fromMap` still reads
        // a legacy `github_token` row once so bootstrap can migrate it.
        'quran_audio_base_url': quranAudioBaseUrl,
        'quran_audio_hash_manifest_url': quranAudioHashManifestUrl,
        'audio_cache_limit_mb': audioCacheLimitMb.toString(),
        'last_update_check': ?lastUpdateCheck,
        'last_manifest_etag': ?lastManifestEtag,
      };

  /// Decodes the persisted per-language engine overrides. Defensive
  /// by design: a corrupt or foreign value yields no overrides rather
  /// than breaking settings loading; only the two known engine values
  /// survive.
  static Map<String, String> _decodeEngineOverrides(String? raw) {
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      final result = <String, String>{};
      decoded.forEach((key, value) {
        if (key is String &&
            key.isNotEmpty &&
            (value == 'piper' || value == 'device')) {
          result[key] = value as String;
        }
      });
      return Map.unmodifiable(result);
    } catch (_) {
      return const {};
    }
  }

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
      ttsEngineOverrides: _decodeEngineOverrides(map['tts_engine_overrides']),
      blindMode: flag('blind_mode', false),
      captionsEnabled: flag('captions_enabled', true),
      weatherEnabled: flag('weather_enabled', false),
      seniorMode: flag('senior_mode', false),
      readingRuler: flag('reading_ruler', false),
      readingRulerPosition: clampRulerPosition(
        int.tryParse(map['reading_ruler_position'] ?? '') ?? 40,
      ),
      readingRulerDim: flag('reading_ruler_dim', true),
      lowStimulusMode: flag('low_stimulus_mode', false),
      showTransliteration: flag('show_transliteration', false),
      onboardingDone: flag('onboarding_done', false),
      activeModelId: map['active_model_id'],
      manifestUrl: map['manifest_url'] ?? const AppSettings().manifestUrl,
      githubToken: map['github_token'] ?? '',
      quranAudioBaseUrl: map['quran_audio_base_url'] ?? '',
      quranAudioHashManifestUrl: map['quran_audio_hash_manifest_url'] ?? '',
      audioCacheLimitMb: clampAudioCacheLimitMb(
        int.tryParse(map['audio_cache_limit_mb'] ?? '') ??
            defaultAudioCacheLimitMb,
      ),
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

  /// Sets (or, with a null [engine], clears) the user's speech-engine
  /// choice for one language. Only `piper`/`device` are stored; the
  /// composite reads the map live on every utterance, so no further
  /// sync is needed after this returns.
  Future<void> setTtsEngineOverride(String lang, String? engine) {
    final next = {..._value.ttsEngineOverrides};
    if (engine == null) {
      next.remove(lang);
    } else if (engine == 'piper' || engine == 'device') {
      next[lang] = engine;
    } else {
      return Future<void>.value();
    }
    return update(
      _value.copyWith(ttsEngineOverrides: Map.unmodifiable(next)),
    );
  }

  Future<void> setBlindMode(bool enabled) =>
      update(_value.copyWith(blindMode: enabled));

  Future<void> setCaptions(bool enabled) =>
      update(_value.copyWith(captionsEnabled: enabled));

  Future<void> setWeatherEnabled(bool enabled) =>
      update(_value.copyWith(weatherEnabled: enabled));

  Future<void> setSeniorMode(bool enabled) =>
      update(_value.copyWith(seniorMode: enabled));

  Future<void> setReadingRuler(bool enabled) =>
      update(_value.copyWith(readingRuler: enabled));

  Future<void> setReadingRulerPosition(int percent) =>
      update(_value.copyWith(readingRulerPosition: percent));

  Future<void> setReadingRulerDim(bool enabled) =>
      update(_value.copyWith(readingRulerDim: enabled));

  /// Low-stimulus mode is a one-step bundle (core spec §5.4): switching
  /// it ON also enables the ruler with dimmed surroundings and sets the
  /// speech rate to the slow reading speed 0.75×. Switching it OFF only
  /// lifts the mode itself — ruler and speech rate stay user settings.
  Future<void> setLowStimulusMode(bool enabled) => update(
        enabled
            ? _value.copyWith(
                lowStimulusMode: true,
                readingRuler: true,
                readingRulerDim: true,
                speechRateFactor: AppSettings.lowStimulusSpeechRate,
              )
            : _value.copyWith(lowStimulusMode: false),
      );

  Future<void> setShowTransliteration(bool enabled) =>
      update(_value.copyWith(showTransliteration: enabled));

  Future<void> setAudioCacheLimitMb(int mb) =>
      update(_value.copyWith(audioCacheLimitMb: mb));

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
