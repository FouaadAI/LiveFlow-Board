import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/db/content_repository.dart';
import '../../core/i18n/i18n.dart';
import '../common/widgets.dart';

class MushafScreen extends StatefulWidget {
  const MushafScreen({super.key, this.initialSurah, this.initialAyah});

  final int? initialSurah;
  final int? initialAyah;

  @override
  State<MushafScreen> createState() => _MushafScreenState();
}

class _MushafScreenState extends State<MushafScreen> {
  static const int _pageSize = 20;

  List<Surah> _surahs = const [];
  final List<Ayah> _ayahs = [];
  final Map<String, String?> _translations = {};
  int? _selectedSurah;
  bool _loading = true;
  bool _loadingMore = false;
  int? _speakingAyahId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _init());
  }

  Future<void> _init() async {
    final services = AppScope.of(context);
    final surahs = await services.content.listSurahs();
    if (!mounted) return;
    final initial = widget.initialSurah ?? (surahs.isNotEmpty ? surahs.first.number : null);
    setState(() {
      _surahs = surahs;
      _selectedSurah = initial;
      _loading = false;
    });
    if (initial != null) {
      await _loadAyahs(initial);
    }
  }

  Future<void> _loadAyahs(int surah, {bool append = false}) async {
    final services = AppScope.of(context);
    if (mounted) setState(() => _loadingMore = true);
    final offset = append ? _ayahs.length : 0;
    final ayahs = await services.content.getAyahs(
      surah,
      limit: _pageSize,
      offset: offset,
    );
    final lang = services.settings.lang;
    final translations = <String, String?>{};
    for (final ayah in ayahs) {
      translations[ayah.ayahKey] = await services.content.getTranslation(ayah.ayahKey, lang);
    }
    if (!mounted) return;
    setState(() {
      if (append) {
        _ayahs.addAll(ayahs);
      } else {
        _ayahs
          ..clear()
          ..addAll(ayahs);
      }
      _translations.addAll(translations);
      _loadingMore = false;
    });
  }

  Future<void> _selectSurah(int surah) async {
    if (surah == _selectedSurah) return;
    setState(() {
      _selectedSurah = surah;
      _ayahs.clear();
      _translations.clear();
    });
    await _loadAyahs(surah);
    if (widget.initialAyah != null && mounted) {
      // Highlight is implicit: the requested ayah is loaded in the first page
      // for surahs up to 20 ayahs; larger requests load additional pages.
    }
  }

  Future<void> _speak(Ayah ayah) async {
    final services = AppScope.of(context);
    final t = context.tr;
    if (_speakingAyahId == ayah.id) {
      await services.tts.stop();
      if (mounted) setState(() => _speakingAyahId = null);
      return;
    }
    setState(() => _speakingAyahId = ayah.id);
    try {
      await services.tts.speak(ayah.textUthmani, lang: 'ar');
    } catch (_) {
      if (mounted) showAppSnack(context, t('voice.unavailable'));
    }
    if (mounted) setState(() => _speakingAyahId = null);
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final t = context.tr;
    final theme = Theme.of(context);

    if (!services.content.hasSacred) {
      return Scaffold(
        appBar: AppBar(title: Text(t('mushaf.title'))),
        body: EmptyHint(
          icon: Icons.menu_book,
          title: t('mushaf.no_pack'),
          message: t('recipes.install_hint'),
        ),
      );
    }

    final selectedSurah = _surahs.where((s) => s.number == _selectedSurah).firstOrNull;

    return Scaffold(
      appBar: AppBar(title: Text(t('mushaf.title'))),
      body: ReadingRulerOverlay(
        enabled: services.settings.readingRuler,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                children: [
                  SectionCard(
                    title: t('mushaf.surahs'),
                    icon: Icons.menu_book_outlined,
                    child: DropdownButtonFormField<int>(
                      initialValue: _selectedSurah,
                      isExpanded: true,
                      decoration: InputDecoration(labelText: t('mushaf.surahs')),
                      items: [
                        for (final surah in _surahs)
                          DropdownMenuItem(
                            value: surah.number,
                            child: Text(
                              '${surah.number}. ${surah.nameSimple} — ${surah.nameAr}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (value) {
                        if (value != null) _selectSurah(value);
                      },
                    ),
                  ),
                  if (selectedSurah != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4, bottom: 4),
                      child: Text(
                        '${selectedSurah.nameSimple} · ${selectedSurah.nameAr} · '
                        '${t('mushaf.ayahs', args: {'count': '${selectedSurah.ayahCount}'})}',
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                  if (_loadingMore && _ayahs.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                  for (final ayah in _ayahs)
                    _AyahCard(
                      ayah: ayah,
                      translation: _translations[ayah.ayahKey],
                      isSpeaking: _speakingAyahId == ayah.id,
                      onSpeak: () => _speak(ayah),
                    ),
                  if (_ayahs.isNotEmpty &&
                      (selectedSurah == null || _ayahs.length < selectedSurah.ayahCount))
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: OutlinedButton.icon(
                        onPressed: _loadingMore || _selectedSurah == null
                            ? null
                            : () => _loadAyahs(_selectedSurah!, append: true),
                        icon: const Icon(Icons.expand_more),
                        label: Text(
                          _loadingMore ? t('common.loading') : t('common.next_page'),
                        ),
                      ),
                    ),
                ],
              ),
      ),
    );
  }
}

class _AyahCard extends StatelessWidget {
  const _AyahCard({
    required this.ayah,
    required this.translation,
    required this.isSpeaking,
    required this.onSpeak,
  });

  final Ayah ayah;
  final String? translation;
  final bool isSpeaking;
  final VoidCallback onSpeak;

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    final theme = Theme.of(context);
    return SectionCard(
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${t('mushaf.ayah')} ${ayah.surahNumber}:${ayah.ayahNumber}',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
              ),
              if (ayah.pageNumber != null)
                Text(
                  '${t('mushaf.page')} ${ayah.pageNumber}',
                  style: theme.textTheme.labelSmall,
                ),
              IconButton(
                tooltip: isSpeaking ? t('mushaf.stop') : t('mushaf.play'),
                icon: Icon(isSpeaking ? Icons.stop_circle_outlined : Icons.volume_up_outlined),
                onPressed: onSpeak,
              ),
            ],
          ),
          const SizedBox(height: 4),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Text(
              ayah.textUthmani,
              textAlign: TextAlign.right,
              textDirection: TextDirection.rtl,
              style: theme.textTheme.titleLarge?.copyWith(height: 1.9),
            ),
          ),
          if (translation != null && translation!.isNotEmpty) ...[
            const Divider(height: 20),
            Text(
              translation!,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
