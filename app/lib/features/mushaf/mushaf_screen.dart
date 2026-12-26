import 'dart:async';

import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/audio/mushaf_audio_controller.dart';
import '../../core/db/content_repository.dart';
import '../../core/i18n/i18n.dart';
import '../../core/services/app_services.dart';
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
  AppServices? _services;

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
      unawaited(services.mushafPlayer.stop());
    }
    super.dispose();
  }

  Future<void> _init() async {
    final services = AppScope.of(context);
    _services = services;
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
    await _player.loadSurah(surah);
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
            : ListenableBuilder(
                listenable: _player,
                builder: (context, _) {
                  final player = _player;
                  return ListView(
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
                          ayah: ayah,
                          translation: _translations[ayah.ayahKey],
                          isSpeaking: _speakingAyahId == ayah.id,
                          isPlaying:
                              player.isPlaying &&
                              player.currentAyahKey == ayah.ayahKey,
                          onSpeak: () => _speak(ayah),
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
                  );
                },
              ),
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
          if (player.hasSegments) ...[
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
    required this.ayah,
    required this.translation,
    required this.isSpeaking,
    required this.isPlaying,
    required this.onSpeak,
    required this.onPlayAudio,
  });

  final Ayah ayah;
  final String? translation;
  final bool isSpeaking;
  final bool isPlaying;
  final VoidCallback onSpeak;
  final VoidCallback onPlayAudio;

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
                tooltip: isPlaying ? t('mushaf.pause') : t('mushaf.play'),
                icon: Icon(
                  isPlaying
                      ? Icons.graphic_eq
                      : Icons.headphones_outlined,
                ),
                onPressed: onPlayAudio,
              ),
              IconButton(
                tooltip: isSpeaking ? t('mushaf.stop') : t('mushaf.tts_fallback'),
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
