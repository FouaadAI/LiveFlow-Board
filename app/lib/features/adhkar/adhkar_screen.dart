import 'dart:async';

import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/db/content_repository.dart';
import '../../core/i18n/i18n.dart';
import '../../core/i18n/number_format.dart';
import '../../core/services/app_services.dart';
import '../common/widgets.dart';

/// The Adhkar screen: the supplications of the sacred content pack
/// (267 in the shipped data), grouped by their database categories.
/// Each item shows the Arabic text, its transliteration where the data
/// carries one, and the translation resolved through the stage-0
/// language routing (an installed `adhkar.<lang>` pack overlaid by
/// [ContentRepository.listAdhkar], then the base-DB translations) —
/// where no translation exists for the app language the item honestly
/// shows Arabic only plus a note; there is NO silent English fallback.
/// The repeat counter is tap-to-count toward the item's data-driven
/// target; counts are session state (a dhikr round is an in-the-moment
/// activity — only Quran bookmarks persist). Speaking goes through the
/// shared speech service, in Arabic.
class AdhkarScreen extends StatefulWidget {
  const AdhkarScreen({super.key});

  @override
  State<AdhkarScreen> createState() => _AdhkarScreenState();
}

class _AdhkarScreenState extends State<AdhkarScreen> {
  bool _loading = true;
  List<AdhkarCategory> _categories = const [];
  List<AdhkarItem> _items = const [];

  /// Per-item tap counts, keyed by item id.
  final Map<int, int> _counts = {};

  /// The item currently being spoken, if any.
  int? _speakingId;
  AppServices? _services;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _init());
  }

  @override
  void dispose() {
    final services = _services;
    if (services != null) unawaited(services.tts.stop());
    super.dispose();
  }

  Future<void> _init() async {
    final services = AppScope.of(context);
    _services = services;
    if (!services.content.hasSacred) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final lang = services.settings.lang;
    final categories = await services.content.listAdhkarCategories();
    // limit: null — the whole stock. A display cap would hide adhkar.
    final items = await services.content.listAdhkar(limit: null, langCode: lang);
    if (!mounted) return;
    setState(() {
      _categories = categories;
      _items = items;
      _loading = false;
    });
  }

  /// Translation for [item] in the app language: the merged translations
  /// map in the chain exact code -> base language (the stage-0 overlay
  /// already wrote pack texts into this map). Null/empty values (the
  /// shipped base data is full of them) are skipped; null overall means
  /// "no translation in this language" and the card says so honestly.
  String? _translationFor(AdhkarItem item) {
    final lang = _services?.settings.lang ?? 'en';
    for (final candidate in [lang, lang.split('-').first]) {
      final value = item.translations[candidate];
      if (value is String && value.isNotEmpty) return value;
    }
    return null;
  }

  void _increment(AdhkarItem item) {
    final target = item.repeatCount < 1 ? 1 : item.repeatCount;
    final current = _counts[item.id] ?? 0;
    if (current >= target) return;
    setState(() => _counts[item.id] = current + 1);
  }

  Future<void> _toggleSpeak(AdhkarItem item) async {
    final services = _services;
    if (services == null) return;
    if (_speakingId == item.id) {
      await services.tts.stop();
      if (mounted) setState(() => _speakingId = null);
      return;
    }
    // The dhikr text is Arabic regardless of the UI language.
    if (mounted) setState(() => _speakingId = item.id);
    await services.tts.speak(item.textAr, lang: 'ar');
    if (mounted && _speakingId == item.id) {
      setState(() => _speakingId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final t = context.tr;
    final settings = services.settings;

    if (!services.content.hasSacred) {
      return Scaffold(
        appBar: AppBar(title: Text(t('adhkar.title'))),
        body: EmptyHint(
          icon: Icons.self_improvement,
          title: t('adhkar.title'),
          message: t('recipes.install_hint'),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(t('adhkar.title')),
        actions: [
          if (_items.isNotEmpty)
            IconButton(
              tooltip: t('adhkar.reset_progress'),
              onPressed: () => setState(_counts.clear),
              icon: const Icon(Icons.restart_alt),
            ),
        ],
      ),
      // Reading screen (long Arabic texts): the reading ruler belongs
      // here — paused while a dhikr is being spoken, like the Mushaf
      // pauses it during recitation.
      body: ReadingRulerOverlay.fromSettings(
        settings: settings,
        active: _speakingId == null,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _items.isEmpty
            ? EmptyHint(
                icon: Icons.self_improvement,
                title: t('adhkar.title'),
                message: t('recipes.install_hint'),
              )
            : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                for (final group in _grouped().entries) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
                    child: Text(
                      group.key.titleFor(settings.lang),
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  for (final item in group.value)
                    _AdhkarCard(
                      item: item,
                      translation: _translationFor(item),
                      count: _counts[item.id] ?? 0,
                      speaking: _speakingId == item.id,
                      textScale: settings.fontScaleFactor,
                      progressLabel: t('adhkar.progress', args: {
                        'count': formatIntForLang(
                          _counts[item.id] ?? 0,
                          settings.lang,
                        ),
                        'total': formatIntForLang(
                          item.repeatCount < 1 ? 1 : item.repeatCount,
                          settings.lang,
                        ),
                      }),
                      missingLabel: t('adhkar.translation_missing'),
                      speakLabel: t('mushaf.tts_fallback'),
                      stopLabel: t('mushaf.stop'),
                      resetLabel: t('common.reset'),
                      onTap: () => _increment(item),
                      onReset: () => setState(() => _counts.remove(item.id)),
                      onSpeak: () => unawaited(_toggleSpeak(item)),
                    ),
                ],
              ],
            ),
      ),
    );
  }

  /// Items grouped by their category, in category display order; items
  /// whose category is unknown (or when the DB has no categories at
  /// all) form one group under a synthetic slug category.
  Map<AdhkarCategory, List<AdhkarItem>> _grouped() {
    final bySlug = {for (final c in _categories) c.slug: c};
    final groups = <AdhkarCategory, List<AdhkarItem>>{};
    for (final item in _items) {
      final category =
          bySlug[item.categorySlug] ?? const AdhkarCategory(id: 0, slug: '');
      groups.putIfAbsent(category, () => []).add(item);
    }
    return groups;
  }
}

class _AdhkarCard extends StatelessWidget {
  const _AdhkarCard({
    required this.item,
    required this.translation,
    required this.count,
    required this.speaking,
    required this.textScale,
    required this.progressLabel,
    required this.missingLabel,
    required this.speakLabel,
    required this.stopLabel,
    required this.resetLabel,
    required this.onTap,
    required this.onReset,
    required this.onSpeak,
  });

  final AdhkarItem item;
  final String? translation;
  final int count;
  final bool speaking;
  final double textScale;
  final String progressLabel;
  final String missingLabel;
  final String speakLabel;
  final String stopLabel;
  final String resetLabel;
  final VoidCallback onTap;
  final VoidCallback onReset;
  final VoidCallback onSpeak;

  @override
  Widget build(BuildContext context) {
    final target = item.repeatCount < 1 ? 1 : item.repeatCount;
    final done = count >= target;
    final transliteration = item.transliteration;
    final reference = item.referenceSource;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      item.textAr,
                      textAlign: TextAlign.right,
                      textDirection: TextDirection.rtl,
                      style: TextStyle(fontSize: 20 * textScale),
                    ),
                  ),
                  IconButton(
                    tooltip: speaking ? stopLabel : speakLabel,
                    onPressed: onSpeak,
                    icon: Icon(
                      speaking ? Icons.stop_circle_outlined : Icons.volume_up_outlined,
                    ),
                  ),
                ],
              ),
              if (transliteration != null && transliteration.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  transliteration,
                  style: const TextStyle(fontStyle: FontStyle.italic),
                ),
              ],
              const SizedBox(height: 6),
              if (translation != null)
                Text(translation!)
              else
                Text(
                  missingLabel,
                  style: TextStyle(
                    fontStyle: FontStyle.italic,
                    color: Theme.of(context).textTheme.bodySmall?.color,
                  ),
                ),
              if (reference != null && reference.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(reference, style: Theme.of(context).textTheme.bodySmall),
              ],
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: LinearProgressIndicator(
                      value: count / target,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    progressLabel,
                    style: TextStyle(
                      fontWeight: done ? FontWeight.bold : FontWeight.normal,
                    ),
                  ),
                  IconButton(
                    tooltip: resetLabel,
                    onPressed: onReset,
                    icon: const Icon(Icons.restart_alt, size: 20),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
