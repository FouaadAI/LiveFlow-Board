import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../app.dart';
import '../../core/db/content_repository.dart';
import '../../core/i18n/i18n.dart';
import '../../core/i18n/number_format.dart';
import '../../core/services/app_services.dart';
import '../../core/services/kids_progress.dart';
import '../common/widgets.dart';
import 'kids_canvas_screen.dart';

class KidsScreen extends StatefulWidget {
  const KidsScreen({super.key, this.initialLang});

  /// Preferred learning language (voice intent `kids_open`): honored
  /// when the kids content exists in it, otherwise the usual resolution
  /// (settings language → first available) applies.
  final String? initialLang;

  @override
  State<KidsScreen> createState() => _KidsScreenState();
}

class _KidsScreenState extends State<KidsScreen> {
  List<String> _languages = const [];
  List<String> _categories = const [];
  List<KidsWord> _words = const [];
  List<AlphabetLetter> _alphabet = const [];
  String? _lang;
  String? _category;
  bool _loading = true;
  final Set<int> _revealed = {};

  /// Single local child profile (Python's kid_profile_id); the app has no
  /// multi-profile concept yet, so progress is stored under profile 1.
  static const int _kidProfileId = 1;

  List<KidsProgressEntry> _progress = const [];
  int _totalStarsValue = 0;
  KidsProgressService? _progressService;

  /// Table-backed progress service over the app DB's `kids_progress`
  /// table (schema v3; see kids_progress.dart).
  KidsProgressService _progressSvc(AppServices services) {
    return _progressService ??= KidsProgressService(services.db.db);
  }

  int _starsFor(String activityType, String itemKey) {
    for (final entry in _progress) {
      if (entry.activityType == activityType && entry.itemKey == itemKey) {
        return entry.stars;
      }
    }
    return 0;
  }

  int get _totalStars => _totalStarsValue;

  Future<void> _loadProgress(AppServices services) async {
    final service = _progressSvc(services);
    _progress = await service.getProgress(_kidProfileId);
    _totalStarsValue = await service.totalStars(_kidProfileId);
    if (mounted) setState(() {});
  }

  /// Opens the drawing studio; its files live in `<dataRoot>/kids_canvas`.
  Future<void> _openCanvas() async {
    final services = AppScope.of(context);
    final dir = Directory(p.join(services.dataRoot, 'kids_canvas'));
    await dir.create(recursive: true);
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => KidsCanvasScreen(canvasDir: dir),
      ),
    );
  }

  /// Records a practice result (stars = MAX, attempts + 1 — see
  /// kids_progress.dart) and reloads the progress rows.
  Future<KidsProgressResult> _record(
    AppServices services, {
    required String activityType,
    required String itemKey,
    required int stars,
  }) async {
    final result = await _progressSvc(services).recordProgress(
      kidProfileId: _kidProfileId,
      activityType: activityType,
      itemKey: itemKey,
      starsEarned: stars,
    );
    if (result.ok) await _loadProgress(services);
    return result;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _init());
  }

  Future<void> _init() async {
    final services = AppScope.of(context);
    await _loadProgress(services);
    // The language list comes from the database itself (Stufe 0, Fix 4) —
    // the old hardcoded 8-language candidate list made 32 of the 40
    // database languages unreachable and silently served German to e.g.
    // Persian users although their words were in the DB all along.
    final preferred = widget.initialLang ?? services.settings.lang;
    final available = await services.content
        .availableKidsLanguages(preferredLang: preferred);
    if (!mounted) return;
    final base = preferred.split('-').first;
    final lang = available.contains(preferred)
        ? preferred
        : available.contains(base)
            ? base
            : (available.isNotEmpty ? available.first : null);
    setState(() {
      _languages = available;
      _lang = lang;
      _loading = false;
    });
    if (lang != null) await _selectLanguage(lang);
  }

  Future<void> _selectLanguage(String lang) async {
    final services = AppScope.of(context);
    final categories = await services.content.kidsCategories(lang);
    final alphabet = await services.content.listAlphabet(lang);
    final category = _category != null && categories.contains(_category)
        ? _category
        : (categories.isNotEmpty ? categories.first : null);
    final words = await services.content.searchKidsWords(
      lang,
      category: category,
      limit: 40,
    );
    if (!mounted) return;
    setState(() {
      _lang = lang;
      _categories = categories;
      _category = category;
      _alphabet = alphabet;
      _words = words;
      _revealed.clear();
    });
  }

  Future<void> _selectCategory(String category) async {
    final services = AppScope.of(context);
    final lang = _lang;
    if (lang == null) return;
    final words = await services.content.searchKidsWords(
      lang,
      category: category,
      limit: 40,
    );
    if (!mounted) return;
    setState(() {
      _category = category;
      _words = words;
      _revealed.clear();
    });
  }

  /// Alphabet practice: speak the letter and record the attempt
  /// (activity `alphabet_trace`, 1 star — Python record_progress).
  Future<void> _practiceLetter(AlphabetLetter letter) async {
    final services = AppScope.of(context);
    unawaitedRecordLetter(services, letter);
    try {
      await services.tts.speak(letter.letter, lang: _lang);
    } catch (_) {}
  }

  void unawaitedRecordLetter(AppServices services, AlphabetLetter letter) {
    _record(
      services,
      activityType: 'alphabet_trace',
      itemKey: letter.letter,
      stars: 1,
    );
  }

  /// Word practice: the child hears the word (TTS), then awards itself
  /// 1–3 stars; stars keep the MAX and attempts grow (kids_progress.dart).
  Future<void> _practiceWord(KidsWord word, int stars) async {
    final services = AppScope.of(context);
    final t = context.tr;
    await _record(
      services,
      activityType: 'vocab_repeat',
      itemKey: word.conceptKey,
      stars: stars,
    );
    await _speak(word);
    if (mounted) {
      showAppSnack(
        context,
        '${t('kids.practice')}: ${'★' * _starsFor('vocab_repeat', word.conceptKey)}'
        '${'☆' * (3 - _starsFor('vocab_repeat', word.conceptKey))}',
      );
    }
  }

  Future<void> _speak(KidsWord word) async {
    final services = AppScope.of(context);
    final t = context.tr;
    try {
      await services.tts.speak(
        word.ttsText ?? word.word,
        lang: _lang ?? services.settings.lang,
      );
    } catch (_) {
      if (mounted) showAppSnack(context, t('voice.unavailable'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final t = context.tr;
    final theme = Theme.of(context);

    if (!services.content.hasKids) {
      return Scaffold(
        appBar: AppBar(title: Text(t('kids.title'))),
        body: EmptyHint(
          icon: Icons.child_care,
          title: t('kids.no_pack'),
          message: t('recipes.install_hint'),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: Text(t('kids.title'))),
      body: ReadingRulerOverlay(
        enabled: services.settings.readingRuler,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _lang == null
                ? EmptyHint(icon: Icons.child_care, title: t('kids.no_pack'))
                : ListView(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                    children: [
                      if (_languages.length > 1)
                        SectionCard(
                          title: t('settings.language'),
                          icon: Icons.language,
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final lang in _languages)
                                ChoiceChip(
                                  label: Text(services.i18n.languageName(lang)),
                                  selected: _lang == lang,
                                  onSelected: (_) => _selectLanguage(lang),
                                ),
                            ],
                          ),
                        ),
                      if (_alphabet.isNotEmpty)
                        SectionCard(
                          title: t('kids.alphabet'),
                          icon: Icons.abc,
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                for (final letter in _alphabet)
                                  Padding(
                                    padding: const EdgeInsetsDirectional.only(end: 8),
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(14),
                                      onTap: () => _practiceLetter(letter),
                                      child: Container(
                                        width: 56,
                                        padding: const EdgeInsets.symmetric(vertical: 10),
                                        decoration: BoxDecoration(
                                          color: theme.colorScheme.primaryContainer,
                                          borderRadius: BorderRadius.circular(14),
                                        ),
                                        child: Column(
                                          children: [
                                            Text(
                                              letter.letter,
                                              style: theme.textTheme.headlineSmall?.copyWith(
                                                fontWeight: FontWeight.w700,
                                                color: theme.colorScheme.onPrimaryContainer,
                                              ),
                                            ),
                                            if (letter.exampleWord != null)
                                              Text(
                                                letter.exampleWord!,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: theme.textTheme.labelSmall?.copyWith(
                                                  color: theme.colorScheme.onPrimaryContainer,
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      if (_categories.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final category in _categories)
                                ChoiceChip(
                                  label: Text(category),
                                  selected: _category == category,
                                  onSelected: (_) => _selectCategory(category),
                                ),
                            ],
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text(
                          '${t('kids.practice_total')}: ${formatIntForLang(_totalStars, context.lang)} ★',
                          style: theme.textTheme.titleSmall,
                        ),
                      ),
                      SectionCard(
                        title: t('kids.canvas'),
                        icon: Icons.brush,
                        child: SizedBox(
                          width: double.infinity,
                          child: FilledButton.tonalIcon(
                            onPressed: _openCanvas,
                            icon: const Icon(Icons.draw_outlined),
                            label: Text(t('kids.canvas')),
                          ),
                        ),
                      ),
                      SectionCard(
                        title: t('kids.vocabulary'),
                        icon: Icons.style_outlined,
                        trailing: StatusPill(
                          label: '★ ${formatIntForLang(_totalStars, context.lang)}',
                          color: Colors.amber,
                          icon: Icons.star,
                        ),
                        child: _words.isEmpty
                            ? Text(t('common.no_data'), style: theme.textTheme.bodyMedium)
                            : Column(
                                children: [
                                  for (final word in _words)
                                    ListTile(
                                      contentPadding: EdgeInsets.zero,
                                      leading: Text(
                                        word.emojiChar ?? '⭐',
                                        style: const TextStyle(fontSize: 28),
                                      ),
                                      title: Text(
                                        [
                                          if (word.article != null) word.article!,
                                          word.word,
                                        ].join(' '),
                                        style: theme.textTheme.titleMedium,
                                      ),
                                      trailing: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          IconButton(
                                            tooltip: t('kids.reveal'),
                                            icon: const Icon(Icons.visibility_outlined),
                                            onPressed: () => setState(() {
                                              if (!_revealed.add(word.id)) {
                                                _revealed.remove(word.id);
                                              }
                                            }),
                                          ),
                                          IconButton(
                                            tooltip: t('mushaf.play'),
                                            icon: const Icon(Icons.volume_up_outlined),
                                            onPressed: () => _speak(word),
                                          ),
                                        ],
                                      ),
                                      // Practice row: self-awarded stars
                                      // (1–3) recorded via record_progress
                                      // semantics; filled stars show the
                                      // stored MAX for this word.
                                      subtitle: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          if (_revealed.contains(word.id))
                                            Text(
                                              word.syllabified != null
                                                  ? '${word.syllabified} · ${word.ttsText ?? word.word}'
                                                  : (word.ttsText ?? word.word),
                                            ),
                                          Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(
                                                t('kids.practice'),
                                                style: theme.textTheme.labelSmall,
                                              ),
                                              for (var star = 1; star <= 3; star++)
                                                IconButton(
                                                  tooltip: '${t('kids.stars')}: $star',
                                                  visualDensity: VisualDensity.compact,
                                                  icon: Icon(
                                                    star <=
                                                            _starsFor('vocab_repeat',
                                                                word.conceptKey)
                                                        ? Icons.star
                                                        : Icons.star_border,
                                                    color: Colors.amber,
                                                    size: 20,
                                                  ),
                                                  onPressed: () =>
                                                      _practiceWord(word, star),
                                                ),
                                            ],
                                          ),
                                        ],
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
