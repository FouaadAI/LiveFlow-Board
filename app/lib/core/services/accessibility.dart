/// Accessibility runtime state (change-set 8): the live-captions mirror
/// and the blind-first spoken announcements.
///
/// Both halves port the Python core's accessibility layer
/// (`AccessibilityVoiceEngine` + `VisualAlertEngine`, see
/// docs/LIVEFLOW_OS_COMPLETE_OVERVIEW.md §2.3/§5.1): in the core, the
/// VisualAlertEngine wraps `announce()` so EVERY spoken line also
/// appears in the live-caption bar, and the blind-first engine speaks
/// confirmations for central actions. The app wires the same two
/// behaviours onto its one shared TTS backend:
///
///  * [CaptionController] holds the currently spoken text. The TTS
///    utterance callbacks (see [TtsUtteranceReporter]) publish speech
///    here while `captionsEnabled` is on; the Mushaf publishes the
///    currently recited ayah while recitation plays. The app shell
///    renders the bar from this controller.
///  * [BlindAnnouncer] speaks short confirmations for central actions
///    while `blindMode` is on (module openings, medication
///    confirmations, the mode toggles themselves). With the mode off it
///    is a strict no-op, so call sites never branch on the setting.
library;

import 'package:flutter/foundation.dart';

import '../runtime/voice_pipeline.dart';

/// Where a caption came from. The two sources never fight: a recitation
/// caption is only cleared by the recitation side, a speech caption only
/// by the speech side (or by the settings demo line, which uses the
/// speech source with its exact text).
enum CaptionSource { speech, recitation }

/// The live-caption bar's state: the text currently being spoken (or
/// recited), or null when nothing is sounding.
class CaptionController extends ChangeNotifier {
  String? _text;
  CaptionSource? _source;

  String? get text => _text;
  CaptionSource? get source => _source;
  bool get hasCaption => _text != null && _text!.trim().isNotEmpty;

  /// Shows [text] as the current caption. Re-showing the identical
  /// caption (the Mushaf player notifies on a poll tick) is a no-op.
  void show(String text, {required CaptionSource source}) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    if (_text == trimmed && _source == source) return;
    _text = trimmed;
    _source = source;
    notifyListeners();
  }

  /// Clears the caption when it belongs to [source].
  void clearSource(CaptionSource source) {
    if (_source != source || _text == null) return;
    _text = null;
    _source = null;
    notifyListeners();
  }

  /// Clears the speech caption when it still shows exactly [text] (the
  /// utterance that just ended). A newer utterance's caption survives.
  void clearSpeech(String text) {
    if (_source != CaptionSource.speech || _text != text.trim()) return;
    _text = null;
    _source = null;
    notifyListeners();
  }

  /// Clears any caption (app shutdown / panic stop).
  void clear() {
    if (_text == null) return;
    _text = null;
    _source = null;
    notifyListeners();
  }
}

/// Spoken confirmations for the blind-first mode. Mirrors the Python
/// engine's contract that every central action gets a spoken response;
/// the announcements go through the shared TTS backend, so they are
/// also mirrored as captions when captions are on.
class BlindAnnouncer {
  BlindAnnouncer({
    required TtsBackend tts,
    required bool Function() enabled,
    required String Function() lang,
  })  : _tts = tts,
        _enabled = enabled,
        _lang = lang;

  final TtsBackend _tts;
  final bool Function() _enabled;
  final String Function() _lang;

  bool get isEnabled => _enabled();

  /// Speaks [text] when blind mode is on. [force] speaks regardless —
  /// used by the blind-mode toggle itself, whose "off" announcement
  /// must be heard before the flag flips (and whose "on" announcement
  /// confirms the mode the user just entered). Speech is best-effort:
  /// a TTS failure never breaks the action being confirmed.
  Future<void> announce(String text, {bool force = false}) async {
    if (text.trim().isEmpty) return;
    if (!force && !_enabled()) return;
    try {
      await _tts.speak(text, lang: _lang());
    } catch (_) {
      // Best-effort: the confirmed action already happened on screen.
    }
  }
}
