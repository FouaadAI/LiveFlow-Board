import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/runtime/voice_pipeline.dart' show SttFailure;
import '../../core/services/diary_service.dart';
import '../../core/services/scribe_pins.dart';
import '../../core/services/scribe_tools.dart';
import '../common/widgets.dart';

class ScribeScreen extends StatefulWidget {
  const ScribeScreen({super.key});

  @override
  State<ScribeScreen> createState() => _ScribeScreenState();
}

class _ScribeScreenState extends State<ScribeScreen> {
  final TextEditingController _controller = TextEditingController();
  List<Map<String, Object?>> _notes = const [];
  List<ScribePin> _pins = const [];
  bool _loading = true;
  bool _listening = false;

  /// The writing mode new pins are created with (the core's render
  /// modes: handwriting / computer type). Selectable in the editor;
  /// a dictated writing trigger (core `detectWritingTrigger`) switches
  /// it to computer type, like the Python board does.
  String _mode = scribeDefaultMode;

  ScribePinsService? _pinsService;

  ScribePinsService get _pinsSvc =>
      _pinsService ??= ScribePinsService(AppScope.of(context).db.db);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final services = AppScope.of(context);
    final notes = await services.db.listScribeNotes();
    final pins = await _pinsSvc.pins();
    if (!mounted) return;
    setState(() {
      _notes = notes;
      _pins = pins;
      _loading = false;
    });
  }

  Future<void> _save() async {
    final content = _controller.text.trim();
    if (content.isEmpty) return;
    final services = AppScope.of(context);
    final t = context.tr;
    final firstLine = content.split('\n').first.trim();
    final title = firstLine.length > 48 ? firstLine.substring(0, 48) : firstLine;
    await services.db.addScribeNote(
      title: title.isEmpty ? t('scribe.new_note') : title,
      content: content,
      langCode: services.settings.lang,
    );
    _controller.clear();
    if (!mounted) return;
    showAppSnack(context, t('scribe.saved'));
    await _load();
  }

  /// "Polish" action: deterministic offline polish ported from Python
  /// `naive_polish` (see scribe_tools.dart). Pure text transform — the
  /// note is only persisted when the user saves afterwards.
  void _polish() {
    final t = context.tr;
    final polished = naivePolish(_controller.text);
    if (polished == _controller.text) {
      showAppSnack(context, t('scribe.polish_unchanged'));
      return;
    }
    _controller.text = polished;
    _controller.selection =
        TextSelection.collapsed(offset: _controller.text.length);
    showAppSnack(context, t('scribe.polished'));
  }

  /// Tapping a saved note loads it back into the editor — this is the
  /// draft-restore path: notes persist in the app DB's `scribe_notes`
  /// table (listScribeNotes/addScribeNote), so board drafts survive
  /// restarts without the Python scribe_board.db drafts table.
  void _loadIntoEditor(Map<String, Object?> note) {
    _controller.text = (note['content'] as String?) ?? '';
    _controller.selection =
        TextSelection.collapsed(offset: _controller.text.length);
  }

  Future<void> _delete(Map<String, Object?> note) async {
    final services = AppScope.of(context);
    await services.db.deleteScribeNote((note['id'] as num).toInt());
    await _load();
  }

  // -------------------------------------------------------------------
  // Impulse pins (ScribePinsService, Python live_scribe_board pins)
  // -------------------------------------------------------------------

  /// AyaLookup adapter over the AppScope content repository: the
  /// ayahKey format is `surah:ayah`; the uthmani text wins, the simple
  /// text is the fallback (mirrors Python `pin_aya`).
  AyaLookup _contentAyaLookup() {
    final services = AppScope.of(context);
    return (surah, ayah, translationLang) async {
      final key = '$surah:$ayah';
      final found = await services.content.getAyah(key);
      if (found == null) return null;
      final text =
          found.textUthmani.isNotEmpty ? found.textUthmani : found.textSimple;
      if (text.trim().isEmpty) return null;
      final translation =
          await services.content.getTranslation(key, translationLang);
      return (text: text, translation: translation?.text);
    };
  }

  Future<void> _pinCurrentText() async {
    final services = AppScope.of(context);
    final t = context.tr;
    try {
      await _pinsSvc.pinText(
        content: _controller.text,
        kind: 'text',
        lang: services.settings.lang,
        mode: _mode,
      );
    } on ArgumentError {
      if (mounted) showAppSnack(context, t('scribe.pin_invalid'));
      return;
    }
    if (!mounted) return;
    showAppSnack(context, t('scribe.pinned'));
    await _load();
  }

  Future<void> _pinAya() async {
    final services = AppScope.of(context);
    final t = context.tr;
    final surahController = TextEditingController();
    final ayahController = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(t('scribe.pin_aya_title')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: surahController,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: t('scribe.surah')),
            ),
            TextField(
              controller: ayahController,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: t('scribe.ayah')),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(t('common.cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(t('scribe.pin_aya')),
          ),
        ],
      ),
    );
    final surah = int.tryParse(surahController.text.trim());
    final ayah = int.tryParse(ayahController.text.trim());
    surahController.dispose();
    ayahController.dispose();
    if (confirmed != true || !mounted) return;
    if (surah == null || ayah == null || surah < 1 || ayah < 1) {
      showAppSnack(context, t('scribe.pin_invalid'));
      return;
    }
    final result = await _pinsSvc.pinAya(
      surah: surah,
      ayah: ayah,
      lookup: _contentAyaLookup(),
      translationLang: services.settings.lang,
    );
    if (!mounted) return;
    if (!result.ok) {
      showAppSnack(context, t('scribe.sacred_missing'));
      return;
    }
    showAppSnack(context, t('scribe.pinned'));
    await _load();
  }

  Future<void> _dailyImpulse() async {
    final services = AppScope.of(context);
    final t = context.tr;
    final lang = services.settings.lang;
    final taskRows = await services.db.listOpenTasks(limit: 3);
    final titles = [
      for (final row in taskRows) (row['title'] as String?) ?? '',
    ].where((title) => title.isNotEmpty).toList();
    await _pinsSvc.dailyImpulse(
      lang: lang,
      kind: 'aya',
      impulseDefaultText: t('scribe.impulse_default'),
      openTaskTitles: titles,
      ayaLookup: _contentAyaLookup(),
    );
    if (!mounted) return;
    showAppSnack(context, t('scribe.pinned'));
    await _load();
  }

  /// Export to diary: confirmation dialog FIRST (required), then the
  /// board text goes through DiaryService (which also embeds it).
  Future<void> _exportToDiary() async {
    final services = AppScope.of(context);
    final t = context.tr;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(t('scribe.export_diary')),
        content: Text(t('scribe.export_confirm')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(t('common.cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(t('common.confirm')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final lang = services.settings.lang;
    try {
      final result = await exportBoardTextToDiary(
        diary: DiaryService(services.db.db),
        text: _controller.text,
        lang: lang,
        textDir: services.i18n.isRtl(lang) ? 'rtl' : 'ltr',
      );
      if (!mounted) return;
      if (!result.ok) {
        showAppSnack(context, t('scribe.empty'));
        return;
      }
      showAppSnack(context, t('scribe.exported_diary'));
    } catch (_) {
      if (mounted) showAppSnack(context, t('common.error'));
    }
  }

  Future<void> _unpin(ScribePin pin) async {
    await _pinsSvc.unpin(pin.id);
    if (!mounted) return;
    setState(() => _pins = [for (final p in _pins) if (p.id != pin.id) p]);
  }

  Future<void> _toggleDim(ScribePin pin, bool dim) async {
    final updated = await _pinsSvc.updateDisplayDim(pin.id, dim);
    if (!mounted || !updated) return;
    setState(() {
      _pins = [
        for (final p in _pins) p.id == pin.id ? p.copyWith(displayDim: dim) : p,
      ];
    });
  }

  Future<void> _reorderPins(int oldIndex, int newIndex) async {
    var target = newIndex;
    if (target > oldIndex) target -= 1;
    final reordered = [..._pins];
    final moved = reordered.removeAt(oldIndex);
    reordered.insert(target, moved);
    setState(() => _pins = reordered);
    await _pinsSvc.reorder([for (final pin in reordered) pin.id]);
  }

  Future<void> _voiceAppend() async {
    if (_listening) return;
    final services = AppScope.of(context);
    final t = context.tr;
    setState(() => _listening = true);
    try {
      final available = await services.stt.initialize();
      if (!available) {
        // initialize() triggers the permission request; a failure with a
        // missing permission is a permission problem, not an outage.
        final permitted = await services.stt.hasPermission();
        if (!mounted) return;
        showAppSnack(
          context,
          t(permitted ? 'scribe.stt_unavailable' : 'scribe.stt_permission_denied'),
        );
        return;
      }
      final outcome = await services.stt.listen();
      if (!outcome.hasText) {
        if (mounted) {
          showAppSnack(
            context,
            t(switch (outcome.failure) {
              SttFailure.permissionDenied => 'scribe.stt_permission_denied',
              SttFailure.unavailable => 'scribe.stt_unavailable',
              SttFailure.languageUnsupported =>
                'scribe.stt_language_unsupported',
              _ => 'scribe.stt_not_understood',
            }),
          );
        }
        return;
      }
      final text = outcome.text!;
      final existing = _controller.text.trimRight();
      _controller.text = existing.isEmpty ? text : '$existing\n$text';
      _controller.selection = TextSelection.collapsed(offset: _controller.text.length);
      if (!mounted) return;
      // The core's writing trigger: a dictated mode phrase ("schreib
      // das am Computer" / "write this on the computer" …) switches the
      // pin mode instead of landing in the note text unnoticed.
      if (detectWritingTrigger(text, lang: services.settings.lang) &&
          _mode != 'computer_design') {
        setState(() => _mode = 'computer_design');
        showAppSnack(
          context,
          t('scribe.mode_set', args: {'mode': t('scribe.mode_computer')}),
        );
      } else {
        showAppSnack(context, t('scribe.appended'));
      }
    } catch (_) {
      if (mounted) showAppSnack(context, t('scribe.stt_unavailable'));
    } finally {
      if (mounted) setState(() => _listening = false);
    }
  }

  Widget _pinCard(ScribePin pin) {
    final t = context.tr;
    final theme = Theme.of(context);
    final kindKey = 'scribe.kind.${pin.kind}';
    final kindLabel = t(kindKey) == kindKey ? pin.kind : t(kindKey);
    final designKey = 'scribe.design.${pin.design}';
    final designLabel = t(designKey) == designKey ? pin.design : t(designKey);
    final modeLabel = pin.mode == 'computer_design'
        ? t('scribe.mode_computer')
        : t('scribe.mode_handwriting');
    return Card(
      key: ValueKey(pin.id),
      margin: const EdgeInsets.symmetric(vertical: 4),
      // `display_dim` really dims this card (final screen audit: the
      // switch persisted the flag but the rendering never read it):
      // dimmed cards sit back visually — muted surface, faded text —
      // while the controls on the card stay fully usable.
      color: pin.displayDim ? theme.colorScheme.surfaceContainerHighest : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Opacity(
                opacity: pin.displayDim ? 0.55 : 1.0,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Directionality(
                      textDirection:
                          pin.textDir == 'rtl' ? TextDirection.rtl : TextDirection.ltr,
                      child: Text(
                        pin.content,
                        textAlign:
                            pin.textDir == 'rtl' ? TextAlign.right : TextAlign.left,
                        style: theme.textTheme.bodyLarge,
                      ),
                    ),
                    if (pin.subContent != null && pin.subContent!.isNotEmpty)
                      Directionality(
                        textDirection: pin.subTextDir == 'rtl'
                            ? TextDirection.rtl
                            : TextDirection.ltr,
                        child: Text(
                          pin.subContent!,
                          textAlign: pin.subTextDir == 'rtl'
                              ? TextAlign.right
                              : TextAlign.left,
                          style: theme.textTheme.bodyMedium,
                        ),
                      ),
                    const SizedBox(height: 4),
                    Text(
                      '$kindLabel · $designLabel · $modeLabel'
                      '${pin.source.isNotEmpty ? ' · ${pin.source}' : ''}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ),
            Column(
              children: [
                Switch(
                  value: pin.displayDim,
                  onChanged: (value) => _toggleDim(pin, value),
                ),
                Text(t('scribe.display_dim'), style: theme.textTheme.labelSmall),
                IconButton(
                  tooltip: t('scribe.unpin'),
                  icon: const Icon(Icons.push_pin_outlined),
                  onPressed: () => _unpin(pin),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final t = context.tr;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: Text(t('scribe.title'))),
      body: ReadingRulerOverlay.fromSettings(
        settings: services.settings,
        active: true,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          children: [
            SectionCard(
              title: t('scribe.new_note'),
              icon: Icons.edit_note,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: _controller,
                    minLines: 4,
                    maxLines: 10,
                    decoration: InputDecoration(
                      hintText: t('scribe.hint'),
                      alignLabelWithHint: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  // Writing-mode selection (the core's render modes):
                  // new pins are created in the selected mode, and the
                  // mode is shown on every pin card.
                  Row(
                    children: [
                      Text(
                        t('scribe.mode'),
                        style: theme.textTheme.bodyMedium,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: SegmentedButton<String>(
                          segments: [
                            ButtonSegment<String>(
                              value: 'handwriting',
                              icon: const Icon(Icons.draw_outlined),
                              label: Text(t('scribe.mode_handwriting')),
                            ),
                            ButtonSegment<String>(
                              value: 'computer_design',
                              icon: const Icon(Icons.computer_outlined),
                              label: Text(t('scribe.mode_computer')),
                            ),
                          ],
                          selected: {_mode},
                          onSelectionChanged: (selection) =>
                              setState(() => _mode = selection.first),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: _save,
                        icon: const Icon(Icons.save_outlined),
                        label: Text(t('scribe.save')),
                      ),
                      OutlinedButton.icon(
                        onPressed: _listening ? null : _voiceAppend,
                        icon: Icon(_listening ? Icons.graphic_eq : Icons.mic_none),
                        label: Text(
                          _listening ? t('voice.listening') : t('scribe.dictate'),
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: _polish,
                        icon: const Icon(Icons.auto_fix_high_outlined),
                        label: Text(t('scribe.polish')),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            SectionCard(
              title: t('scribe.pins'),
              icon: Icons.push_pin_outlined,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: _pinCurrentText,
                        icon: const Icon(Icons.push_pin_outlined),
                        label: Text(t('scribe.pin_current')),
                      ),
                      OutlinedButton.icon(
                        onPressed: _pinAya,
                        icon: const Icon(Icons.menu_book_outlined),
                        label: Text(t('scribe.pin_aya')),
                      ),
                      OutlinedButton.icon(
                        onPressed: _dailyImpulse,
                        icon: const Icon(Icons.wb_sunny_outlined),
                        label: Text(t('scribe.daily_impulse')),
                      ),
                      OutlinedButton.icon(
                        onPressed: _exportToDiary,
                        icon: const Icon(Icons.book_outlined),
                        label: Text(t('scribe.export_diary')),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (_loading)
                    const LinearProgressIndicator(minHeight: 2)
                  else if (_pins.isEmpty)
                    Text(t('scribe.pins_empty'),
                        style: theme.textTheme.bodyMedium)
                  else
                    ReorderableListView(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      onReorder: _reorderPins,
                      children: [for (final pin in _pins) _pinCard(pin)],
                    ),
                ],
              ),
            ),
            SectionCard(
              title: t('scribe.notes'),
              icon: Icons.sticky_note_2_outlined,
              child: _loading
                  ? const LinearProgressIndicator(minHeight: 2)
                  : _notes.isEmpty
                      ? Text(t('scribe.empty'), style: theme.textTheme.bodyMedium)
                      : Column(
                          children: [
                            for (final note in _notes)
                              ListTile(
                                contentPadding: EdgeInsets.zero,
                                onTap: () => _loadIntoEditor(note),
                                leading: const Icon(Icons.notes),
                                title: Text((note['title'] as String?) ?? ''),
                                subtitle: Text(
                                  ((note['content'] as String?) ?? '').trim(),
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                trailing: IconButton(
                                  tooltip: t('scribe.delete'),
                                  icon: const Icon(Icons.delete_outline),
                                  onPressed: () => _delete(note),
                                ),
                              ),
                          ],
                        ),
            ),
          ],
        ),
      ),
    );
  }
}
