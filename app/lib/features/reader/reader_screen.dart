import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/i18n/number_format.dart';
import '../../core/services/book_import.dart';
import '../../core/services/reader_service.dart';
import '../common/widgets.dart';

/// E-book reader: a library of pasted-text books, read sentence by
/// sentence. The reading position is persisted by [ReaderService] on the
/// book row, so closing a book (or the app) and reopening it resumes
/// exactly where the reader stopped.
class ReaderScreen extends StatefulWidget {
  const ReaderScreen({super.key});

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen> {
  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _authorController = TextEditingController();
  final TextEditingController _textController = TextEditingController();

  List<ReaderBook> _books = const [];
  List<ReaderClip> _clips = const [];
  bool _loading = true;
  bool _busy = false;

  int? _openBookId;
  ReaderPosition? _position;
  Map<int, String> _chapterTitles = const {};
  bool _atBoundary = false;

  int? _openClipId;
  ReaderClip? _currentClip;
  List<ClipSentence> _clipSentences = const [];

  /// True while a read-aloud utterance is sounding; the reading ruler
  /// pauses meanwhile (the spoken sentence guides the eye instead).
  bool _speaking = false;

  ReaderService _service(BuildContext context) =>
      ReaderService(AppScope.of(context).db);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _titleController.dispose();
    _authorController.dispose();
    _textController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final service = _service(context);
    final books = await service.library();
    final clips = await service.listClips();
    if (!mounted) return;
    setState(() {
      _books = books;
      _clips = clips;
      _loading = false;
    });
  }

  /// Speaks [text] through the AppScope TTS backend: any current speech
  /// is stopped first, and TTS errors are swallowed (reading must never
  /// crash because speech is unavailable).
  Future<void> _speak(String text, {String? lang}) async {
    if (text.trim().isEmpty) return;
    final services = AppScope.of(context);
    if (mounted) setState(() => _speaking = true);
    try {
      await services.tts.stop();
      await services.tts.speak(text, lang: lang ?? services.settings.lang);
    } catch (_) {
      // Swallowed like the other screens' TTS error paths.
    } finally {
      if (mounted) setState(() => _speaking = false);
    }
  }

  /// Deletes a library book after an explicit confirmation (the book's
  /// sentences go with it; clips are independent and stay).
  Future<void> _deleteBook(ReaderBook book) async {
    final t = context.tr;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(t('reader.delete_book')),
        content: Text(t('reader.delete_book_confirm')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(t('common.cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(t('common.delete')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final service = _service(context);
    await service.deleteBook(book.id);
    if (!mounted) return;
    showAppSnack(context, t('reader.book_deleted'));
    await _load();
  }

  Future<void> _readAloudBook() async {
    final sentence = _position?.sentenceRow;
    if (sentence == null) return;
    final service = _service(context);
    try {
      final result = await service.readAloud(sentence.id);
      await _speak(result.text, lang: result.langCode);
    } catch (_) {
      // Sentence vanished or TTS unavailable; nothing to announce.
    }
  }

  Future<void> _addBook() async {
    final t = context.tr;
    final title = _titleController.text.trim();
    final author = _authorController.text.trim();
    final text = _textController.text.trim();
    if (title.isEmpty || author.isEmpty || text.isEmpty) {
      showAppSnack(context, t('reader.missing_fields'));
      return;
    }
    final service = _service(context);
    final services = AppScope.of(context);
    setState(() => _busy = true);
    try {
      final bookId = await service.addBook(
        title: title,
        author: author,
        langCode: services.settings.lang,
        textDir: services.i18n.isRtl(services.settings.lang) ? 'rtl' : 'ltr',
      );
      await service.importSentences(bookId, 0, text);
      _titleController.clear();
      _authorController.clear();
      _textController.clear();
      if (!mounted) return;
      showAppSnack(context, t('reader.added'));
      await _load();
    } catch (error) {
      if (mounted) showAppSnack(context, '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Change-set 7: imports a book from a device file (TXT/EPUB/MD via
  /// the system document picker — no storage permission, fully
  /// offline). The parsed chapters go through [ReaderService.importBook],
  /// so the imported book is a normal library book. A cancelled picker
  /// is silent; a file that cannot be read gets the honest failure
  /// message, never a half-imported book.
  Future<void> _importFile() async {
    final t = context.tr;
    if (_busy) return;
    FilePickerResult? picked;
    try {
      picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: BookImport.supportedExtensions,
        withData: true,
      );
    } catch (_) {
      if (mounted) showAppSnack(context, t('reader.import_failed'));
      return;
    }
    final file = picked?.files.single;
    final bytes = file?.bytes;
    if (file == null || bytes == null) return;
    if (!mounted) return;
    final service = _service(context);
    final services = AppScope.of(context);
    setState(() => _busy = true);
    try {
      final data = BookImport.parse(file.name, bytes);
      final lang = data.langCode ?? services.settings.lang;
      await service.importBook(
        title: data.title,
        author: data.author ?? t('reader.unknown_author'),
        langCode: lang,
        textDir: services.i18n.isRtl(lang) ? 'rtl' : 'ltr',
        fileFormat: data.format,
        filePath: file.name,
        chapters: data.chapters,
      );
      if (!mounted) return;
      showAppSnack(context, t('reader.imported'));
      await _load();
    } on FormatException {
      if (mounted) showAppSnack(context, t('reader.import_failed'));
    } catch (error) {
      if (mounted) showAppSnack(context, '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openBook(ReaderBook book) async {
    final service = _service(context);
    final position = await service.openBook(book.id);
    final titles = await service.chapterTitles(book.id);
    if (!mounted) return;
    setState(() {
      _openBookId = book.id;
      _position = position;
      _chapterTitles = titles;
      _atBoundary = false;
    });
  }

  /// Saves the current chapter as a clip (Phase 4: the clip carries
  /// the persisted chapter title).
  Future<void> _saveChapterAsClip() async {
    final bookId = _openBookId;
    final position = _position;
    if (bookId == null || position == null) return;
    final service = _service(context);
    try {
      await service.addClipFromChapter(
        bookId: bookId,
        chapterIndex: position.chapter,
      );
    } on ArgumentError {
      return;
    }
    if (!mounted) return;
    showAppSnack(context, context.tr('reader.chapter_clip_saved'));
    await _load();
  }

  Future<void> _navigate({required bool forward}) async {
    final bookId = _openBookId;
    if (bookId == null) return;
    final service = _service(context);
    final result = forward
        ? await service.nextSentence(bookId)
        : await service.prevSentence(bookId);
    if (!mounted) return;
    if (result.atBoundary) {
      setState(() => _atBoundary = true);
      showAppSnack(
        context,
        context.tr(forward ? 'reader.at_end' : 'reader.at_start'),
      );
      return;
    }
    final position = await service.position(bookId);
    if (!mounted) return;
    setState(() {
      _position = position;
      _atBoundary = false;
    });
  }

  Future<void> _openClip(ReaderClip clip) async {
    final service = _service(context);
    // Fetch the total first, then the full on-the-fly split for the list.
    final probe = await service.clipSentences(clip.id, start: 0, limit: 1);
    final total = probe.isEmpty ? 0 : probe.first.total;
    final sentences = total == 0
        ? const <ClipSentence>[]
        : await service.clipSentences(clip.id, start: 0, limit: total);
    if (!mounted) return;
    setState(() {
      _openClipId = clip.id;
      _currentClip = clip;
      _clipSentences = sentences;
      _atBoundary = false;
    });
  }

  Future<void> _navigateClip({required bool forward}) async {
    final clipId = _openClipId;
    if (clipId == null) return;
    final service = _service(context);
    final result = forward
        ? await service.advanceClip(clipId)
        : await service.retreatClip(clipId);
    if (!mounted) return;
    if (result.atBoundary) {
      setState(() => _atBoundary = true);
      showAppSnack(
        context,
        context.tr(forward ? 'reader.at_end' : 'reader.at_start'),
      );
      return;
    }
    final clip = await service.getClip(clipId);
    if (!mounted) return;
    setState(() {
      _currentClip = clip ?? _currentClip;
      _atBoundary = false;
    });
  }

  Future<void> _jumpToClipSentence(int position) async {
    final clipId = _openClipId;
    if (clipId == null) return;
    final service = _service(context);
    await service.jumpToClipSentence(clipId, position);
    final clip = await service.getClip(clipId);
    if (!mounted) return;
    setState(() {
      _currentClip = clip ?? _currentClip;
      _atBoundary = false;
    });
  }

  Future<void> _readAloudClip() async {
    final clipId = _openClipId;
    if (clipId == null) return;
    final service = _service(context);
    try {
      final result = await service.readAloudClip(clipId);
      await _speak(result.text, lang: result.langCode);
    } catch (_) {
      // Clip vanished or TTS unavailable; nothing to announce.
    }
  }

  Future<void> _deleteClip(ReaderClip clip) async {
    final t = context.tr;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(t('reader.delete_clip')),
        content: Text(t('reader.delete_clip_confirm')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(t('common.cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(t('common.delete')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final service = _service(context);
    await service.deleteClip(clip.id);
    if (!mounted) return;
    setState(() {
      _openClipId = null;
      _currentClip = null;
      _clipSentences = const [];
    });
    showAppSnack(context, t('reader.clip_deleted'));
    await _load();
  }

  void _closeClip() {
    setState(() {
      _openClipId = null;
      _currentClip = null;
      _clipSentences = const [];
      _atBoundary = false;
    });
    _load();
  }

  Future<void> _closeBook() async {
    final bookId = _openBookId;
    if (bookId == null) return;
    final service = _service(context);
    await service.closeBook(bookId);
    if (!mounted) return;
    setState(() {
      _openBookId = null;
      _position = null;
      _atBoundary = false;
    });
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = context.tr;
    if (_openBookId != null) return _buildReadingView(context);
    if (_openClipId != null) return _buildClipReadingView(context);
    return Scaffold(
      appBar: AppBar(title: Text(t('reader.title'))),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          SectionCard(
            title: t('reader.new_book'),
            icon: Icons.library_add_outlined,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _titleController,
                  decoration: InputDecoration(labelText: t('reader.book_title')),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _authorController,
                  decoration: InputDecoration(labelText: t('reader.author')),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _textController,
                  minLines: 5,
                  maxLines: 12,
                  decoration: InputDecoration(
                    labelText: t('reader.text'),
                    hintText: t('reader.text_hint'),
                    alignLabelWithHint: true,
                  ),
                ),
                const SizedBox(height: 10),
                FilledButton.icon(
                  onPressed: _busy ? null : _addBook,
                  icon: const Icon(Icons.add),
                  label: Text(t('reader.add')),
                ),
              ],
            ),
          ),
          SectionCard(
            title: t('reader.import_file'),
            icon: Icons.file_open_outlined,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  t('reader.import_hint'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _importFile,
                  icon: const Icon(Icons.folder_open_outlined),
                  label: Text(t('reader.import_file')),
                ),
              ],
            ),
          ),
          SectionCard(
            title: t('reader.library'),
            icon: Icons.library_books_outlined,
            child: _loading
                ? const LinearProgressIndicator(minHeight: 2)
                : _books.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(vertical: 24),
                        child: Column(
                          children: [
                            Icon(
                              Icons.menu_book_outlined,
                              size: 40,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              t('reader.empty'),
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      )
                    : Column(
                        children: [
                          for (final book in _books)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.menu_book_outlined),
                              title: Text(book.title),
                              subtitle: Text(
                                '${book.author ?? ''} · '
                                '${t('reader.sentence_of', args: {
                                      'current': '${book.totalSentences == 0 ? 0 : book.currentSentence + 1}',
                                      'total': '${book.totalSentences}',
                                    })} · ${t('reader.status_${book.status}')}',
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    tooltip: t('reader.delete_book'),
                                    icon: const Icon(Icons.delete_outline),
                                    onPressed: () => _deleteBook(book),
                                  ),
                                  const Icon(Icons.chevron_right),
                                ],
                              ),
                              onTap: () => _openBook(book),
                            ),
                        ],
                      ),
          ),
          SectionCard(
            title: t('reader.clips'),
            icon: Icons.content_cut_outlined,
            child: _loading
                ? const LinearProgressIndicator(minHeight: 2)
                : _clips.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(vertical: 24),
                        child: Column(
                          children: [
                            Icon(
                              Icons.content_cut_outlined,
                              size: 40,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              t('reader.clips_empty'),
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      )
                    : Column(
                        children: [
                          for (final clip in _clips)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.content_cut_outlined),
                              title: Text(clip.title ?? ''),
                              subtitle: Text(
                                '${(clip.chapterTitle ?? '').isNotEmpty ? '${clip.chapterTitle} · ' : ''}'
                                '${clip.sourceLabel ?? ''} · '
                                '${formatDateTimeForLang(clip.createdAt, AppScope.of(context).settings.lang)} · '
                                '${t('reader.sentence_of', args: {
                                      'current': '${ReaderService.splitSentences(clip.fullText).isEmpty ? 0 : clip.currentSentence + 1}',
                                      'total': '${ReaderService.splitSentences(clip.fullText).length}',
                                    })}',
                              ),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: () => _openClip(clip),
                            ),
                        ],
                      ),
          ),
        ],
      ),
    );
  }

  Widget _buildReadingView(BuildContext context) {
    final t = context.tr;
    final theme = Theme.of(context);
    final position = _position;
    final book = _books.where((b) => b.id == _openBookId).firstOrNull;
    final sentence = position?.sentenceRow;

    return Scaffold(
      appBar: AppBar(
        title: Text(book?.title ?? t('reader.title')),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          tooltip: t('reader.close_book'),
          onPressed: _closeBook,
        ),
      ),
      // The reading view is the app's primary reading surface — the
      // reading ruler belongs here (final screen audit), paused while
      // a sentence is read aloud.
      body: ReadingRulerOverlay.fromSettings(
        settings: AppScope.of(context).settings,
        active: !_speaking,
        child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          SectionCard(
            icon: Icons.menu_book,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (position != null)
                  Text(
                    '${t('reader.chapter', args: {'chapter': '${position.chapter + 1}'})} · '
                    '${t('reader.sentence_of', args: {
                          'current': '${position.ordinal}',
                          'total': '${position.totalSentences}',
                        })}',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.primary,
                    ),
                  ),
                if (position != null &&
                    (_chapterTitles[position.chapter] ?? '').isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    _chapterTitles[position.chapter]!,
                    style: theme.textTheme.titleMedium,
                  ),
                ],
                const SizedBox(height: 12),
                if (position != null && position.totalSentences > 0)
                  LinearProgressIndicator(
                    value: position.totalSentences == 0
                        ? 0
                        : position.ordinal / position.totalSentences,
                  ),
                const SizedBox(height: 16),
                Text(
                  sentence?.text ?? t('reader.no_sentences'),
                  style: theme.textTheme.titleLarge?.copyWith(height: 1.6),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: sentence == null ? null : _readAloudBook,
                  icon: const Icon(Icons.volume_up_outlined),
                  label: Text(t('reader.read_aloud')),
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => _navigate(forward: false),
                        icon: const Icon(Icons.arrow_back),
                        label: Text(t('reader.prev')),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: () => _navigate(forward: true),
                        icon: const Icon(Icons.arrow_forward),
                        label: Text(t('reader.next')),
                      ),
                    ),
                  ],
                ),
                if (_atBoundary) ...[
                  const SizedBox(height: 8),
                  Text(
                    t('reader.position_saved'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                TextButton.icon(
                  onPressed: position == null ? null : _saveChapterAsClip,
                  icon: const Icon(Icons.content_cut_outlined),
                  label: Text(t('reader.save_chapter_clip')),
                ),
                TextButton.icon(
                  onPressed: _closeBook,
                  icon: const Icon(Icons.close),
                  label: Text(t('reader.close_book')),
                ),
              ],
            ),
          ),
        ],
        ),
      ),
    );
  }

  Widget _buildClipReadingView(BuildContext context) {
    final t = context.tr;
    final theme = Theme.of(context);
    final clip = _currentClip;
    final total = _clipSentences.length;
    final position = clip?.currentSentence ?? 0;
    final current =
        (position >= 0 && position < total) ? _clipSentences[position] : null;

    return Scaffold(
      appBar: AppBar(
        title: Text(clip?.title ?? t('reader.clips')),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          tooltip: t('reader.close_book'),
          onPressed: _closeClip,
        ),
      ),
      body: ReadingRulerOverlay.fromSettings(
        settings: AppScope.of(context).settings,
        active: !_speaking,
        child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          SectionCard(
            icon: Icons.content_cut,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  t('reader.sentence_of', args: {
                    'current': '${total == 0 ? 0 : position + 1}',
                    'total': '$total',
                  }),
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
                const SizedBox(height: 12),
                if (total > 0)
                  LinearProgressIndicator(
                    value: (position + 1) / total,
                  ),
                const SizedBox(height: 16),
                Text(
                  current?.text ?? t('reader.no_sentences'),
                  style: theme.textTheme.titleLarge?.copyWith(height: 1.6),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: current == null ? null : _readAloudClip,
                  icon: const Icon(Icons.volume_up_outlined),
                  label: Text(t('reader.read_aloud')),
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => _navigateClip(forward: false),
                        icon: const Icon(Icons.arrow_back),
                        label: Text(t('reader.prev')),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: () => _navigateClip(forward: true),
                        icon: const Icon(Icons.arrow_forward),
                        label: Text(t('reader.next')),
                      ),
                    ),
                  ],
                ),
                if (_atBoundary) ...[
                  const SizedBox(height: 8),
                  Text(
                    t('reader.position_saved'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                ExpansionTile(
                  title: Text(t('reader.sentences')),
                  children: [
                    for (final sentence in _clipSentences)
                      ListTile(
                        dense: true,
                        selected: sentence.position == position,
                        title: Text(sentence.text),
                        subtitle: Text(
                          t('reader.sentence_of', args: {
                            'current': '${sentence.position + 1}',
                            'total': '$total',
                          }),
                        ),
                        onTap: () => _jumpToClipSentence(sentence.position),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                TextButton.icon(
                  onPressed: clip == null ? null : () => _deleteClip(clip),
                  icon: const Icon(Icons.delete_outline),
                  label: Text(t('reader.delete_clip')),
                  style: TextButton.styleFrom(
                    foregroundColor: theme.colorScheme.error,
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
