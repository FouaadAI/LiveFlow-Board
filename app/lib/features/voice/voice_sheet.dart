import 'dart:async';

import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/runtime/voice_pipeline.dart';
import '../common/timer_status.dart';
import '../common/widgets.dart';

class VoiceSheet extends StatefulWidget {
  const VoiceSheet({super.key});

  @override
  State<VoiceSheet> createState() => _VoiceSheetState();
}

class _VoiceSheetState extends State<VoiceSheet> {
  final TextEditingController _controller = TextEditingController();
  VoiceResult? _result;
  bool _busy = false;
  bool _listening = false;
  StreamSubscription<SttActivity>? _activitySub;
  SttActivity? _activity;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_activitySub == null) {
      final services = AppScope.of(context);
      _activitySub = services.stt.activity.listen((phase) {
        if (mounted) setState(() => _activity = phase);
      });
    }
  }

  @override
  void dispose() {
    _activitySub?.cancel();
    _controller.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _controller.text.trim();
    if (text.isEmpty || _busy) return;
    final services = AppScope.of(context);
    setState(() {
      _busy = true;
      _result = null;
    });
    try {
      await services.syncVoiceSettings();
      final result = await services.voicePipeline.handleText(text);
      if (mounted) setState(() => _result = result);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _listen() async {
    if (_busy) return;
    final services = AppScope.of(context);
    setState(() {
      _busy = true;
      _listening = true;
      _result = null;
    });
    try {
      await services.syncVoiceSettings();
      final result = await services.voicePipeline.handleVoice();
      if (mounted) setState(() => _result = result);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _listening = false;
          _activity = null;
        });
      }
    }
  }

  /// Status-pill label: while a listen is in flight, the STT backend's
  /// own phase wins (the offline model may load before it can record),
  /// so the sheet never sits on a silent "busy" state.
  String _statusLabel(String Function(String) t) {
    if (!_busy) return t('voice.idle');
    return switch (_activity) {
      SttActivity.loadingModel => t('voice.stt_loading_model'),
      SttActivity.recording => t('voice.listening'),
      SttActivity.transcribing => t('voice.stt_transcribing'),
      null => _listening ? t('voice.listening') : t('voice.thinking'),
    };
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    final result = _result;
    final theme = Theme.of(context);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.mic, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(t('voice.title'), style: theme.textTheme.titleLarge),
                ),
                StatusPill(
                  label: _statusLabel(t),
                  color: _busy ? Colors.orange : Colors.green,
                ),
              ],
            ),
            const SizedBox(height: 6),
            const TimerStatus(),
            Text(
              t('voice.hint'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _controller,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _send(),
                    enabled: !_busy,
                    decoration: InputDecoration(hintText: t('voice.send')),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  tooltip: t('home.tap_to_speak'),
                  onPressed: _busy ? null : _listen,
                  icon: Icon(_listening ? Icons.graphic_eq : Icons.mic_none),
                ),
                const SizedBox(width: 4),
                IconButton.filledTonal(
                  tooltip: t('voice.send'),
                  onPressed: _busy ? null : _send,
                  icon: const Icon(Icons.send),
                ),
              ],
            ),
            if (result != null) ...[
              const SizedBox(height: 16),
              SectionCard(
                title: t('voice.response'),
                icon: result.usedLlm ? Icons.auto_awesome : Icons.bolt,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    InfoRow(label: t('voice.intent'), value: result.intent),
                    InfoRow(
                      label: t('common.confidence'),
                      value: result.confidence.toStringAsFixed(2),
                    ),
                    if (result.params.isNotEmpty)
                      InfoRow(
                        label: t('common.details'),
                        value: result.params.entries
                            .where((e) => e.value != null)
                            .map((e) => '${e.key}=${e.value}')
                            .join(', '),
                      ),
                    const SizedBox(height: 8),
                    if (result.usedLlm)
                      SelectableText(result.responseText ?? '')
                    else if (result.responseKey != null)
                      Text(
                        _translateResult(result, context),
                        style: theme.textTheme.bodyMedium,
                      )
                    else
                      Text(result.responseText ?? ''),
                    if (result.routerOnly) ...[
                      const SizedBox(height: 6),
                      Text(
                        result.executed
                            ? t('voice.executed')
                            : t('voice.router_only'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (result.sttEngine != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        t(result.sttEngine == SttEngine.whisper
                            ? 'voice.engine_whisper'
                            : 'voice.engine_device'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (result.cloudFallbackHint) ...[
                      const SizedBox(height: 6),
                      Text(
                        t('voice.cloud_opt_in'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.tertiary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _translateResult(VoiceResult result, BuildContext context) {
    final t = context.tr;
    final key = result.responseKey!;
    if (key == 'voice.mic_denied') return t('voice.mic_denied');
    if (key == 'voice.not_recognized') return t('voice.not_recognized');
    if (key == 'voice.unavailable') return t('voice.unavailable');
    if (key == 'voice.stt_language_unsupported') {
      return t('voice.stt_language_unsupported');
    }
    if (key == 'voice.no_model') return t('voice.no_model');
    // Executor outcomes arrive with their localized text already
    // resolved by the pipeline; the fallback is the raw key.
    return result.responseText ?? key;
  }
}

/// One-shot voice input for screens that host a step session (health
/// routine, recipe cook mode): listens once, runs the utterance through
/// the same router + executor pipeline as the voice sheet, speaks the
/// outcome and mirrors it as a snackbar (the visual channel). This is
/// what makes "next step" work hands-free while a session is open.
Future<void> runVoiceInput(BuildContext context) async {
  final services = AppScope.of(context);
  await services.syncVoiceSettings();
  final result = await services.voicePipeline.handleVoice(speak: true);
  if (!context.mounted) return;
  final text = result.responseText ??
      (result.responseKey != null
          ? context.tr(result.responseKey!, args: result.responseArgs)
          : '');
  if (text.isNotEmpty) showAppSnack(context, text);
}
