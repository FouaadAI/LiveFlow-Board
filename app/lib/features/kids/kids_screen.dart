import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/db/content_repository.dart';
import '../../core/i18n/i18n.dart';
import '../common/widgets.dart';

class KidsScreen extends StatefulWidget {
  const KidsScreen({super.key});

  @override
  State<KidsScreen> createState() => _KidsScreenState();
}

class _KidsScreenState extends State<KidsScreen> {
  static const List<String> _candidateLangs = ['de', 'en', 'ar', 'fr', 'es', 'tr', 'it', 'ru'];

  List<String> _languages = const [];
  List<String> _categories = const [];
  List<KidsWord> _words = const [];
  List<AlphabetLetter> _alphabet = const [];
  String? _lang;
  String? _category;
  bool _loading = true;
  final Set<int> _revealed = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _init());
  }

  Future<void> _init() async {
    final services = AppScope.of(context);
    final available = <String>[];
    for (final lang in _candidateLangs) {
      final words = await services.content.searchKidsWords(lang, limit: 1);
      if (words.isNotEmpty) available.add(lang);
    }
    if (!mounted) return;
    final preferred = services.settings.lang;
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
                                      onTap: () => services.tts
                                          .speak(letter.letter, lang: _lang)
                                          .catchError((_) {}),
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
                      SectionCard(
                        title: t('kids.vocabulary'),
                        icon: Icons.style_outlined,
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
                                      subtitle: _revealed.contains(word.id)
                                          ? Text(
                                              word.syllabified != null
                                                  ? '${word.syllabified} · ${word.ttsText ?? word.word}'
                                                  : (word.ttsText ?? word.word),
                                            )
                                          : null,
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
