import 'dart:async';

import 'package:flutter/foundation.dart';

import '../db/content_repository.dart';
import '../download/download_manager.dart';
import 'audio_playback_backend.dart';
import 'quran_audio_service.dart';

enum MushafRepeatMode { off, one, all }

enum MushafAudioState {
  idle,
  missing,
  downloading,
  playing,
  paused,
  error,
  unavailable,
}

/// Playback state machine for the Mushaf audio player.
///
/// Audio files are per-ayah MP3s from `quran_audio_segments` for one reciter
/// (`ar.alafasy` by default). Local files live under [QuranAudioService.dataRoot];
/// missing files are downloaded on demand from the configured mirror through
/// [QuranAudioService] (resumable, SHA-256-verified) and never invented.
class MushafAudioController extends ChangeNotifier {
  MushafAudioController({
    required this.contentProvider,
    required this.audioService,
    required this.backend,
    this.ttsFallback,
    this.reciterId = QuranAudioService.defaultReciterId,
    this.positionPolling = true,
  }) {
    _completedSub = backend.onCompleted.listen((_) => _handleCompleted());
    _errorSub = backend.onError.listen((message) {
      _cancelTicker();
      state = MushafAudioState.error;
      statusKey = 'mushaf.audio_download_failed';
      statusArgs = {'error': message};
      _notify();
    });
  }

  final ContentRepository Function() contentProvider;
  final QuranAudioService audioService;
  final AudioPlaybackBackend backend;

  /// Optional TTS fallback (`services.tts.speak`). Never used as recitation
  /// unless the user explicitly taps "Read with TTS".
  final Future<void> Function(String text, {String? lang})? ttsFallback;

  /// Polls [AudioPlaybackBackend.positionMs] while playing so the UI can show
  /// progress. Disabled in deterministic unit tests.
  final bool positionPolling;

  String reciterId;

  List<AudioSegment> segments = const [];
  int surahNumber = 0;
  int _index = 0;
  MushafAudioState state = MushafAudioState.idle;
  MushafRepeatMode repeatMode = MushafRepeatMode.off;

  /// i18n key + args describing the current status (missing audio, source
  /// not configured, hash mismatch, ...). `null` while playing normally.
  String? statusKey;
  Map<String, String> statusArgs = const {};
  QuranAudioSurahStatus? surahStatus;

  /// Progress of an active surah download (0..1).
  double downloadFraction = 0;

  int positionMs = 0;
  int durationMs = 0;

  DownloadControl? _activeControl;
  StreamSubscription<void>? _completedSub;
  StreamSubscription<String>? _errorSub;
  Timer? _ticker;
  bool _disposed = false;

  AudioSegment? get currentSegment =>
      _index >= 0 && _index < segments.length ? segments[_index] : null;

  int get currentIndex => _index;

  String? get currentAyahKey => currentSegment?.ayahKey;

  bool get isPlaying => state == MushafAudioState.playing;

  bool get hasSegments => segments.isNotEmpty;

  double get progress {
    if (durationMs <= 0) return 0;
    return (positionMs / durationMs).clamp(0, 1);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _setStatus(MushafAudioState next, String? key, [Map<String, String>? args]) {
    state = next;
    statusKey = key;
    statusArgs = args ?? const {};
    _notify();
  }

  Future<void> loadSurah(
    int surah, {
    String? reciterId,
    int? initialAyah,
  }) async {
    if (reciterId != null && reciterId.isNotEmpty) this.reciterId = reciterId;
    await _stopBackend();
    surahNumber = surah;
    segments = await contentProvider().getAudioSegmentsForSurah(
          surah,
          reciterId: this.reciterId,
        );
    _index = 0;
    if (initialAyah != null) {
      final match = segments.indexWhere(
        (s) => s.ayahKey == '$surah:$initialAyah',
      );
      if (match >= 0) _index = match;
    }
    positionMs = 0;
    durationMs = 0;
    downloadFraction = 0;
    await refreshStatus();
    if (segments.isEmpty) {
      _setStatus(MushafAudioState.missing, 'mushaf.audio_no_segments');
    } else {
      _setStatus(MushafAudioState.idle, null);
    }
  }

  Future<void> refreshStatus() async {
    if (surahNumber <= 0) return;
    surahStatus = await audioService.surahStatus(
      surahNumber,
      reciterId: reciterId,
    );
    _notify();
  }

  /// Selects a single ayah (1-based) of the loaded surah.
  Future<void> selectAyah(int ayahNumber) async {
    final target = segments.indexWhere(
      (s) => s.ayahKey == '$surahNumber:$ayahNumber',
    );
    if (target < 0) {
      _setStatus(MushafAudioState.missing, 'mushaf.audio_missing');
      return;
    }
    final wasActive = state == MushafAudioState.playing || state == MushafAudioState.paused;
    await _stopBackend();
    _index = target;
    positionMs = 0;
    durationMs = 0;
    _setStatus(MushafAudioState.idle, null);
    if (wasActive) await play();
  }

  String? _missingStatusKey() {
    if (!audioService.sourceConfigured) return 'mushaf.audio_source_missing';
    final status = surahStatus;
    if (status != null && !status.hashManifestAvailable) {
      return 'mushaf.audio_hash_missing';
    }
    return 'mushaf.audio_missing';
  }

  /// Starts playback of the current ayah. When the file is not installed the
  /// player stays in [MushafAudioState.missing] with a clear status key and
  /// returns `false` (no silent error). Use [downloadCurrentAyah] first.
  Future<bool> play() async {
    final segment = currentSegment;
    if (segment == null) {
      _setStatus(MushafAudioState.missing, 'mushaf.audio_no_segments');
      return false;
    }
    final installed = await audioService.isInstalled(segment);
    if (!installed) {
      statusKey = _missingStatusKey();
      statusArgs = const {};
      state = MushafAudioState.missing;
      _notify();
      return false;
    }
    try {
      await backend.play(audioService.localPathFor(segment));
      // LRU bookkeeping: a played segment is the most recently used
      // one and must be the last the audio cache evicts.
      unawaited(audioService.noteSegmentAccess(segment));
    } on AudioPlaybackUnavailableException catch (error) {
      _setStatus(
        MushafAudioState.unavailable,
        'mushaf.audio_playback_unavailable',
        {'error': error.message},
      );
      return false;
    } catch (error) {
      _setStatus(MushafAudioState.error, 'mushaf.audio_download_failed', {
        'error': '$error',
      });
      return false;
    }
    positionMs = 0;
    try {
      durationMs = await backend.durationMs();
    } catch (_) {
      durationMs = 0;
    }
    state = MushafAudioState.playing;
    statusKey = null;
    statusArgs = const {};
    _startTicker();
    _notify();
    return true;
  }

  Future<void> pause() async {
    if (state != MushafAudioState.playing) return;
    _cancelTicker();
    try {
      await backend.pause();
    } catch (_) {}
    state = MushafAudioState.paused;
    _notify();
  }

  Future<void> resume() async {
    if (state != MushafAudioState.paused) {
      await play();
      return;
    }
    try {
      await backend.resume();
    } on AudioPlaybackUnavailableException catch (error) {
      _setStatus(
        MushafAudioState.unavailable,
        'mushaf.audio_playback_unavailable',
        {'error': error.message},
      );
      return;
    } catch (_) {
      await play();
      return;
    }
    state = MushafAudioState.playing;
    statusKey = null;
    _startTicker();
    _notify();
  }

  Future<void> toggle() async {
    if (state == MushafAudioState.playing) {
      await pause();
    } else if (state == MushafAudioState.paused) {
      await resume();
    } else {
      await play();
    }
  }

  Future<void> stop() async {
    _cancelTicker();
    final control = _activeControl;
    _activeControl = null;
    control?.cancel();
    await _stopBackend();
    positionMs = 0;
    downloadFraction = 0;
    if (segments.isEmpty) {
      state = MushafAudioState.idle;
    } else {
      state = MushafAudioState.idle;
    }
    _notify();
  }

  Future<void> next({bool auto = false}) async {
    if (segments.isEmpty) return;
    if (auto && repeatMode == MushafRepeatMode.one) {
      await _restartCurrent();
      return;
    }
    if (_index + 1 < segments.length) {
      await _stopBackend();
      _index++;
      positionMs = 0;
      durationMs = 0;
      if (auto) {
        await play();
      } else {
        _setStatus(MushafAudioState.idle, null);
      }
      return;
    }
    if (auto && repeatMode == MushafRepeatMode.all) {
      await _stopBackend();
      _index = 0;
      await play();
      return;
    }
    await _stopBackend();
    positionMs = 0;
    durationMs = 0;
    _setStatus(MushafAudioState.idle, null);
  }

  Future<void> previous() async {
    if (segments.isEmpty) return;
    await _stopBackend();
    if (_index > 0) _index--;
    positionMs = 0;
    durationMs = 0;
    _setStatus(MushafAudioState.idle, null);
  }

  Future<void> seek(int targetMs) async {
    if (currentSegment == null) return;
    final max = durationMs > 0 ? durationMs : targetMs;
    final clamped = targetMs.clamp(0, max < 0 ? 0 : max);
    try {
      await backend.seek(clamped);
      positionMs = clamped;
      _notify();
    } catch (_) {}
  }

  void cycleRepeat() {
    repeatMode = switch (repeatMode) {
      MushafRepeatMode.off => MushafRepeatMode.one,
      MushafRepeatMode.one => MushafRepeatMode.all,
      MushafRepeatMode.all => MushafRepeatMode.off,
    };
    _notify();
  }

  Future<void> refreshPosition() async {
    if (state != MushafAudioState.playing) return;
    try {
      final pos = await backend.positionMs();
      final dur = await backend.durationMs();
      if (pos != positionMs || (dur > 0 && dur != durationMs)) {
        positionMs = pos;
        if (dur > 0) durationMs = dur;
        _notify();
      }
    } catch (_) {}
  }

  Future<bool> downloadCurrentAyah() async {
    final segment = currentSegment;
    if (segment == null) {
      _setStatus(MushafAudioState.missing, 'mushaf.audio_no_segments');
      return false;
    }
    return _download(
      [segment],
      progressKey: null,
    );
  }

  Future<bool> downloadCurrentSurah() async {
    if (segments.isEmpty) {
      _setStatus(MushafAudioState.missing, 'mushaf.audio_no_segments');
      return false;
    }
    final ok = await _download(segments, progressKey: 'surah');
    if (ok) _setStatus(MushafAudioState.idle, 'mushaf.audio_download_done');
    return ok;
  }

  Future<bool> _download(
    List<AudioSegment> targets, {
    String? progressKey,
  }) async {
    final control = DownloadControl();
    _activeControl = control;
    downloadFraction = 0;
    _setStatus(MushafAudioState.downloading, 'mushaf.audio_downloading', {'percent': '0'});
    try {
      await audioService.downloadSegments(
        targets,
        control: control,
        onProgress: (progress) {
          downloadFraction = progress.fraction;
          statusKey = 'mushaf.audio_downloading';
          statusArgs = {'percent': '${progress.percent}'};
          _notify();
        },
      );
      await refreshStatus();
      _activeControl = null;
      _setStatus(MushafAudioState.idle, 'mushaf.audio_download_done');
      return true;
    } on DownloadPausedException {
      _activeControl = null;
      _setStatus(MushafAudioState.idle, 'mushaf.audio_missing');
      return false;
    } on DownloadCancelledException {
      _activeControl = null;
      _setStatus(MushafAudioState.idle, 'mushaf.audio_missing');
      return false;
    } on QuranAudioSourceMissingException {
      _activeControl = null;
      _setStatus(MushafAudioState.missing, 'mushaf.audio_source_missing');
      return false;
    } on QuranAudioHashMissingException {
      _activeControl = null;
      _setStatus(MushafAudioState.missing, 'mushaf.audio_hash_missing');
      return false;
    } on QuranAudioHashMismatchException catch (error) {
      _activeControl = null;
      _setStatus(MushafAudioState.error, 'mushaf.audio_hash_mismatch', {
        'file': error.file,
      });
      return false;
    } on QuranAudioException catch (error) {
      _activeControl = null;
      _setStatus(MushafAudioState.error, 'mushaf.audio_download_failed', {
        'error': error.message,
      });
      return false;
    } catch (error) {
      _activeControl = null;
      _setStatus(MushafAudioState.error, 'mushaf.audio_download_failed', {
        'error': '$error',
      });
      return false;
    }
  }

  Future<void> speakWithTts({String? lang}) async {
    final key = currentAyahKey;
    final reader = ttsFallback;
    if (key == null || reader == null) return;
    var text = key;
    try {
      final ayah = await contentProvider().getAyah(key);
      if (ayah != null && ayah.textUthmani.isNotEmpty) text = ayah.textUthmani;
    } catch (_) {}
    try {
      await reader(text, lang: lang);
    } catch (_) {}
  }

  Future<void> _restartCurrent() async {
    await _stopBackend();
    await play();
  }

  Future<void> _handleCompleted() async {
    if (state != MushafAudioState.playing && state != MushafAudioState.paused) {
      return;
    }
    await next(auto: true);
  }

  Future<void> _stopBackend() async {
    _cancelTicker();
    try {
      await backend.stop();
    } catch (_) {}
  }

  void _startTicker() {
    if (!positionPolling) return;
    _cancelTicker();
    _ticker = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => refreshPosition(),
    );
  }

  void _cancelTicker() {
    _ticker?.cancel();
    _ticker = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelTicker();
    _activeControl?.cancel();
    _completedSub?.cancel();
    _errorSub?.cancel();
    unawaited(backend.stop().catchError((_) {}));
    super.dispose();
  }
}
