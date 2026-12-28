import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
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
  bool _loading = true;
  bool _busy = false;

  int? _openBookId;
  ReaderPosition? _position;
  bool _atBoundary = false;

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
    if (!mounted) return;
    setState(() {
      _books = books;
      _loading = false;
    });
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

  Future<void> _openBook(ReaderBook book) async {
    final service = _service(context);
    final position = await service.openBook(book.id);
    if (!mounted) return;
    setState(() {
      _openBookId = book.id;
      _position = position;
      _atBoundary = false;
    });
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
                              trailing: const Icon(Icons.chevron_right),
                              onTap: () => _openBook(book),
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
      body: ListView(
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
                  onPressed: _closeBook,
                  icon: const Icon(Icons.close),
                  label: Text(t('reader.close_book')),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
