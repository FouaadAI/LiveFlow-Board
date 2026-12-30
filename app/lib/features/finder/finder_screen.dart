import 'dart:async';

import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/runtime/voice_pipeline.dart';
import '../../core/services/app_services.dart';
import '../../core/services/quick_finder.dart';
import '../common/widgets.dart';

/// The QuickFinder screen ("Was habe ich verlegt?", Python
/// `modules/quick_finder.py`): remember where things are and ask for
/// them later — by typing or dictating a whole sentence ("Merke:
/// Reisepass in der blauen Mappe" / "Wo liegt der Reisepass?"), which
/// the module's own de/en/ar parser understands, or through the plain
/// item/place fields. A found location is shown big and can be read
/// aloud through the shared speech service — the core's "große Anzeige
/// + Vorlesen".
class FinderScreen extends StatefulWidget {
  const FinderScreen({super.key});

  @override
  State<FinderScreen> createState() => _FinderScreenState();
}

class _FinderScreenState extends State<FinderScreen> {
  final _sentenceController = TextEditingController();
  final _itemController = TextEditingController();
  final _placeController = TextEditingController();

  QuickFinderService? _service;
  AppServices? _services;
  List<FinderEntry> _entries = const [];
  bool _loading = true;
  bool _listening = false;

  /// The current answer area state: a spoken-style result line plus
  /// whether it was an exact hit (fuzzy hits are labelled as such).
  String? _answerText;
  bool _answerFuzzy = false;

  QuickFinderService get _finder =>
      _service ??= QuickFinderService(AppScope.of(context).db.db);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _sentenceController.dispose();
    _itemController.dispose();
    _placeController.dispose();
    final services = _services;
    if (services != null) unawaited(services.tts.stop());
    super.dispose();
  }

  Future<void> _load() async {
    _services = AppScope.of(context);
    final entries = await _finder.listAll();
    if (!mounted) return;
    setState(() {
      _entries = entries;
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
      _sentenceController.text = outcome.text!;
      _sentenceController.selection = TextSelection.collapsed(
        offset: _sentenceController.text.length,
      );
    } catch (_) {
      if (mounted) showAppSnack(context, t('voice.unavailable'));
    } finally {
      if (mounted) setState(() => _listening = false);
    }
  }

  Future<void> _rememberSentence() async {
    final t = context.tr;
    final entry = await _finder.rememberUtterance(_sentenceController.text);
    if (!mounted) return;
    if (entry == null) {
      showAppSnack(context, t('finder.not_understood'));
      return;
    }
    _sentenceController.clear();
    setState(() {
      _answerText = t('finder.noted', args: {
        'item': entry.item,
        'place': entry.place,
      });
      _answerFuzzy = false;
    });
    await _load();
  }

  Future<void> _askSentence() async {
    final services = AppScope.of(context);
    final t = context.tr;
    final lookup = await _finder.answerUtterance(_sentenceController.text);
    if (!mounted) return;
    if (lookup == null) {
      showAppSnack(context, t('finder.not_understood'));
      return;
    }
    final entry = lookup.entry;
    if (lookup.kind == FinderMatchKind.unknown || entry == null) {
      setState(() {
        _answerText = t('finder.not_found', args: {'item': lookup.query});
        _answerFuzzy = false;
      });
      return;
    }
    final line = t('finder.found', args: {
      'item': entry.item,
      'place': entry.place,
    });
    setState(() {
      _answerText = line;
      _answerFuzzy = lookup.kind == FinderMatchKind.fuzzy;
    });
    // The core reads the answer aloud; the big display stays for the
    // eyes. Speech is best-effort and never blocks the answer.
    unawaited(services.tts.speak(line, lang: services.settings.lang));
  }

  Future<void> _saveFields() async {
    final t = context.tr;
    try {
      final entry = await _finder.remember(
        item: _itemController.text,
        place: _placeController.text,
      );
      if (!mounted) return;
      _itemController.clear();
      _placeController.clear();
      setState(() {
        _answerText = t('finder.noted', args: {
          'item': entry.item,
          'place': entry.place,
        });
        _answerFuzzy = false;
      });
      await _load();
    } on ArgumentError {
      if (mounted) showAppSnack(context, t('finder.fields_required'));
    }
  }

  Future<void> _edit(FinderEntry entry) async {
    final t = context.tr;
    final itemController = TextEditingController(text: entry.item);
    final placeController = TextEditingController(text: entry.place);
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(t('common.edit')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: itemController,
              decoration: InputDecoration(labelText: t('finder.item_label')),
            ),
            TextField(
              controller: placeController,
              decoration: InputDecoration(labelText: t('finder.place_label')),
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
            child: Text(t('common.save')),
          ),
        ],
      ),
    );
    if (saved != true || !mounted) return;
    try {
      await _finder.updateEntry(
        entry.id,
        item: itemController.text,
        place: placeController.text,
      );
      await _load();
    } on ArgumentError {
      if (mounted) showAppSnack(context, t('finder.fields_required'));
    }
  }

  Future<void> _delete(FinderEntry entry) async {
    await _finder.deleteEntry(entry.id);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(t('finder.title'))),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                SectionCard(
                  title: t('finder.sentence_title'),
                  icon: Icons.record_voice_over_outlined,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: _sentenceController,
                        decoration: InputDecoration(
                          labelText: t('finder.sentence_label'),
                          hintText: t('finder.sentence_hint'),
                          suffixIcon: IconButton(
                            tooltip: t('common.voice'),
                            onPressed: _listening ? null : _dictate,
                            icon: Icon(
                              _listening ? Icons.mic : Icons.mic_none,
                            ),
                          ),
                        ),
                        onSubmitted: (_) => _askSentence(),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: _rememberSentence,
                              icon: const Icon(Icons.bookmark_add_outlined),
                              label: Text(t('finder.remember_button')),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _askSentence,
                              icon: const Icon(Icons.search),
                              label: Text(t('finder.ask_button')),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (_answerText != null)
                  SectionCard(
                    highlighted: true,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (_answerFuzzy)
                          StatusPill(
                            label: t('finder.fuzzy_hint'),
                            color: Colors.orange,
                            icon: Icons.help_outline,
                          ),
                        if (_answerFuzzy) const SizedBox(height: 8),
                        Text(
                          _answerText!,
                          style: theme.textTheme.headlineSmall,
                        ),
                      ],
                    ),
                  ),
                SectionCard(
                  title: t('finder.manual_title'),
                  icon: Icons.edit_outlined,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: _itemController,
                        decoration: InputDecoration(
                          labelText: t('finder.item_label'),
                        ),
                      ),
                      TextField(
                        controller: _placeController,
                        decoration: InputDecoration(
                          labelText: t('finder.place_label'),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: FilledButton.icon(
                          onPressed: _saveFields,
                          icon: const Icon(Icons.save_outlined),
                          label: Text(t('common.save')),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  t('finder.list_title'),
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                if (_entries.isEmpty)
                  EmptyHint(
                    icon: Icons.find_in_page_outlined,
                    title: t('finder.title'),
                    message: t('finder.empty'),
                  )
                else
                  for (final entry in _entries)
                    Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        title: Row(
                          children: [
                            Flexible(child: Text(entry.item)),
                            if (entry.langCode.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              StatusPill(
                                label: entry.langCode.toUpperCase(),
                                color: theme.colorScheme.onSurfaceVariant,
                                icon: Icons.language_outlined,
                              ),
                            ],
                          ],
                        ),
                        subtitle: Text(entry.place),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: t('common.edit'),
                              onPressed: () => _edit(entry),
                              icon: const Icon(Icons.edit_outlined),
                            ),
                            IconButton(
                              tooltip: t('common.delete'),
                              onPressed: () => _delete(entry),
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
