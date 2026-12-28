import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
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
  bool _loading = true;
  bool _listening = false;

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
    if (!mounted) return;
    setState(() {
      _notes = notes;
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

  Future<void> _voiceAppend() async {
    if (_listening) return;
    final services = AppScope.of(context);
    final t = context.tr;
    setState(() => _listening = true);
    try {
      final available = await services.stt.initialize();
      if (!available) {
        if (mounted) showAppSnack(context, t('scribe.stt_unavailable'));
        return;
      }
      final text = await services.stt.listen();
      if (text == null || text.trim().isEmpty) {
        if (mounted) showAppSnack(context, t('scribe.stt_not_understood'));
        return;
      }
      final existing = _controller.text.trimRight();
      _controller.text = existing.isEmpty ? text : '$existing\n$text';
      _controller.selection = TextSelection.collapsed(offset: _controller.text.length);
      if (mounted) showAppSnack(context, t('scribe.appended'));
    } catch (_) {
      if (mounted) showAppSnack(context, t('scribe.stt_unavailable'));
    } finally {
      if (mounted) setState(() => _listening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final t = context.tr;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: Text(t('scribe.title'))),
      body: ReadingRulerOverlay(
        enabled: services.settings.readingRuler,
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
                          _listening ? t('voice.listening') : t('scribe.mode_prompt'),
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
