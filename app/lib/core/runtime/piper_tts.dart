import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../audio/audio_playback_backend.dart';
import '../services/reader_service.dart';
import 'native_ai_bridge.dart';
import 'voice_pipeline.dart';

/// Directories of the installed Piper voice pack (`models/piper/<dir>`),
/// one voice per directory. Mirrors the member list of the `voice.piper`
/// pack in the bundled manifest: 38 voices. Two shipped app languages
/// have no voice in the pack — Croatian (`hr`) and Malay (`ms`); the
/// Python design already recorded them as known gaps (an espeak-ng
/// alternative was still to be verified there). For those languages the
/// device voice serves, honestly labelled.
const Set<String> piperVoiceDirs = {
  'ar', 'bg', 'bn', 'cs', 'da', 'de', 'el', 'en', 'en-GB', 'es', 'fa',
  'fi', 'fr', 'he', 'hi', 'hu', 'id', 'it', 'ja', 'ko', 'nl', 'no',
  'pl', 'pt', 'ro', 'ru', 'sk', 'sr', 'sv', 'sw', 'ta', 'te', 'th',
  'tr', 'uk', 'ur', 'vi', 'zh',
};

/// Languages whose pack voices exist but can never load in this build:
/// their phonemizer dictionaries (g2pW for Chinese, OpenJTalk for
/// Japanese, ~107 MB) are NOT bundled — they are upstream
/// download-on-demand dictionaries (change-set 4b). The native load
/// rejects such voices with PHONEMIZER_UNSUPPORTED. Speech for these
/// languages is therefore pinned to the device voice UP FRONT — the
/// decision is made here, before the native probe, the voice load and
/// the phonemizer gate — and the settings UI labels it exactly that
/// way instead of letting every utterance run into the gate first.
const Set<String> piperPinnedToDeviceLanguages = {'ja', 'zh'};

/// Whether speech for [appLang] is pinned to the device voice because
/// its Piper voice's phonemizer dictionary is not bundled (see
/// [piperPinnedToDeviceLanguages]). Base-language based: `ja-JP` and
/// `zh-CN` pin exactly like `ja`/`zh`.
bool piperPinnedToDevice(String appLang) {
  final base =
      appLang.trim().replaceAll('_', '-').split('-').first.toLowerCase();
  return piperPinnedToDeviceLanguages.contains(base);
}

/// Resolves the user's persisted per-language engine override
/// (`AppSettings.ttsEngineOverrides`, values `piper`/`device`) for
/// [lang]: the exact normalized tag wins, then the base language —
/// the same resolution the voice mapping itself uses. Returns null
/// when the user never chose an engine for the language (the default
/// applies: the offline voice first, where it can serve).
TtsEngine? ttsEngineOverrideFor(String lang, Map<String, String> overrides) {
  if (overrides.isEmpty) return null;
  final normalized = lang.trim().replaceAll('_', '-');
  if (normalized.isEmpty) return null;
  final parts = normalized.split('-');
  final base = parts.first.toLowerCase();
  final candidates = <String>[
    if (parts.length > 1)
      '$base-${parts.sublist(1).join('-').toUpperCase()}',
    base,
    normalized,
  ];
  for (final candidate in candidates) {
    final raw = overrides[candidate];
    if (raw == 'piper') return TtsEngine.piper;
    if (raw == 'device') return TtsEngine.device;
  }
  return null;
}

/// Maps an app language to the pack directory of its Piper voice, or
/// null when the pack carries no voice for it. The exact shipped tag
/// wins (`en-GB` has its own voice, distinct from `en`), then the base
/// language (`pt-BR` -> `pt`, `de-DE` -> `de`). Speech is pinned to the
/// app language — never to the device system language.
String? piperVoiceDirFor(String appLang) {
  final normalized = appLang.trim().replaceAll('_', '-');
  if (normalized.isEmpty) return null;
  final parts = normalized.split('-');
  final base = parts.first.toLowerCase();
  if (base.isEmpty) return null;
  if (parts.length > 1) {
    final exact = '$base-${parts.sublist(1).join('-').toUpperCase()}';
    if (piperVoiceDirs.contains(exact)) return exact;
  }
  return piperVoiceDirs.contains(base) ? base : null;
}

/// One installed Piper voice: the ONNX model of one pack directory plus
/// its sibling configuration file. A model without its `.onnx.json`
/// config cannot be loaded by the engine and does not count as a voice.
class PiperVoice {
  const PiperVoice({
    required this.dir,
    required this.modelPath,
    required this.configPath,
  });

  /// Pack directory the voice lives in (e.g. `de`, `en-GB`).
  final String dir;

  /// Full path of the `.onnx` model file.
  final String modelPath;

  /// Full path of the `<model>.onnx.json` configuration file.
  final String configPath;
}

/// Finds the installed Piper voice for a language below the data root.
/// File existence is the ground truth (the same rule the Whisper model
/// locator and the model activation use): the pack ships exactly one
/// `.onnx` per directory; the first in sorted order wins so a stray
/// second file can never make the choice nondeterministic.
class PiperVoiceLocator {
  PiperVoiceLocator(
    this.dataRoot, {
    bool Function(String path)? fileExists,
    List<String> Function(String dirPath)? listDir,
  })  : _fileExists = fileExists ?? ((path) => File(path).existsSync()),
        _listDir = listDir ??
            ((dirPath) {
              final dir = Directory(dirPath);
              if (!dir.existsSync()) return const [];
              return dir
                  .listSync()
                  .whereType<File>()
                  .map((entity) => p.basename(entity.path))
                  .toList();
            });

  final String dataRoot;
  final bool Function(String path) _fileExists;
  final List<String> Function(String dirPath) _listDir;

  PiperVoice? locate(String appLang) {
    final dir = piperVoiceDirFor(appLang);
    if (dir == null) return null;
    final voiceDir = p.join(dataRoot, 'models', 'piper', dir);
    final models = _listDir(voiceDir)
        .where((name) => name.endsWith('.onnx'))
        .toList()
      ..sort();
    if (models.isEmpty) return null;
    final modelPath = p.join(voiceDir, models.first);
    final configPath = '$modelPath.json';
    if (!_fileExists(configPath)) return null;
    return PiperVoice(dir: dir, modelPath: modelPath, configPath: configPath);
  }
}

/// Raised by [PiperTtsBackend.speak] when the offline voice cannot say
/// anything at all — no voice for the language, the native runtime
/// vetoed by the probe, a failed voice load, or a first-segment
/// synthesis/playback failure. It is the signal for
/// [CompositeTtsBackend] to let the device voice speak instead.
/// Failures after the first played segment never raise: the utterance
/// ends early instead of restarting in another voice.
class PiperUnavailableException implements Exception {
  PiperUnavailableException(this.message);

  final String message;

  @override
  String toString() => 'PiperUnavailableException($message)';
}

/// Text-to-speech through the local Piper voices (ONNX).
///
/// Flow per utterance: locate the installed voice for the language →
/// probe the native runtime → load the voice through the resource
/// arbiter (first time only; the voice then stays resident — the
/// Python design treats `tts_piper` as a protected resource that is
/// never paused, and the arbiter unloads it when another heavy resource
/// activates) → split the text into sentences (the Python-parity
/// splitter of the reader) → synthesize each sentence to a WAV with
/// the global speed factor converted to Piper's `length_scale` → play
/// the files in order over the dedicated TTS player channel → delete
/// them. [stop] interrupts between segments and silences the player
/// immediately, so PanicStop stops Piper like every other voice.
class PiperTtsBackend implements TtsBackend {
  PiperTtsBackend({
    required this.voiceLocator,
    required this.synthesizerFactory,
    required this.player,
    required this.langProvider,
    required this.activate,
    required this.synthDir,
    this.nativeProbe,
    double rateFactor = TtsSpeechRate.defaultFactor,
  }) : _rateFactor = TtsSpeechRate.clampFactor(rateFactor);

  final PiperVoiceLocator voiceLocator;
  final TtsSynthesizer Function(String voicePath) synthesizerFactory;
  final AudioPlaybackBackend player;
  final String Function() langProvider;

  /// Loads the synthesizer through the app resource arbiter, so the
  /// one-heavy-resource discipline (LLM vs. STT vs. TTS) is preserved.
  final Future<void> Function(TtsSynthesizer resource) activate;

  /// Directory the temporary segment WAVs are written to.
  final Future<Directory> Function() synthDir;

  /// Optional probe of the native runtime (`runtimeStatus`): returns
  /// whether the Piper engine library is present in this build. While
  /// it is not bundled the probe vetoes every attempt and the device
  /// voice serves — the pack alone never makes the app claim Piper.
  final Future<bool> Function()? nativeProbe;

  double _rateFactor;
  TtsSynthesizer? _resource;
  String? _resourceVoicePath;
  bool? _probeOk;
  bool _cancelled = false;
  Completer<void>? _playWaiter;

  /// The currently applied global speed factor.
  double get rateFactor => _rateFactor;

  @override
  void setRateFactor(double factor) {
    _rateFactor = TtsSpeechRate.clampFactor(factor);
  }

  Future<bool> _nativeAvailable() async {
    final cached = _probeOk;
    if (cached != null) return cached;
    final probe = nativeProbe;
    var ok = true;
    if (probe != null) {
      try {
        ok = await probe();
      } catch (_) {
        ok = false;
      }
    }
    _probeOk = ok;
    return ok;
  }

  TtsSynthesizer _resourceFor(PiperVoice voice) {
    final existing = _resource;
    if (existing != null && _resourceVoicePath == voice.modelPath) {
      return existing;
    }
    final created = synthesizerFactory(voice.modelPath);
    _resource = created;
    _resourceVoicePath = voice.modelPath;
    return created;
  }

  @override
  Future<void> speak(String text, {String? lang}) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    _cancelled = false;
    final language = (lang == null || lang.isEmpty) ? langProvider() : lang;
    // Pinned languages (ja/zh): their pack voices are rejected by the
    // phonemizer gate because the dictionaries are not bundled. The
    // pin decision is made HERE — before the voice lookup, the native
    // probe and any load attempt — so the device voice takes over
    // immediately instead of every utterance running into the gate.
    if (piperPinnedToDevice(language)) {
      throw PiperUnavailableException(
        'piper pinned to device for $language '
        '(phonemizer dictionary not bundled)',
      );
    }
    final voice = voiceLocator.locate(language);
    if (voice == null) {
      throw PiperUnavailableException('no piper voice for $language');
    }
    if (!await _nativeAvailable()) {
      throw PiperUnavailableException('piper runtime not bundled');
    }
    final resource = _resourceFor(voice);
    if (!resource.isLoaded) {
      try {
        await activate(resource);
      } catch (_) {
        throw PiperUnavailableException('piper voice load failed');
      }
    }
    final segments = ReaderService.splitSentences(trimmed);
    if (segments.isEmpty) return;
    final dir = await synthDir();
    await dir.create(recursive: true);
    var played = 0;
    for (var i = 0; i < segments.length; i++) {
      if (_cancelled) break;
      final outPath = p.join(
        dir.path,
        'tts-${DateTime.now().toUtc().microsecondsSinceEpoch}-$i.wav',
      );
      final file = File(outPath);
      try {
        await resource.synthesize(
          text: segments[i],
          outputPath: outPath,
          lengthScale: TtsSpeechRate.piperLengthScaleFor(_rateFactor),
        );
      } catch (_) {
        // NativeAiUnavailable or any engine error: before the first
        // audible segment the device voice may take over; afterwards
        // the utterance simply ends early.
        if (played == 0) {
          throw PiperUnavailableException('piper synthesis failed');
        }
        break;
      }
      if (_cancelled || !file.existsSync()) {
        await _deleteQuietly(file);
        if (played == 0 && !_cancelled) {
          throw PiperUnavailableException('piper produced no audio');
        }
        break;
      }
      try {
        await _playToCompletion(outPath);
      } on AudioPlaybackUnavailableException {
        await _deleteQuietly(file);
        if (played == 0) {
          throw PiperUnavailableException('tts player unavailable');
        }
        break;
      }
      played++;
      await _deleteQuietly(file);
    }
  }

  Future<void> _playToCompletion(String path) async {
    final done = Completer<void>();
    _playWaiter = done;
    final subscriptions = <StreamSubscription<dynamic>>[
      player.onCompleted.listen((_) {
        if (!done.isCompleted) done.complete();
      }),
      // A player error ends the segment instead of hanging the
      // utterance; the remaining segments still get their turn.
      player.onError.listen((_) {
        if (!done.isCompleted) done.complete();
      }),
    ];
    try {
      await player.play(path);
      await done.future;
    } finally {
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
      if (identical(_playWaiter, done)) _playWaiter = null;
    }
  }

  Future<void> _deleteQuietly(File file) async {
    try {
      if (file.existsSync()) await file.delete();
    } catch (_) {}
  }

  @override
  Future<void> stop() async {
    _cancelled = true;
    final waiter = _playWaiter;
    if (waiter != null && !waiter.isCompleted) waiter.complete();
    try {
      await player.stop();
    } catch (_) {}
  }
}

/// The shared text-to-speech service of the app: Piper first, the
/// device (OS) voice as the honest fallback.
///
/// The fallback engages when the voice pack is missing, when the app
/// language has no pack voice (today: Croatian and Malay), when the
/// native Piper runtime is not bundled in the build, or when the
/// offline voice fails before its first audible segment. Once Piper
/// has spoken part of an utterance it never restarts in the device
/// voice — a mid-utterance failure ends the utterance instead. Which
/// engine spoke is stamped on every finished utterance (see
/// [TtsEngineReporter]) so the UI never credits Piper for the device
/// voice or the other way round.
class CompositeTtsBackend
    implements TtsBackend, TtsEngineReporter, TtsUtteranceReporter {
  CompositeTtsBackend({
    required this.primary,
    required this.fallback,
    this.langProvider,
    this.preferenceProvider,
  });

  /// The local Piper backend.
  final PiperTtsBackend primary;

  /// The device (OS) TTS backend.
  final TtsBackend fallback;

  /// Resolves the effective language when an utterance carries none —
  /// the same provider the Piper backend uses (the app language).
  final String Function()? langProvider;

  /// The user's per-language engine choice for one utterance language
  /// (Phase 1): [TtsEngine.device] routes the utterance straight to
  /// the device voice without attempting the offline voice;
  /// [TtsEngine.piper] or null keeps the default (offline voice first,
  /// device voice as the honest fallback). A "piper" choice can never
  /// conjure a voice that cannot serve — a missing pack, a missing
  /// voice (hr/ms) or a pinned language (ja/zh) still ends with the
  /// device voice, and the engine stamp says so.
  final TtsEngine? Function(String lang)? preferenceProvider;

  // Utterance boundaries are reported HERE, once per utterance, not by
  // the inner backends: the Piper backend can bail out to the fallback
  // before speaking a single segment, and a caption must mirror the one
  // utterance the user hears, whichever engine produces it.
  @override
  void Function(String text)? onSpeakStart;

  @override
  void Function(String text)? onSpeakEnd;

  TtsEngine? _lastSpokenEngine;
  final StreamController<TtsEngine> _engines =
      StreamController<TtsEngine>.broadcast();

  @override
  TtsEngine? get lastSpokenEngine => _lastSpokenEngine;

  @override
  Stream<TtsEngine> get spokenEngines => _engines.stream;

  void _stamp(TtsEngine engine) {
    _lastSpokenEngine = engine;
    if (!_engines.isClosed) _engines.add(engine);
  }

  @override
  Future<void> speak(String text, {String? lang}) async {
    if (text.trim().isEmpty) return;
    onSpeakStart?.call(text);
    try {
      // Per-language engine choice (Phase 1): an explicit "device
      // voice" choice for this utterance's language skips the offline
      // voice entirely. Everything else keeps the default order.
      final effectiveLang = (lang == null || lang.isEmpty)
          ? langProvider?.call()
          : lang;
      final preference = (effectiveLang == null || effectiveLang.isEmpty)
          ? null
          : preferenceProvider?.call(effectiveLang);
      if (preference == TtsEngine.device) {
        await fallback.speak(text, lang: lang);
        _stamp(TtsEngine.device);
        return;
      }
      await primary.speak(text, lang: lang);
      _stamp(TtsEngine.piper);
    } on PiperUnavailableException {
      await fallback.speak(text, lang: lang);
      _stamp(TtsEngine.device);
    } finally {
      onSpeakEnd?.call(text);
    }
  }

  @override
  void setRateFactor(double factor) {
    primary.setRateFactor(factor);
    fallback.setRateFactor(factor);
  }

  @override
  Future<void> stop() async {
    await primary.stop();
    await fallback.stop();
  }
}
