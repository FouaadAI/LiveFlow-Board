import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../audio/audio_recorder.dart';
import 'native_ai_bridge.dart';
import 'voice_pipeline.dart';

/// Language codes the bundled whisper.cpp models (base + small, both
/// multilingual) can be pinned to. Mirrors the tokenizer language table
/// of whisper.cpp v1.9.6 (the pinned engine, see
/// `docs/flutter_native_ai.md`).
const Set<String> whisperSupportedLanguages = {
  'af', 'am', 'ar', 'as', 'az', 'ba', 'be', 'bg', 'bn', 'bo', 'br', 'bs',
  'ca', 'cs', 'cy', 'da', 'de', 'el', 'en', 'es', 'et', 'eu', 'fa', 'fi',
  'fo', 'fr', 'gl', 'gu', 'ha', 'haw', 'he', 'hi', 'hr', 'ht', 'hu', 'hy',
  'id', 'is', 'it', 'ja', 'jw', 'ka', 'kk', 'km', 'kn', 'ko', 'la', 'lb',
  'ln', 'lo', 'lt', 'lv', 'mg', 'mi', 'mk', 'ml', 'mn', 'mr', 'ms', 'mt',
  'my', 'ne', 'nl', 'nn', 'no', 'oc', 'pa', 'pl', 'ps', 'pt', 'ro', 'ru',
  'sa', 'sd', 'si', 'sk', 'sl', 'sn', 'so', 'sq', 'sr', 'su', 'sv', 'sw',
  'ta', 'te', 'tg', 'th', 'tk', 'tl', 'tr', 'tt', 'uk', 'ur', 'uz', 'vi',
  'yi', 'yo', 'yue', 'zh',
};

/// Maps an app language (`en-GB`, `pt_BR`, `de`) to the whisper.cpp
/// language code, or null when the Whisper models do not carry the
/// language. Recognition is pinned to the app language — never to the
/// device system language.
String? whisperLanguageFor(String appLang) {
  final base = appLang.trim().toLowerCase().split(RegExp('[-_]')).first;
  if (base.isEmpty) return null;
  return whisperSupportedLanguages.contains(base) ? base : null;
}

/// Finds the installed Whisper model file below the data root. The pack
/// ships `ggml-small.bin` (better accuracy) and `ggml-base.bin`; small
/// is preferred, base is the fallback when only it is present (partial
/// install). Returns null when the pack is not installed.
class WhisperModelLocator {
  WhisperModelLocator(this.dataRoot, {bool Function(String path)? fileExists})
      : _fileExists = fileExists ?? ((path) => File(path).existsSync());

  final String dataRoot;
  final bool Function(String path) _fileExists;

  static const List<String> modelFiles = ['ggml-small.bin', 'ggml-base.bin'];

  String? locate() {
    for (final name in modelFiles) {
      final path = p.join(dataRoot, 'models', 'whisper', name);
      if (_fileExists(path)) return path;
    }
    return null;
  }
}

/// Automatic gain control with the Python `SttWhisper` contract: quiet
/// recordings are amplified towards a −6 dBFS peak, with the gain
/// clamped to ×1..×32 (never attenuated, never invented for silence).
/// Operates in place on a 16-bit PCM WAV file and returns the applied
/// gain (1.0 when the file was left unchanged — including every file
/// that is not plain 16-bit PCM, which is passed through untouched).
double applyWavGain(File file) {
  final bytes = file.readAsBytesSync();
  final dataRange = _pcm16DataRange(bytes);
  if (dataRange == null) return 1.0;
  final view = ByteData.sublistView(bytes);
  var peak = 0;
  for (var i = dataRange.$1; i + 1 < dataRange.$2; i += 2) {
    final sample = view.getInt16(i, Endian.little);
    final magnitude = sample == -32768 ? 32768 : sample.abs();
    if (magnitude > peak) peak = magnitude;
  }
  if (peak == 0) return 1.0;
  const targetPeak = 16418; // −6 dBFS on the int16 scale.
  var gain = targetPeak / peak;
  if (gain < 1.0) gain = 1.0;
  if (gain > 32.0) gain = 32.0;
  if (gain == 1.0) return 1.0;
  for (var i = dataRange.$1; i + 1 < dataRange.$2; i += 2) {
    final sample = view.getInt16(i, Endian.little);
    var scaled = (sample * gain).round();
    if (scaled > 32767) scaled = 32767;
    if (scaled < -32768) scaled = -32768;
    view.setInt16(i, scaled, Endian.little);
  }
  file.writeAsBytesSync(bytes);
  return gain;
}

/// Byte range of the `data` chunk when [bytes] is a RIFF/WAVE file with
/// 16-bit PCM samples; null otherwise.
(int, int)? _pcm16DataRange(Uint8List bytes) {
  if (bytes.length < 44) return null;
  if (String.fromCharCodes(bytes.sublist(0, 4)) != 'RIFF' ||
      String.fromCharCodes(bytes.sublist(8, 12)) != 'WAVE') {
    return null;
  }
  final view = ByteData.sublistView(bytes);
  var formatOk = false;
  var offset = 12;
  while (offset + 8 <= bytes.length) {
    final id = String.fromCharCodes(bytes.sublist(offset, offset + 4));
    final size = view.getUint32(offset + 4, Endian.little);
    final body = offset + 8;
    if (body + size > bytes.length && id != 'data') break;
    if (id == 'fmt ' && size >= 16 && body + 16 <= bytes.length) {
      final format = view.getUint16(body, Endian.little);
      final bits = view.getUint16(body + 14, Endian.little);
      formatOk = format == 1 && bits == 16;
    } else if (id == 'data') {
      if (!formatOk) return null;
      final rawEnd = body + size <= bytes.length ? body + size : bytes.length;
      final length = rawEnd - body;
      // Whole 16-bit samples only.
      return (body, length.isOdd ? rawEnd - 1 : rawEnd);
    }
    offset = body + size + (size.isOdd ? 1 : 0);
  }
  return null;
}

/// Speech-to-text through the local Whisper model (whisper.cpp).
///
/// Flow per listen: locate the installed model → pin the recognition
/// language to the app language → ensure the microphone permission →
/// load the model through the resource arbiter (first time only) →
/// record a WAV → AGC → transcribe → schedule the idle unload (45 s,
/// the Python `SttWhisper` contract). Every failure is reported with
/// its real cause via [SttFailure]; nothing here pretends the offline
/// engine ran when it did not.
class WhisperSttBackend implements SttBackend {
  WhisperSttBackend({
    required this.modelLocator,
    required this.transcriberFactory,
    required this.recorder,
    required this.langProvider,
    required this.activate,
    required this.releaseResource,
    required this.recordingsDir,
    this.nativeProbe,
    this.idleUnloadDelay = const Duration(seconds: 45),
    this.maxRecordDuration = const Duration(seconds: 30),
    this.silenceStop = const Duration(milliseconds: 2500),
    this.noSpeechTimeout = const Duration(seconds: 8),
  });

  final WhisperModelLocator modelLocator;
  final SttTranscriber Function(String modelPath) transcriberFactory;
  final AudioRecorder recorder;
  final String Function() langProvider;

  /// Loads the transcriber through the app resource arbiter, so the
  /// one-heavy-resource discipline (LLM vs. STT) is preserved.
  final Future<void> Function(SttTranscriber resource) activate;

  /// Releases the STT resource from the arbiter (idle unload).
  final Future<void> Function() releaseResource;

  /// Directory the temporary WAV recordings are written to.
  final Future<Directory> Function() recordingsDir;

  /// Optional probe of the native runtime (`runtimeStatus`): returns
  /// whether the whisper engine library is present in this build.
  final Future<bool> Function()? nativeProbe;

  final Duration idleUnloadDelay;
  final Duration maxRecordDuration;
  final Duration silenceStop;
  final Duration noSpeechTimeout;

  final StreamController<SttActivity> _activity =
      StreamController<SttActivity>.broadcast();
  SttTranscriber? _resource;
  String? _resourcePath;
  bool? _available;
  bool _listening = false;
  Timer? _idleTimer;

  @override
  bool get isAvailable => _available ?? (modelLocator.locate() != null);

  @override
  Stream<SttActivity> get activity => _activity.stream;

  void _emit(SttActivity phase) {
    if (!_activity.isClosed) _activity.add(phase);
  }

  @override
  Future<bool> initialize() async {
    final cached = _available;
    if (cached != null) return cached;
    var ok = modelLocator.locate() != null;
    final probe = nativeProbe;
    if (ok && probe != null) {
      try {
        ok = await probe();
      } catch (_) {
        ok = false;
      }
    }
    _available = ok;
    return ok;
  }

  @override
  Future<bool> hasPermission() => recorder.hasPermission();

  SttTranscriber _resourceFor(String modelPath) {
    final existing = _resource;
    if (existing != null && _resourcePath == modelPath) return existing;
    final created = transcriberFactory(modelPath);
    _resource = created;
    _resourcePath = modelPath;
    return created;
  }

  void _scheduleIdleUnload() {
    _idleTimer?.cancel();
    _idleTimer = Timer(idleUnloadDelay, () async {
      final resource = _resource;
      if (resource != null && resource.isLoaded) {
        try {
          await releaseResource();
        } catch (_) {
          // The arbiter owns the resource; a failed release is retried
          // by the next module change, never surfaced to the listener.
        }
      }
    });
  }

  @override
  Future<SttOutcome> listen() async {
    if (_listening) {
      return const SttOutcome.failed(SttFailure.unavailable,
          engine: SttEngine.whisper);
    }
    if (!await initialize()) {
      return const SttOutcome.failed(SttFailure.unavailable,
          engine: SttEngine.whisper);
    }
    final modelPath = modelLocator.locate();
    if (modelPath == null) {
      return const SttOutcome.failed(SttFailure.unavailable,
          engine: SttEngine.whisper);
    }
    // The recognition language is the app language. When the Whisper
    // models do not carry it, say so honestly instead of silently
    // recognizing in some other language.
    final language = whisperLanguageFor(langProvider());
    if (language == null) {
      return const SttOutcome.failed(SttFailure.languageUnsupported,
          engine: SttEngine.whisper);
    }
    if (!await recorder.hasPermission()) {
      final granted = await recorder.requestPermission();
      if (!granted) {
        return const SttOutcome.failed(SttFailure.permissionDenied,
            engine: SttEngine.whisper);
      }
    }
    _listening = true;
    _idleTimer?.cancel();
    File? wavFile;
    try {
      final resource = _resourceFor(modelPath);
      if (!resource.isLoaded) {
        _emit(SttActivity.loadingModel);
        try {
          await activate(resource);
        } catch (_) {
          return const SttOutcome.failed(SttFailure.unavailable,
              engine: SttEngine.whisper);
        }
      }
      final dir = await recordingsDir();
      await dir.create(recursive: true);
      final path = p.join(
        dir.path,
        'stt-${DateTime.now().toUtc().microsecondsSinceEpoch}.wav',
      );
      wavFile = File(path);
      _emit(SttActivity.recording);
      final String? recorded;
      try {
        recorded = await recorder.record(
          path: path,
          maxDuration: maxRecordDuration,
          silenceStop: silenceStop,
          noSpeechTimeout: noSpeechTimeout,
        );
      } on AudioRecorderException {
        return const SttOutcome.failed(SttFailure.unavailable,
            engine: SttEngine.whisper);
      }
      if (recorded == null || !wavFile.existsSync()) {
        return const SttOutcome.failed(SttFailure.noSpeech,
            engine: SttEngine.whisper);
      }
      if (await wavFile.length() == 0) {
        return const SttOutcome.failed(SttFailure.noSpeech,
            engine: SttEngine.whisper);
      }
      // Python parity: amplify quiet takes before transcription. AGC
      // must never break the listen — on any error the original file
      // goes to the engine as-is.
      try {
        applyWavGain(wavFile);
      } catch (_) {}
      _emit(SttActivity.transcribing);
      final String text;
      try {
        text = await resource.transcribe(path, language: language);
      } on NativeAiUnavailable {
        return const SttOutcome.failed(SttFailure.unavailable,
            engine: SttEngine.whisper);
      } catch (_) {
        return const SttOutcome.failed(SttFailure.unavailable,
            engine: SttEngine.whisper);
      }
      final trimmed = text.trim();
      if (trimmed.isEmpty) {
        return const SttOutcome.failed(SttFailure.noSpeech,
            engine: SttEngine.whisper);
      }
      return SttOutcome.success(trimmed, engine: SttEngine.whisper);
    } finally {
      _listening = false;
      final file = wavFile;
      if (file != null) {
        try {
          if (file.existsSync()) await file.delete();
        } catch (_) {}
      }
      _scheduleIdleUnload();
    }
  }

  @override
  Future<void> stop() async {
    // Ends the recording; the in-flight listen() transcribes what was
    // captured — the same contract as the device recognizer's stop().
    if (recorder.isRecording) {
      await recorder.stop();
    }
  }
}

/// The shared speech-to-text service of the app: Whisper first, the
/// device recognizer as the honest fallback.
///
/// The fallback engages when the Whisper pack is missing, when the
/// native engine fails despite an installed pack, or when the app
/// language is not carried by the Whisper models but the device
/// recognizer might know it. A permission denial or plain silence from
/// Whisper is a real answer and is returned as-is — re-asking the
/// device service would only double the wait and hide the cause.
class CompositeSttBackend implements SttBackend {
  CompositeSttBackend({required this.primary, required this.fallback});

  /// The local Whisper backend.
  final SttBackend primary;

  /// The device (OS) recognizer backend.
  final SttBackend fallback;

  @override
  bool get isAvailable => primary.isAvailable || fallback.isAvailable;

  @override
  Stream<SttActivity> get activity => primary.activity;

  @override
  Future<bool> initialize() async {
    if (await primary.initialize()) return true;
    return fallback.initialize();
  }

  @override
  Future<bool> hasPermission() {
    return primary.isAvailable
        ? primary.hasPermission()
        : fallback.hasPermission();
  }

  @override
  Future<SttOutcome> listen() async {
    if (!primary.isAvailable) {
      return fallback.listen();
    }
    final outcome = await primary.listen();
    switch (outcome.failure) {
      case null:
      case SttFailure.permissionDenied:
      case SttFailure.noSpeech:
        return outcome;
      case SttFailure.unavailable:
        // The pack is installed but the native engine failed: the
        // device recognizer is the honest fallback.
        if (await fallback.initialize()) {
          return fallback.listen();
        }
        return outcome;
      case SttFailure.languageUnsupported:
        // Whisper does not carry the app language; the device
        // recognizer might. If it cannot serve either, the honest
        // language message — not a generic failure — is the answer.
        if (await fallback.initialize()) {
          final fallbackOutcome = await fallback.listen();
          if (fallbackOutcome.hasText ||
              fallbackOutcome.failure == SttFailure.noSpeech) {
            return fallbackOutcome;
          }
        }
        return outcome;
    }
  }

  @override
  Future<void> stop() async {
    await primary.stop();
    await fallback.stop();
  }
}
