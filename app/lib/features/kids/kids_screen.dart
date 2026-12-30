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
import 'kids_gallery.dart';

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

  /// Opens the gallery of saved drawings (A9).
  Future<void> _openGallery() async {
    final services = AppScope.of(context);
    final dir = Directory(p.join(services.dataRoot, 'kids_canvas'));
    await dir.create(recursive: true);
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => KidsGalleryScreen(canvasDir: dir),
      ),
    );
  }

  /// One PIN entry dialog (obscured, numeric). Returns the entered PIN
  /// or null when cancelled.
  Future<String?> _askPin({required String title}) {
    return showDialog<String>(
      context: context,
      builder: (_) => _PinDialog(title: title),
    );
  }

  /// The AppBar lock action: no PIN yet → set one and engage; PIN set
  /// and open → engage; locked → ask the PIN to unlock in place.
  Future<void> _lockAction() async {
    final services = AppScope.of(context);
    final lock = services.kidsLock;
    final t = context.tr;
    if (lock.locked) {
      await _askUnlock(popAfter: false);
      return;
    }
    if (!lock.hasPin) {
      final pin = await _askPin(title: t('kids.lock_set_pin'));
      if (pin == null || !mounted) return;
      try {
        await lock.setPin(pin);
      } on ArgumentError {
        if (mounted) showAppSnack(context, t('guest.pin_hint'));
        return;
      }
    }
    lock.engage();
    if (mounted) {
      setState(() {});
      showAppSnack(context, t('kids.lock_active'));
    }
  }

  /// PIN gate for leaving while locked. On success the lock opens;
  /// with [popAfter] the screen is popped too (the back-button path).
  Future<void> _askUnlock({required bool popAfter}) async {
    final services = AppScope.of(context);
    final lock = services.kidsLock;
    final t = context.tr;
    if (lock.isThrottled) {
      showAppSnack(
        context,
        t('kids.lock_throttled', args: {
          'seconds': '${lock.lockoutRemaining.inSeconds + 1}',
        }),
      );
      return;
    }
    final pin = await _askPin(title: t('kids.lock_enter_pin'));
    if (pin == null || !mounted) return;
    if (lock.tryUnlock(pin)) {
      if (!mounted) return;
      setState(() {});
      if (popAfter) Navigator.of(context).pop();
    } else if (lock.isThrottled) {
      showAppSnack(
        context,
        t('kids.lock_throttled', args: {
          'seconds': '${lock.lockoutRemaining.inSeconds + 1}',
        }),
      );
    } else {
      showAppSnack(context, t('kids.lock_wrong'));
    }
  }

  /// Parent PIN management (Phase 4): change or remove the kids PIN —
  /// its own management, separate from the guest PIN. Both flows ask
  /// for the CURRENT PIN first; the controller verifies it before
  /// anything changes.
  Future<void> _managePin() async {
    final services = AppScope.of(context);
    final lock = services.kidsLock;
    final t = context.tr;
    final action = await showDialog<String>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text(t('kids.pin_manage')),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.of(dialogContext).pop('change'),
            child: ListTile(
              leading: const Icon(Icons.pin_outlined),
              title: Text(t('kids.pin_change')),
            ),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.of(dialogContext).pop('remove'),
            child: ListTile(
              leading: const Icon(Icons.remove_circle_outline),
              title: Text(t('kids.pin_remove')),
            ),
          ),
        ],
      ),
    );
    if (action == null || !mounted) return;
    final current = await _askPin(title: t('kids.pin_current'));
    if (current == null || !mounted) return;
    if (!lock.verifyPin(current)) {
      showAppSnack(context, t('kids.lock_wrong'));
      return;
    }
    if (action == 'change') {
      final next = await _askPin(title: t('kids.lock_set_pin'));
      if (next == null || !mounted) return;
      try {
        final changed = await lock.changePin(
          currentPin: current,
          newPin: next,
        );
        if (!mounted) return;
        showAppSnack(
          context,
          t(changed ? 'kids.pin_changed' : 'kids.lock_wrong'),
        );
      } on ArgumentError {
        if (mounted) showAppSnack(context, t('guest.pin_hint'));
      }
    } else {
      final removed = await lock.removePin(current);
      if (!mounted) return;
      setState(() {});
      showAppSnack(
        context,
        t(removed ? 'kids.pin_removed' : 'kids.lock_wrong'),
      );
    }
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
  ///
  /// What is spoken is the letter's SOUND VALUE from the database
  /// (`sound_value`: ar `alif/ba/tha`, de `a/be/tse` — the letter's
  /// name as a learner should hear it), not the raw glyph: a bare
  /// glyph leaves the pronunciation entirely to the speech engine,
  /// which phonemizes isolated letters inconsistently (the finding of
  /// the 2026-12-29 voice audit). Only a letter whose sound value is
  /// empty falls back to the glyph itself.
  Future<void> _practiceLetter(AlphabetLetter letter) async {
    final services = AppScope.of(context);
    unawaitedRecordLetter(services, letter);
    final soundValue = letter.soundValue?.trim();
    final spoken = (soundValue != null && soundValue.isNotEmpty)
        ? soundValue
        : letter.letter;
    try {
      await services.tts.speak(spoken, lang: _lang);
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
    // Parent lock (A9): while engaged, the system back gesture/button
    // is intercepted and only the parent PIN lets the user leave.
    return PopScope(
      canPop: !services.kidsLock.locked,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _askUnlock(popAfter: true);
      },
      child: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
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
      appBar: AppBar(
        title: Text(t('kids.title')),
        actions: [
          if (services.kidsLock.hasPin && !services.kidsLock.locked)
            IconButton(
              tooltip: t('kids.pin_manage'),
              icon: const Icon(Icons.admin_panel_settings_outlined),
              onPressed: _managePin,
            ),
          IconButton(
            tooltip: t(services.kidsLock.locked ? 'kids.lock_exit' : 'kids.lock'),
            icon: Icon(
              services.kidsLock.locked
                  ? Icons.lock
                  : Icons.lock_open_outlined,
            ),
            onPressed: _lockAction,
          ),
        ],
      ),
      // No reading ruler here (final screen audit): the kids area is a
      // practice/play surface, not a reading screen.
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _lang == null
                ? EmptyHint(icon: Icons.child_care, title: t('kids.no_pack'))
                : ListView(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                    children: [
                      if (_languages.length > 1)
                        SectionCard(
                          // This selector chooses the LEARNING
                          // language (the language of the words and
                          // letters and of the voice that speaks them),
                          // not the app's UI language — the title says
                          // so, so the two are never confused (Phase 1).
                          title: t('kids.learning_language'),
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
                      // The active learning language, badged at the
                      // practice area itself (alphabet + vocabulary
                      // below): what is practiced and spoken here is
                      // in THIS language, whatever the UI language is.
                      if (_lang != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: StatusPill(
                            label:
                                '${t('kids.learning_language')}: ${services.i18n.languageName(_lang!)}',
                            color: theme.colorScheme.secondary,
                            icon: Icons.school_outlined,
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
                      if (services.kidsLock.locked)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: StatusPill(
                            label: t('kids.lock_active'),
                            color: theme.colorScheme.primary,
                            icon: Icons.lock,
                          ),
                        ),
                      SectionCard(
                        title: t('kids.canvas'),
                        icon: Icons.brush,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            FilledButton.tonalIcon(
                              onPressed: _openCanvas,
                              icon: const Icon(Icons.draw_outlined),
                              label: Text(t('kids.canvas')),
                            ),
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              onPressed: _openGallery,
                              icon: const Icon(Icons.photo_library_outlined),
                              label: Text(t('kids.gallery')),
                            ),
                          ],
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
    );
  }

}

/// PIN entry dialog for the parent lock. Stateful so the text
/// controller lives and dies with the dialog route itself —
/// disposing it when the dialog future completes would race the
/// exit animation ("used after being disposed").
class _PinDialog extends StatefulWidget {
  const _PinDialog({required this.title});

  final String title;

  @override
  State<_PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends State<_PinDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        obscureText: true,
        keyboardType: TextInputType.number,
        maxLength: 6,
        decoration: InputDecoration(hintText: t('guest.pin_hint')),
        onSubmitted: (value) => Navigator.of(context).pop(value.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(t('common.cancel')),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.of(context).pop(_controller.text.trim()),
          child: Text(t('common.ok')),
        ),
      ],
    );
  }
}
