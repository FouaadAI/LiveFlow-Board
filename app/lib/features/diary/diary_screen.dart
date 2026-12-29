import 'dart:async';

import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/i18n/number_format.dart';
import '../../core/runtime/voice_pipeline.dart' show SttFailure;
import '../../core/services/diary_service.dart';
import '../common/widgets.dart';

class DiaryScreen extends StatefulWidget {
  const DiaryScreen({super.key});

  @override
  State<DiaryScreen> createState() => _DiaryScreenState();
}

class _DiaryScreenState extends State<DiaryScreen> {
  final TextEditingController _editorController = TextEditingController();
  final TextEditingController _searchController = TextEditingController();

  DiaryService? _service;
  List<DiaryEntry> _entries = const [];
  bool _loading = true;
  bool _saving = false;
  bool _listening = false;
  int? _editingId;

  bool _semantic = false;
  bool _searching = false;
  bool _searched = false;
  List<DiaryEntry> _textResults = const [];
  List<(DiaryVectorHit, DiaryEntry)> _vectorResults = const [];

  DiaryService get _diary =>
      _service ??= DiaryService(AppScope.of(context).db.db);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _editorController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final entries = await _diary.recent(50);
    if (!mounted) return;
    setState(() {
      _entries = entries;
      _loading = false;
    });
  }

  /// Dictation into the editor via the app's shared speech-to-text
  /// (final screen audit: the diary was the only writing surface
  /// without a microphone). Same flow and honest failure messages as
  /// the Scribe dictation.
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
      final existing = _editorController.text.trimRight();
      _editorController.text = existing.isEmpty ? text : '$existing\n$text';
      _editorController.selection =
          TextSelection.collapsed(offset: _editorController.text.length);
    } catch (_) {
      if (mounted) showAppSnack(context, t('scribe.stt_unavailable'));
    } finally {
      if (mounted) setState(() => _listening = false);
    }
  }

  Future<void> _save() async {
    final content = _editorController.text.trim();
    if (content.isEmpty || _saving) return;
    final services = AppScope.of(context);
    final t = context.tr;
    setState(() => _saving = true);
    try {
      final lang = services.settings.lang;
      if (_editingId != null) {
        await _diary.updateEntry(id: _editingId!, content: content);
      } else {
        await _diary.addEntry(
          langCode: lang,
          textDir: services.i18n.isRtl(lang) ? 'rtl' : 'ltr',
          content: content,
          sourceType: 'keyboard',
        );
      }
      _editorController.clear();
      _editingId = null;
      if (!mounted) return;
      showAppSnack(context, t('diary.saved'));
      await _load();
    } catch (_) {
      if (mounted) showAppSnack(context, t('diary.save_failed'));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete(DiaryEntry entry) async {
    final t = context.tr;
    await _diary.delete(entry.id);
    if (!mounted) return;
    showAppSnack(context, t('diary.deleted'));
    await _load();
    if (_searched) await _runSearch();
  }

  Future<void> _runSearch() async {
    final query = _searchController.text.trim();
    if (query.isEmpty) {
      setState(() {
        _searched = false;
        _textResults = const [];
        _vectorResults = const [];
      });
      return;
    }
    setState(() => _searching = true);
    try {
      if (_semantic) {
        final hits = await _diary.vectorSearch(query, topN: 10);
        final resolved = <(DiaryVectorHit, DiaryEntry)>[];
        for (final hit in hits) {
          try {
            resolved.add((hit, await _diary.get(hit.id)));
          } catch (_) {
            // The entry vanished between search and load; skip it honestly.
          }
        }
        if (!mounted) return;
        setState(() {
          _vectorResults = resolved;
          _textResults = const [];
          _searched = true;
        });
      } else {
        final results = await _diary.search(query);
        if (!mounted) return;
        setState(() {
          _textResults = results;
          _vectorResults = const [];
          _searched = true;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _textResults = const [];
          _vectorResults = const [];
          _searched = true;
        });
      }
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _openDetail(DiaryEntry entry) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.8,
        maxChildSize: 0.95,
        builder: (context, scrollController) => _DiaryDetail(
          service: _diary,
          entryId: entry.id,
          scrollController: scrollController,
          onDeleted: () async {
            Navigator.of(sheetContext).pop();
            await _load();
            if (_searched) await _runSearch();
          },
          onEdit: (loaded) {
            Navigator.of(sheetContext).pop();
            setState(() {
              _editingId = loaded.id;
              _editorController.text = loaded.content;
            });
          },
        ),
      ),
    );
    // The detail sheet may have persisted a summary; refresh the list.
    if (mounted) await _load();
  }

  Widget _entryTile(DiaryEntry entry, {String? trailingLabel}) {
    final theme = Theme.of(context);
    final preview = entry.content.trim();
    return Card(
      child: ListTile(
        leading: const Icon(Icons.book_outlined),
        title: Text(
          preview,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (entry.tags.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final tag in entry.tags) Chip(label: Text(tag)),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                formatDateTimeForLang(
                  entry.createdAt,
                  AppScope.of(context).settings.lang,
                ),
                style: theme.textTheme.bodySmall,
              ),
            ),
          ],
        ),
        trailing: trailingLabel != null
            ? StatusPill(
                label: trailingLabel,
                color: theme.colorScheme.primary,
                icon: Icons.auto_awesome,
              )
            : IconButton(
                tooltip: context.tr('diary.delete'),
                icon: const Icon(Icons.delete_outline),
                onPressed: () => _delete(entry),
              ),
        onTap: () => _openDetail(entry),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final t = context.tr;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: Text(t('diary.title'))),
      body: ReadingRulerOverlay.fromSettings(
        settings: services.settings,
        active: true,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          children: [
            SectionCard(
              title: _editingId != null ? t('common.edit') : t('diary.new_entry'),
              icon: Icons.edit_note,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: _editorController,
                    minLines: 4,
                    maxLines: 10,
                    decoration: InputDecoration(
                      hintText: t('diary.hint'),
                      alignLabelWithHint: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: _saving ? null : _save,
                        icon: const Icon(Icons.save_outlined),
                        label: Text(t('diary.save')),
                      ),
                      OutlinedButton.icon(
                        onPressed: _listening ? null : _dictate,
                        icon: Icon(
                            _listening ? Icons.graphic_eq : Icons.mic_none),
                        label: Text(
                          _listening ? t('voice.listening') : t('diary.dictate'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            SectionCard(
              title: t('diary.search'),
              icon: Icons.search,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: _searchController,
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => _runSearch(),
                    decoration: InputDecoration(
                      hintText: t('diary.search_hint'),
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: IconButton(
                        icon: const Icon(Icons.arrow_forward),
                        onPressed: _runSearch,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  SegmentedButton<bool>(
                    segments: [
                      ButtonSegment<bool>(
                        value: false,
                        icon: const Icon(Icons.text_fields),
                        label: Text(t('diary.mode_text')),
                      ),
                      ButtonSegment<bool>(
                        value: true,
                        icon: const Icon(Icons.auto_awesome),
                        label: Text(t('diary.mode_similarity')),
                      ),
                    ],
                    selected: {_semantic},
                    onSelectionChanged: (selection) {
                      setState(() => _semantic = selection.first);
                      if (_searched) _runSearch();
                    },
                  ),
                  // Honest label (final screen audit): the "semantic"
                  // mode is a local word-part (n-gram) similarity over
                  // the entries — no AI model is involved, and the UI
                  // now says exactly that.
                  if (_semantic) ...[
                    const SizedBox(height: 8),
                    Text(
                      t('diary.similarity_hint'),
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                  if (_searching) ...[
                    const SizedBox(height: 12),
                    const LinearProgressIndicator(minHeight: 2),
                  ] else if (_searched) ...[
                    const SizedBox(height: 12),
                    if ((_semantic && _vectorResults.isEmpty) ||
                        (!_semantic && _textResults.isEmpty))
                      Text(
                        t('diary.no_results'),
                        style: theme.textTheme.bodyMedium,
                      )
                    else if (_semantic)
                      Column(
                        children: [
                          for (final (hit, entry) in _vectorResults)
                            _entryTile(
                              entry,
                              trailingLabel:
                                  hit.similarity.toStringAsFixed(4),
                            ),
                        ],
                      )
                    else
                      Column(
                        children: [
                          for (final entry in _textResults)
                            _entryTile(entry),
                        ],
                      ),
                  ],
                ],
              ),
            ),
            SectionCard(
              title: t('diary.entries'),
              icon: Icons.book_outlined,
              child: _loading
                  ? const LinearProgressIndicator(minHeight: 2)
                  : _entries.isEmpty
                      ? Text(
                          t('diary.empty'),
                          style: theme.textTheme.bodyMedium,
                        )
                      : Column(
                          children: [
                            for (final entry in _entries) _entryTile(entry),
                          ],
                        ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Detail sheet for one diary entry: full text, persisted summary
/// (generated on demand), prior similar entries and delete.
class _DiaryDetail extends StatefulWidget {
  const _DiaryDetail({
    required this.service,
    required this.entryId,
    required this.scrollController,
    required this.onDeleted,
    this.onEdit,
  });

  final DiaryService service;
  final int entryId;
  final ScrollController scrollController;
  final Future<void> Function() onDeleted;

  /// Loads the entry into the screen's editor (content update path:
  /// saving regenerates tags + embedding via `DiaryService.updateEntry`).
  final void Function(DiaryEntry entry)? onEdit;

  @override
  State<_DiaryDetail> createState() => _DiaryDetailState();
}

class _DiaryDetailState extends State<_DiaryDetail> {
  DiaryEntry? _entry;
  List<DiarySimilar> _similar = const [];
  bool _loading = true;
  bool _summarizing = false;

  /// The `spokenSummary` of the most recent summarize in this sheet, so
  /// the listen button replays exactly what was announced.
  String? _spokenSummary;

  /// Speaks [text] via the AppScope TTS backend (stop first); errors are
  /// swallowed so speech can never break the diary UI.
  Future<void> _speak(String text, {String? lang}) async {
    try {
      final services = AppScope.of(context);
      await services.tts.stop();
      await services.tts.speak(
        text,
        lang: lang ?? _entry?.langCode ?? services.settings.lang,
      );
    } catch (_) {
      // Swallowed like the other screens' TTS error paths.
    }
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final entry = await widget.service.get(widget.entryId);
      final similar = await widget.service.findPriorSimilar(widget.entryId);
      if (!mounted) return;
      setState(() {
        _entry = entry;
        _similar = similar;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  Future<void> _summarize() async {
    setState(() => _summarizing = true);
    try {
      final result = await widget.service.summarize(widget.entryId);
      if (!mounted) return;
      setState(() {
        _entry = _entry?.copyWith(summary: result.summary);
        _spokenSummary = result.spokenSummary;
      });
      // Announce the spoken summary without blocking the UI.
      unawaited(_speak(result.spokenSummary, lang: _entry?.langCode));
    } catch (_) {
      if (mounted) {
        showAppSnack(context, context.tr('diary.summary_failed'));
      }
    } finally {
      if (mounted) setState(() => _summarizing = false);
    }
  }

  Future<void> _delete() async {
    await widget.service.delete(widget.entryId);
    if (!mounted) return;
    showAppSnack(context, context.tr('diary.deleted'));
    await widget.onDeleted();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    final theme = Theme.of(context);
    final entry = _entry;
    if (entry == null) {
      return Center(
        child: _loading
            ? const CircularProgressIndicator()
            : Text(t('diary.not_found')),
      );
    }
    return ListView(
      controller: widget.scrollController,
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
      children: [
        Text(
          entry.content,
          style: theme.textTheme.bodyLarge,
          textDirection:
              entry.textDir == 'rtl' ? TextDirection.rtl : TextDirection.ltr,
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final tag in entry.tags) Chip(label: Text(tag)),
          ],
        ),
        const SizedBox(height: 12),
        InfoRow(
          label: t('diary.created'),
          value: formatDateTimeForLang(
            entry.createdAt,
            AppScope.of(context).settings.lang,
          ),
          icon: Icons.schedule,
        ),
        InfoRow(
          label: t('diary.language'),
          value: entry.langCode,
          icon: Icons.language,
        ),
        InfoRow(
          label: t('diary.source'),
          value: entry.sourceType,
          icon: Icons.input,
        ),
        if (entry.moodScore != null)
          InfoRow(
            label: t('diary.mood'),
            value: '${entry.moodScore}',
            icon: Icons.mood,
          ),
        const SizedBox(height: 16),
        Text(t('diary.summary'), style: theme.textTheme.titleMedium),
        const SizedBox(height: 6),
        if (entry.summary != null && entry.summary!.isNotEmpty)
          Text(entry.summary!)
        else
          Text(
            t('diary.no_summary'),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: _summarizing ? null : _summarize,
              icon: const Icon(Icons.summarize_outlined),
              label: Text(t('diary.summarize')),
            ),
            if (entry.summary != null && entry.summary!.isNotEmpty)
              OutlinedButton.icon(
                onPressed: () => unawaited(
                  _speak(_spokenSummary ?? entry.summary!),
                ),
                icon: const Icon(Icons.volume_up_outlined),
                label: Text(t('diary.listen')),
              ),
          ],
        ),
        const SizedBox(height: 16),
        Text(t('diary.similar'), style: theme.textTheme.titleMedium),
        const SizedBox(height: 6),
        if (_similar.isEmpty)
          Text(
            t('diary.no_similar'),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          )
        else
          for (final similar in _similar)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.book_outlined),
              title: Text(
                similar.entry.content.trim(),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${t('diary.score')}: ${similar.score} · '
                '${similar.sharedTags.join(' ')}',
              ),
            ),
        const SizedBox(height: 16),
        Row(
          children: [
            OutlinedButton.icon(
              onPressed: widget.onEdit == null
                  ? null
                  : () => widget.onEdit!(entry),
              icon: const Icon(Icons.edit_outlined),
              label: Text(t('common.edit')),
            ),
            const SizedBox(width: 12),
            OutlinedButton.icon(
              onPressed: _delete,
              icon: const Icon(Icons.delete_outline),
              label: Text(t('diary.delete')),
              style: OutlinedButton.styleFrom(
                foregroundColor: theme.colorScheme.error,
              ),
            ),
          ],
        ),
      ],
    );
  }
}
