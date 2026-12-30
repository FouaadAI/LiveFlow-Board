import 'dart:async';

import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/i18n/number_format.dart';
import '../../core/runtime/voice_pipeline.dart';
import '../../core/services/app_services.dart';
import '../../core/services/quick_notes_calc.dart';
import '../common/widgets.dart';

/// The quick-notes screen of `quick_notes_calc` (Python Phase 8):
/// dictation quick notes with a read-aloud counter — strictly separate
/// from the diary (own table, own list; the core keeps its own
/// `quick_notes.db` for the same reason). Notes are dictated through
/// the shared speech service or typed; reading one aloud increments
/// its counter (the core's Vorlese-Zähler).
class QuickNotesScreen extends StatefulWidget {
  const QuickNotesScreen({super.key});

  @override
  State<QuickNotesScreen> createState() => _QuickNotesScreenState();
}

class _QuickNotesScreenState extends State<QuickNotesScreen> {
  final _controller = TextEditingController();

  QuickNotesCalcService? _service;
  AppServices? _services;
  List<QuickNote> _notes = const [];
  bool _loading = true;
  bool _listening = false;
  int? _speakingId;

  QuickNotesCalcService get _notesService =>
      _service ??= QuickNotesCalcService(AppScope.of(context).db);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _controller.dispose();
    final services = _services;
    if (services != null) unawaited(services.tts.stop());
    super.dispose();
  }

  Future<void> _load() async {
    _services = AppScope.of(context);
    final notes = await _notesService.listNotes();
    if (!mounted) return;
    setState(() {
      _notes = notes;
      _loading = false;
    });
  }

  Future<void> _dictate() async {
    if (_listening) return;
    final services = AppScope.of(context);
    final t = context.tr;
    setState(() => _listening = true);
    try {
      final available = await services.stt.initialize();
      if (!available) {
        final permitted = await services.stt.hasPermission();
        if (!mounted) return;
        showAppSnack(
          context,
          t(permitted ? 'voice.unavailable' : 'voice.mic_denied'),
        );
        return;
      }
      final outcome = await services.stt.listen();
      if (!outcome.hasText) {
        if (mounted) {
          showAppSnack(
            context,
            t(switch (outcome.failure) {
              SttFailure.permissionDenied => 'voice.mic_denied',
              SttFailure.unavailable => 'voice.unavailable',
              SttFailure.languageUnsupported =>
                'voice.stt_language_unsupported',
              _ => 'voice.not_recognized',
            }),
          );
        }
        return;
      }
      final existing = _controller.text.trimRight();
      final text = outcome.text!;
      _controller.text = existing.isEmpty ? text : '$existing $text';
      _controller.selection = TextSelection.collapsed(
        offset: _controller.text.length,
      );
    } catch (_) {
      if (mounted) showAppSnack(context, t('voice.unavailable'));
    } finally {
      if (mounted) setState(() => _listening = false);
    }
  }

  Future<void> _add() async {
    final services = AppScope.of(context);
    final t = context.tr;
    try {
      await _notesService.addNote(
        text: _controller.text,
        langCode: services.settings.lang,
      );
      _controller.clear();
      await _load();
    } on ArgumentError {
      if (mounted) showAppSnack(context, t('quicknotes.empty_input'));
    }
  }

  Future<void> _toggleSpeak(QuickNote note) async {
    final services = AppScope.of(context);
    if (_speakingId == note.id) {
      await services.tts.stop();
      if (mounted) setState(() => _speakingId = null);
      return;
    }
    if (mounted) setState(() => _speakingId = note.id);
    // Count the read-aloud first (the core's counter), then speak.
    final updated = await _notesService.markRead(note.id);
    if (!mounted) return;
    setState(() {
      _notes = [
        for (final current in _notes)
          if (current.id == updated.id) updated else current,
      ];
    });
    await services.tts.speak(note.text, lang: note.langCode);
    if (mounted && _speakingId == note.id) {
      setState(() => _speakingId = null);
    }
  }

  Future<void> _delete(QuickNote note) async {
    await _notesService.deleteNote(note.id);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final t = context.tr;
    final lang = services.settings.lang;
    return Scaffold(
      appBar: AppBar(title: Text(t('quicknotes.title'))),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                SectionCard(
                  title: t('quicknotes.new_title'),
                  icon: Icons.note_add_outlined,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: _controller,
                        minLines: 1,
                        maxLines: 4,
                        decoration: InputDecoration(
                          labelText: t('quicknotes.input_label'),
                          hintText: t('quicknotes.input_hint'),
                          suffixIcon: IconButton(
                            tooltip: t('common.voice'),
                            onPressed: _listening ? null : _dictate,
                            icon: Icon(
                              _listening ? Icons.mic : Icons.mic_none,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: FilledButton.icon(
                          onPressed: _add,
                          icon: const Icon(Icons.add),
                          label: Text(t('common.add')),
                        ),
                      ),
                    ],
                  ),
                ),
                if (_notes.isEmpty)
                  EmptyHint(
                    icon: Icons.sticky_note_2_outlined,
                    title: t('quicknotes.title'),
                    message: t('quicknotes.empty'),
                  )
                else
                  for (final note in _notes)
                    Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        title: Row(
                          children: [
                            Flexible(child: Text(note.text)),
                            if (note.langCode.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              StatusPill(
                                label: note.langCode.toUpperCase(),
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                                icon: Icons.language_outlined,
                              ),
                            ],
                          ],
                        ),
                        subtitle: Text(
                          t('quicknotes.reads', args: {
                            'count': formatIntForLang(note.readCount, lang),
                          }),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: _speakingId == note.id
                                  ? t('mushaf.stop')
                                  : t('mushaf.tts_fallback'),
                              onPressed: () => _toggleSpeak(note),
                              icon: Icon(
                                _speakingId == note.id
                                    ? Icons.stop_circle_outlined
                                    : Icons.volume_up_outlined,
                              ),
                            ),
                            IconButton(
                              tooltip: t('common.delete'),
                              onPressed: () => _delete(note),
                              icon: const Icon(Icons.delete_outline),
                            ),
                          ],
                        ),
                      ),
                    ),
              ],
            ),
    );
  }
}
