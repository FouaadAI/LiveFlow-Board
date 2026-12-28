import 'dart:async';

import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/audio/mushaf_audio_controller.dart';
import '../../core/db/content_repository.dart';
import '../../core/i18n/i18n.dart';
import '../../core/services/app_services.dart';
import '../common/widgets.dart';

/// Which per-ayah speech button an utterance belongs to: the Arabic text
/// or the translation shown on the same card. One shared speaking state
/// covers both — only one utterance can run at a time.
enum _SpeakTarget { arabic, translation }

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
  final Map<String, TranslationResult?> _translations = {};
  final Map<String, GlobalKey> _ayahKeys = {};
  final ScrollController _scrollController = ScrollController();
  int? _selectedSurah;
  bool _loading = true;
  bool _loadingMore = false;
  int? _speakingAyahId;
  _SpeakTarget? _speakingTarget;

  /// Guards the speaking state against stale `speak()` completions: when
  /// an utterance is stopped or replaced, the counter moves on and the
  /// old future's continuation must not clear the newer state.
  int _speakInvocation = 0;
  AppServices? _services;

  /// The ayah the view was last auto-scrolled to during playback.
  String? _followedAyahKey;
  bool _following = false;

  MushafAudioController get _player => _services!.mushafPlayer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _init());
  }

  @override
  void dispose() {
    final services = _services;
    if (services != null) {
      services.mushafPlayer.removeListener(_onPlayerChanged);
      unawaited(services.mushafPlayer.stop());
    }
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    final services = AppScope.of(context);
    _services = services;
    services.mushafPlayer.addListener(_onPlayerChanged);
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
      await _player.loadSurah(initial, initialAyah: widget.initialAyah);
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
    final translations = <String, TranslationResult?>{};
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
      _ayahKeys.clear();
      _followedAyahKey = null;
    });
    await _loadAyahs(surah);
    await _player.loadSurah(surah);
  }

  GlobalKey _keyFor(String ayahKey) =>
      _ayahKeys.putIfAbsent(ayahKey, () => GlobalKey());

  /// Honest label for a foreign-language translation fallback
  /// ("Translation: English") — shown instead of silently presenting
  /// e.g. the English text to a Persian user (Stufe 0, Fix 3).
  String? _translationNote(BuildContext context, TranslationResult? result) {
    if (result == null || !result.isFallback) return null;
    final parts = result.actualLang.split('-');
    final displayCode = parts.length == 1
        ? result.actualLang
        : '${parts.first}-${parts.sublist(1).map((e) => e.toUpperCase()).join('-')}';
    return context.tr(
      'mushaf.translation_language_note',
      args: {'lang': context.i18n.languageName(displayCode)},
    );
  }

  /// Playback follow: while recitation runs, keep the current ayah's card
  /// (Arabic text + translation) on screen. Loads further pages when the
  /// recitation runs ahead of the paged list, then scrolls the card into
  /// view. Without this the user had to scroll by hand and the translation
  /// of the ayah being heard was usually off-screen.
  void _onPlayerChanged() {
    final player = _player;
    // Audio focus: recitation starting silences any running TTS utterance
    // (Arabic or translation) — the two voices must never talk over each
    // other. The reverse direction (a speak button pausing the
    // recitation) lives in _toggleSpeak.
    if (player.isPlaying && _speakingAyahId != null) {
      _speakInvocation++;
      final services = _services;
      if (services != null) unawaited(services.tts.stop());
      if (mounted) {
        setState(() {
          _speakingAyahId = null;
          _speakingTarget = null;
        });
      }
    }
    final active = player.isPlaying || player.state == MushafAudioState.paused;
    final key = player.currentAyahKey;
    if (!active || key == null || key == _followedAyahKey || _following) {
      return;
    }
    unawaited(_followAyah(key));
  }

  Future<void> _followAyah(String ayahKey) async {
    _following = true;
    try {
      var guard = 0;
      while (mounted && !_ayahs.any((a) => a.ayahKey == ayahKey)) {
        final surah = _selectedSurah;
        if (surah == null || guard++ > 40) return;
        final total = _surahs
            .where((s) => s.number == surah)
            .firstOrNull
            ?.ayahCount;
        if (total != null && _ayahs.length >= total) return;
        await _loadAyahs(surah, append: true);
      }
      if (!mounted) return;
      _followedAyahKey = ayahKey;
      _scrollToward(ayahKey, 160);
    } finally {
      _following = false;
    }
  }

  /// Scrolls toward the current ayah's card frame by frame. The list
  /// builds its children lazily, so a far-away card does not exist yet and
  /// `Scrollable.ensureVisible` has nothing to target: step toward the end
  /// of the list (each step builds the children it passes) until the card
  /// appears, then align it exactly. Aborts when the recitation has moved
  /// on to another ayah in the meantime.
  void _scrollToward(String ayahKey, int attemptsLeft) {
    if (!mounted || attemptsLeft <= 0) return;
    if (_player.currentAyahKey != ayahKey) return;
    final target = _ayahKeys[ayahKey]?.currentContext;
    if (target != null) {
      Scrollable.ensureVisible(
        target,
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeInOut,
        alignment: 0.18,
      );
      return;
    }
    if (_scrollController.hasClients) {
      final position = _scrollController.position;
      final step = position.viewportDimension * 1.5;
      final next = (position.pixels + step)
          .clamp(0.0, position.maxScrollExtent)
          .toDouble();
      if (next > position.pixels) {
        _scrollController.jumpTo(next);
      }
    }
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _scrollToward(ayahKey, attemptsLeft - 1),
    );
  }

  Future<void> _playAyah(Ayah ayah) async {
    final player = _player;
    final t = context.tr;
    await player.selectAyah(ayah.ayahNumber);
    final started = await player.play();
    if (!started && mounted && player.statusKey != null) {
      showAppSnack(context, t(player.statusKey!, args: player.statusArgs));
    }
  }

  Future<void> _speak(Ayah ayah) => _toggleSpeak(ayah, _SpeakTarget.arabic);

  /// One speak toggle for both per-ayah speech buttons (Arabic text and
  /// translation). Everything goes through the shared `services.tts` and
  /// is spoken in the language the text is actually in: Arabic is pinned
  /// to 'ar'; a translation is spoken with `TranslationResult.actualLang`
  /// — never with the app language over a fallback text, which the voice
  /// would mangle (the card's fallback note names the same language).
  Future<void> _toggleSpeak(Ayah ayah, _SpeakTarget target) async {
    final services = AppScope.of(context);
    final t = context.tr;
    if (_speakingAyahId == ayah.id && _speakingTarget == target) {
      _speakInvocation++;
      await services.tts.stop();
      if (mounted) {
        setState(() {
          _speakingAyahId = null;
          _speakingTarget = null;
        });
      }
      return;
    }
    final String text;
    final String lang;
    if (target == _SpeakTarget.arabic) {
      text = ayah.textUthmani;
      lang = 'ar';
    } else {
      final result = _translations[ayah.ayahKey];
      if (result == null || result.text.isEmpty) return;
      text = result.text;
      lang = result.actualLang;
    }
    // Audio focus: TTS and recitation never sound at once. Pausing (not
    // stopping) keeps the recitation's position and follow state, so
    // resuming stays one tap away.
    if (_player.isPlaying) {
      await _player.pause();
    }
    await services.tts.stop();
    if (!mounted) return;
    final invocation = ++_speakInvocation;
    setState(() {
      _speakingAyahId = ayah.id;
      _speakingTarget = target;
    });
    try {
      await services.tts.speak(text, lang: lang);
    } catch (_) {
      if (mounted) showAppSnack(context, t('voice.unavailable'));
    }
    if (mounted && invocation == _speakInvocation) {
      setState(() {
        _speakingAyahId = null;
        _speakingTarget = null;
      });
    }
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
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListenableBuilder(
              listenable: _player,
              builder: (context, _) {
                final player = _player;
                return ReadingRulerOverlay(
                  // The reading ruler is a static reading aid with a fixed
                  // band. During recitation the highlighted, auto-scrolled
                  // ayah card takes over the guidance — leaving the band
                  // enabled would cut across the playing card.
                  enabled: services.settings.readingRuler && !player.isPlaying,
                  child: ListView(
                    controller: _scrollController,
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
                      const SizedBox(height: 8),
                      _MushafAudioPlayerCard(
                        player: player,
                        services: services,
                        onDownloadAyah: () async {
                          if (await player.downloadCurrentAyah()) {
                            await _playAyahByKey(player.currentAyahKey);
                          }
                        },
                        onDownloadSurah: () async {
                          final ok = await player.downloadCurrentSurah();
                          if (ok && context.mounted) {
                            showAppSnack(context, t('mushaf.audio_download_done'));
                          }
                        },
                      ),
                      const SizedBox(height: 8),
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
                          key: _keyFor(ayah.ayahKey),
                          ayah: ayah,
                          translation: _translations[ayah.ayahKey]?.text,
                          translationLang: _translations[ayah.ayahKey]?.actualLang,
                          translationNote: _translationNote(
                            context,
                            _translations[ayah.ayahKey],
                          ),
                          isSpeakingArabic: _speakingAyahId == ayah.id &&
                              _speakingTarget == _SpeakTarget.arabic,
                          isSpeakingTranslation: _speakingAyahId == ayah.id &&
                              _speakingTarget == _SpeakTarget.translation,
                          isPlaying:
                              player.isPlaying &&
                              player.currentAyahKey == ayah.ayahKey,
                          isCurrent: player.currentAyahKey == ayah.ayahKey &&
                              (player.isPlaying ||
                                  player.state == MushafAudioState.paused),
                          onSpeak: () => _speak(ayah),
                          onSpeakTranslation: () =>
                              _toggleSpeak(ayah, _SpeakTarget.translation),
                          onPlayAudio: () => _playAyah(ayah),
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
                );
              },
            ),
    );
  }

  Future<void> _playAyahByKey(String? ayahKey) async {
    if (ayahKey == null) return;
    final ayahNumber = int.tryParse(ayahKey.split(':').last);
    if (ayahNumber == null) return;
    await _player.selectAyah(ayahNumber);
    await _player.play();
  }
}

class _MushafAudioPlayerCard extends StatelessWidget {
  const _MushafAudioPlayerCard({
    required this.player,
    required this.services,
    required this.onDownloadAyah,
    required this.onDownloadSurah,
  });

  final MushafAudioController player;
  final AppServices services;
  final Future<void> Function() onDownloadAyah;
  final Future<void> Function() onDownloadSurah;

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    final theme = Theme.of(context);
    final status = player.surahStatus;
    final hashKnown = status?.hashManifestAvailable ?? false;
    final sourceConfigured = status?.sourceConfigured ?? false;
    final statusKey = player.statusKey;
    final statusText = statusKey == null ? null : t(statusKey, args: player.statusArgs);
    final canDownload = player.hasSegments && sourceConfigured && hashKnown;
    // Everything already on the device (e.g. via the archive pack): no
    // mirror warning and no download offers — both were shown before even
    // when all ayahs were installed locally and playing.
    final allLocal = status?.allInstalled ?? false;

    String repeatLabel() => switch (player.repeatMode) {
          MushafRepeatMode.off => t('mushaf.repeat_off'),
          MushafRepeatMode.one => t('mushaf.repeat_one'),
          MushafRepeatMode.all => t('mushaf.repeat_all'),
        };

    return SectionCard(
      title: t('mushaf.audio_pack'),
      icon: Icons.headphones_outlined,
      trailing: Text(
        player.reciterId,
        style: theme.textTheme.labelSmall,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            t('mushaf.reciter'),
            style: theme.textTheme.labelMedium,
          ),
          if (status != null)
            Text(
              '${t('mushaf.audio_ready_count', args: {
                    'installed': '${status.installed}',
                    'total': '${status.total}',
                  })} · '
              '${formatBytes(status.bytesInstalled)} / ${formatBytes(status.bytesTotal)}',
              style: theme.textTheme.bodySmall,
            ),
          if (player.currentAyahKey != null) ...[
            const SizedBox(height: 4),
            Text(
              '${t('mushaf.ayah')} ${player.currentAyahKey}'
              '${player.durationMs > 0 ? ' · ${_formatDuration(player.positionMs)} / ${_formatDuration(player.durationMs)}' : ''}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
          ],
          const SizedBox(height: 8),
          Directionality(
            textDirection: TextDirection.ltr,
            child: Slider(
              value: player.progress.clamp(0.0, 1.0),
              onChanged: player.durationMs > 0
                  ? (value) {
                      player.seek((value * player.durationMs).round());
                    }
                  : null,
            ),
          ),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              IconButton(
                tooltip: t('mushaf.prev'),
                onPressed: player.hasSegments ? player.previous : null,
                icon: const Icon(Icons.skip_previous),
              ),
              IconButton.filled(
                tooltip: player.state == MushafAudioState.playing
                    ? t('mushaf.pause')
                    : t('mushaf.play'),
                onPressed: player.hasSegments ? player.toggle : null,
                icon: Icon(
                  player.state == MushafAudioState.playing
                      ? Icons.pause
                      : Icons.play_arrow,
                ),
              ),
              IconButton(
                tooltip: t('mushaf.next'),
                onPressed: player.hasSegments ? player.next : null,
                icon: const Icon(Icons.skip_next),
              ),
              TextButton.icon(
                onPressed: player.cycleRepeat,
                icon: Icon(
                  player.repeatMode == MushafRepeatMode.off
                      ? Icons.repeat
                      : Icons.repeat_on,
                ),
                label: Text(repeatLabel()),
              ),
              IconButton(
                tooltip: t('mushaf.tts_fallback'),
                onPressed: () => player.speakWithTts(lang: 'ar'),
                icon: const Icon(Icons.record_voice_over_outlined),
              ),
            ],
          ),
          if (player.state == MushafAudioState.downloading) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(value: player.downloadFraction.clamp(0.0, 1.0)),
          ],
          if (statusText != null) ...[
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  player.state == MushafAudioState.error
                      ? Icons.error_outline
                      : Icons.info_outline,
                  size: 18,
                  color: player.state == MushafAudioState.error
                      ? theme.colorScheme.error
                      : theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    statusText,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ],
          if (player.hasSegments && !allLocal) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: player.state == MushafAudioState.downloading
                      ? null
                      : onDownloadAyah,
                  icon: const Icon(Icons.download_outlined),
                  label: Text(t('mushaf.audio_download')),
                ),
                OutlinedButton.icon(
                  onPressed: player.state == MushafAudioState.downloading
                      ? null
                      : onDownloadSurah,
                  icon: const Icon(Icons.download_for_offline_outlined),
                  label: Text(t('mushaf.audio_download_surah')),
                ),
              ],
            ),
            if (!canDownload)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  !sourceConfigured
                      ? '${t('mushaf.audio_source_missing')} ${t('mushaf.audio_configure_hint')}'
                      : t('mushaf.audio_hash_missing'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
          ],
          const SizedBox(height: 4),
          if (allLocal)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.offline_pin_outlined,
                  size: 18,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    t('mushaf.audio_all_local'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            )
          else
            Text(
              t('mushaf.audio_pack_desc'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }

  static String _formatDuration(int ms) {
    final totalSeconds = (ms / 1000).floor();
    final minutes = (totalSeconds ~/ 60).toString().padLeft(2, '0');
    final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }
}

class _AyahCard extends StatelessWidget {
  const _AyahCard({
    super.key,
    required this.ayah,
    required this.translation,
    required this.translationLang,
    required this.isSpeakingArabic,
    required this.isSpeakingTranslation,
    required this.isPlaying,
    required this.isCurrent,
    required this.onSpeak,
    required this.onSpeakTranslation,
    required this.onPlayAudio,
    this.translationNote,
  });

  final Ayah ayah;
  final String? translation;

  /// The language [translation] is actually in
  /// (`TranslationResult.actualLang`) — the language the listen button
  /// will speak. Differs from the app language on a fallback.
  final String? translationLang;

  /// Set when [translation] is a foreign-language fallback: a discreet
  /// line naming the language the translation is actually in.
  final String? translationNote;
  final bool isSpeakingArabic;
  final bool isSpeakingTranslation;
  final bool isPlaying;

  /// True while this ayah is the recitation's current one (playing or
  /// paused): the whole card is highlighted as one block.
  final bool isCurrent;
  final VoidCallback onSpeak;
  final VoidCallback onSpeakTranslation;
  final VoidCallback onPlayAudio;

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    final theme = Theme.of(context);
    return SectionCard(
      highlighted: isCurrent,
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
                tooltip: isPlaying ? t('mushaf.pause') : t('mushaf.play'),
                icon: Icon(
                  isPlaying
                      ? Icons.graphic_eq
                      : Icons.headphones_outlined,
                ),
                onPressed: onPlayAudio,
              ),
              IconButton(
                tooltip: isSpeakingArabic ? t('mushaf.stop') : t('mushaf.tts_fallback'),
                icon: Icon(isSpeakingArabic ? Icons.stop_circle_outlined : Icons.volume_up_outlined),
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
            // Listen button for the translation of THIS ayah, spoken in
            // the language the translation is actually in. Only rendered
            // when a translation exists — no dead button on cards
            // without one.
            Row(
              children: [
                IconButton(
                  tooltip: isSpeakingTranslation
                      ? t('mushaf.stop')
                      : t('mushaf.listen_translation'),
                  icon: Icon(
                    isSpeakingTranslation
                        ? Icons.stop_circle_outlined
                        : Icons.translate,
                  ),
                  onPressed: onSpeakTranslation,
                ),
              ],
            ),
            Text(
              translation!,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (translationNote != null) ...[
              const SizedBox(height: 4),
              Text(
                translationNote!,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}
