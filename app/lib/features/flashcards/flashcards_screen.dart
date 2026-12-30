import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/i18n/number_format.dart';
import '../../core/services/flashcard_service.dart';
import '../common/widgets.dart';

/// Deck list for the flashcard module: every deck shows how many cards are
/// due, decks and cards can be created and deleted, and a study session can
/// be started per deck.
class FlashcardsScreen extends StatefulWidget {
  const FlashcardsScreen({super.key});

  @override
  State<FlashcardsScreen> createState() => _FlashcardsScreenState();
}

class _FlashcardsScreenState extends State<FlashcardsScreen> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _frontLangController = TextEditingController();
  final TextEditingController _backLangController = TextEditingController();
  List<FlashcardDeckSummary> _summaries = const [];
  bool _loading = true;

  /// Daily goal (Phase 4): reviews done today vs. the user's goal
  /// (0 = no goal). The goal lives in the module KV document.
  int _dailyGoal = 0;
  int _reviewsToday = 0;
  static const List<int> _goalOptions = [0, 5, 10, 20, 30, 50];

  FlashcardService _service(BuildContext context) =>
      FlashcardService(AppScope.of(context).db.db);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _nameController.dispose();
    _frontLangController.dispose();
    _backLangController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final services = AppScope.of(context);
    final service = _service(context);
    final summaries = await service.deckSummaries();
    final goalRaw =
        await services.db.getUpdateState(FlashcardService.dailyGoalKvKey);
    final reviewsToday = await service.reviewsOn(DateTime.now());
    if (!mounted) return;
    setState(() {
      _summaries = summaries;
      _loading = false;
      _dailyGoal = int.tryParse(goalRaw ?? '') ?? 0;
      _reviewsToday = reviewsToday;
    });
  }

  Future<void> _setDailyGoal(int goal) async {
    final services = AppScope.of(context);
    await services.db.setUpdateState(
      FlashcardService.dailyGoalKvKey,
      '$goal',
    );
    if (!mounted) return;
    setState(() => _dailyGoal = goal);
  }

  Future<void> _createDeck() async {
    final name = _nameController.text.trim();
    if (name.isEmpty) return;
    final service = _service(context);
    final t = context.tr;
    try {
      await service.createDeck(
        name: name,
        frontLang: _frontLangController.text.trim().isEmpty
            ? null
            : _frontLangController.text.trim(),
        backLang: _backLangController.text.trim().isEmpty
            ? null
            : _backLangController.text.trim(),
      );
    } on ArgumentError {
      if (mounted) showAppSnack(context, t('flashcards.invalid_input'));
      return;
    }
    _nameController.clear();
    _frontLangController.clear();
    _backLangController.clear();
    if (!mounted) return;
    showAppSnack(context, t('flashcards.deck_created'));
    await _load();
  }

  Future<void> _deleteDeck(FlashcardDeckSummary summary) async {
    final service = _service(context);
    await service.deleteDeck(summary.deck.id);
    await _load();
  }

  Future<void> _openCards(FlashcardDeckSummary summary) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _ManageCardsScreen(deck: summary.deck),
      ),
    );
    if (!mounted) return;
    await _load();
  }

  Future<void> _startStudy(FlashcardDeckSummary summary) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _StudyScreen(deck: summary.deck),
      ),
    );
    if (!mounted) return;
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: Text(t('flashcards.title'))),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          SectionCard(
            title: t('flashcards.daily_goal'),
            icon: Icons.flag_outlined,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  _dailyGoal > 0
                      ? t('flashcards.daily_progress', args: {
                          'done': formatIntForLang(
                            _reviewsToday,
                            context.lang,
                          ),
                          'goal': formatIntForLang(
                            _dailyGoal,
                            context.lang,
                          ),
                        })
                      : t('flashcards.daily_progress_nogoal', args: {
                          'done': formatIntForLang(
                            _reviewsToday,
                            context.lang,
                          ),
                        }),
                  style: theme.textTheme.bodyLarge,
                ),
                if (_dailyGoal > 0) ...[
                  const SizedBox(height: 8),
                  LinearProgressIndicator(
                    value: (_reviewsToday / _dailyGoal).clamp(0.0, 1.0),
                    minHeight: 6,
                  ),
                  if (_reviewsToday >= _dailyGoal) ...[
                    const SizedBox(height: 6),
                    Text(
                      t('flashcards.daily_goal_reached'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ],
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final option in _goalOptions)
                      ChoiceChip(
                        label: Text(
                          option == 0
                              ? t('flashcards.goal_off')
                              : formatIntForLang(
                                  option,
                                  context.lang,
                                ),
                        ),
                        selected: _dailyGoal == option,
                        onSelected: (_) => _setDailyGoal(option),
                      ),
                  ],
                ),
              ],
            ),
          ),
          SectionCard(
            title: t('flashcards.new_deck'),
            icon: Icons.library_add_outlined,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _nameController,
                  decoration: InputDecoration(
                    labelText: t('flashcards.deck_name'),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _frontLangController,
                        decoration: InputDecoration(
                          labelText: t('flashcards.front_lang'),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _backLangController,
                        decoration: InputDecoration(
                          labelText: t('flashcards.back_lang'),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                FilledButton.icon(
                  onPressed: _createDeck,
                  icon: const Icon(Icons.add),
                  label: Text(t('flashcards.create_deck')),
                ),
              ],
            ),
          ),
          SectionCard(
            title: t('flashcards.decks'),
            icon: Icons.style_outlined,
            child: _loading
                ? const LinearProgressIndicator(minHeight: 2)
                : _summaries.isEmpty
                    ? Text(
                        t('flashcards.no_decks'),
                        style: theme.textTheme.bodyMedium,
                      )
                    : Column(
                        children: [
                          for (final summary in _summaries)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.style),
                              title: Text(summary.deck.name),
                              subtitle: Text(
                                t(
                                  'flashcards.deck_stats',
                                  args: {
                                    'total': '${summary.totalCards}',
                                    'due': '${summary.dueCards}',
                                  },
                                ),
                              ),
                              trailing: Wrap(
                                spacing: 4,
                                children: [
                                  StatusPill(
                                    label: t(
                                      'flashcards.due_count',
                                      args: {'due': '${summary.dueCards}'},
                                    ),
                                    color: summary.dueCards > 0
                                        ? theme.colorScheme.primary
                                        : theme.colorScheme.onSurfaceVariant,
                                    icon: Icons.schedule,
                                  ),
                                  IconButton(
                                    tooltip: t('flashcards.study'),
                                    icon: const Icon(Icons.school_outlined),
                                    onPressed: summary.dueCards > 0
                                        ? () => _startStudy(summary)
                                        : null,
                                  ),
                                  IconButton(
                                    tooltip: t('flashcards.manage_cards'),
                                    icon: const Icon(Icons.edit_note_outlined),
                                    onPressed: () => _openCards(summary),
                                  ),
                                  IconButton(
                                    tooltip: t('flashcards.delete_deck'),
                                    icon: const Icon(Icons.delete_outline),
                                    onPressed: () => _deleteDeck(summary),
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

/// Card management for one deck: list, add (front/back/example) and delete.
class _ManageCardsScreen extends StatefulWidget {
  const _ManageCardsScreen({required this.deck});

  final FlashcardDeck deck;

  @override
  State<_ManageCardsScreen> createState() => _ManageCardsScreenState();
}

class _ManageCardsScreenState extends State<_ManageCardsScreen> {
  final TextEditingController _frontController = TextEditingController();
  final TextEditingController _backController = TextEditingController();
  final TextEditingController _exampleController = TextEditingController();
  List<Flashcard> _cards = const [];
  bool _loading = true;
  String _newKind = FlashcardService.kindText;

  FlashcardService _service(BuildContext context) =>
      FlashcardService(AppScope.of(context).db.db);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _frontController.dispose();
    _backController.dispose();
    _exampleController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final service = _service(context);
    final cards = await service.listCards(widget.deck.id);
    if (!mounted) return;
    setState(() {
      _cards = cards;
      _loading = false;
    });
  }

  Future<void> _addCard() async {
    final front = _frontController.text.trim();
    final back = _backController.text.trim();
    if (front.isEmpty || back.isEmpty) return;
    final service = _service(context);
    final t = context.tr;
    try {
      await service.addCard(
        deckId: widget.deck.id,
        front: front,
        back: back,
        example: _exampleController.text.trim().isEmpty
            ? null
            : _exampleController.text.trim(),
        kind: _newKind,
      );
    } on ArgumentError {
      if (mounted) showAppSnack(context, t('flashcards.invalid_input'));
      return;
    }
    _frontController.clear();
    _backController.clear();
    _exampleController.clear();
    if (!mounted) return;
    showAppSnack(context, t('flashcards.card_added'));
    await _load();
  }

  Future<void> _deleteCard(Flashcard card) async {
    final service = _service(context);
    await service.deleteCard(card.id);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(
          t('flashcards.manage_title', args: {'name': widget.deck.name}),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          SectionCard(
            title: t('flashcards.add_card'),
            icon: Icons.add_card_outlined,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _frontController,
                  decoration: InputDecoration(
                    labelText: t('flashcards.front'),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _backController,
                  decoration: InputDecoration(
                    labelText: t('flashcards.back'),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _exampleController,
                  decoration: InputDecoration(
                    labelText: t('flashcards.example'),
                  ),
                ),
                const SizedBox(height: 10),
                SegmentedButton<String>(
                  segments: [
                    ButtonSegment(
                      value: FlashcardService.kindText,
                      icon: const Icon(Icons.text_fields_outlined),
                      label: Text(t('flashcards.kind_text')),
                    ),
                    ButtonSegment(
                      value: FlashcardService.kindAudio,
                      icon: const Icon(Icons.headphones_outlined),
                      label: Text(t('flashcards.kind_audio')),
                    ),
                  ],
                  selected: {_newKind},
                  onSelectionChanged: (selection) {
                    setState(() => _newKind = selection.first);
                  },
                ),
                if (_newKind == FlashcardService.kindAudio) ...[
                  const SizedBox(height: 6),
                  Text(
                    t('flashcards.kind_audio_hint'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                FilledButton.icon(
                  onPressed: _addCard,
                  icon: const Icon(Icons.add),
                  label: Text(t('flashcards.save_card')),
                ),
              ],
            ),
          ),
          SectionCard(
            title: t('flashcards.cards'),
            icon: Icons.style_outlined,
            child: _loading
                ? const LinearProgressIndicator(minHeight: 2)
                : _cards.isEmpty
                    ? Text(
                        t('flashcards.no_cards'),
                        style: theme.textTheme.bodyMedium,
                      )
                    : Column(
                        children: [
                          for (final card in _cards)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: Icon(
                                card.isAudio
                                    ? Icons.headphones_outlined
                                    : Icons.credit_card_outlined,
                              ),
                              title: Text(card.front),
                              subtitle: Text(
                                card.back,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: IconButton(
                                tooltip: t('flashcards.delete_card'),
                                icon: const Icon(Icons.delete_outline),
                                onPressed: () => _deleteCard(card),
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

/// Study session over the due cards of one deck: front side first, reveal,
/// then rate the recall quality q = 0..5 (SM-2).
class _StudyScreen extends StatefulWidget {
  const _StudyScreen({required this.deck});

  final FlashcardDeck deck;

  @override
  State<_StudyScreen> createState() => _StudyScreenState();
}

class _StudyScreenState extends State<_StudyScreen> {
  List<Flashcard> _due = const [];
  int _index = 0;
  int _reviewed = 0;
  bool _loading = true;
  bool _revealed = false;
  bool _saving = false;

  FlashcardService _service(BuildContext context) =>
      FlashcardService(AppScope.of(context).db.db);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final service = _service(context);
    final due = await service.dueCards(deckId: widget.deck.id);
    if (!mounted) return;
    setState(() {
      _due = due;
      _index = 0;
      _reviewed = 0;
      _revealed = false;
      _loading = false;
    });
  }

  /// Speak a card side in the deck's language for that side (falling
  /// back to the app language when the deck names none).
  Future<void> _speakSide(String text, String? lang) async {
    final services = AppScope.of(context);
    await services.tts.speak(text, lang: lang ?? services.settings.lang);
  }

  void _reveal() {
    final card = _due[_index];
    setState(() => _revealed = true);
    if (card.isAudio) {
      // Audio card: the answer is HEARD on reveal (the front text is
      // shown too, so the spelling can be checked afterwards).
      _speakSide(card.back, widget.deck.backLang);
    }
  }

  Future<void> _answer(int quality) async {
    if (_saving || _index >= _due.length) return;
    final service = _service(context);
    setState(() => _saving = true);
    try {
      await service.reviewCard(cardId: _due[_index].id, quality: quality);
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
          _index += 1;
          _reviewed += 1;
          _revealed = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    final theme = Theme.of(context);
    final total = _due.length;
    final finished = !_loading && _index >= total;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          t('flashcards.study_title', args: {'name': widget.deck.name}),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          if (_loading)
            const LinearProgressIndicator(minHeight: 2)
          else if (total == 0)
            SectionCard(
              title: t('flashcards.nothing_due'),
              icon: Icons.check_circle_outline,
              child: Text(
                t('flashcards.nothing_due_hint'),
                style: theme.textTheme.bodyMedium,
              ),
            )
          else if (finished)
            SectionCard(
              title: t('flashcards.session_done'),
              icon: Icons.celebration_outlined,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    t(
                      'flashcards.session_done_text',
                      args: {'reviewed': '$_reviewed'},
                    ),
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.arrow_back),
                    label: Text(t('flashcards.back_to_decks')),
                  ),
                ],
              ),
            )
          else ...[
            SectionCard(
              title: t(
                'flashcards.progress',
                args: {'current': '${_index + 1}', 'total': '$total'},
              ),
              icon: Icons.school_outlined,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  LinearProgressIndicator(
                    value: total == 0 ? 0 : _reviewed / total,
                    minHeight: 6,
                  ),
                  const SizedBox(height: 16),
                  if (_due[_index].isAudio && !_revealed) ...[
                    // Audio card: the front is a listening task — the
                    // text stays hidden until the reveal.
                    const Icon(Icons.headphones_outlined, size: 40),
                    const SizedBox(height: 10),
                    FilledButton.icon(
                      onPressed: () => _speakSide(
                        _due[_index].front,
                        widget.deck.frontLang,
                      ),
                      icon: const Icon(Icons.volume_up_outlined),
                      label: Text(t('flashcards.listen_front')),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      t('flashcards.audio_front_hidden'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ] else ...[
                    Text(
                      t('flashcards.front'),
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _due[_index].front,
                      style: theme.textTheme.headlineSmall,
                    ),
                  ],
                  if (_revealed) ...[
                    const Divider(height: 24),
                    Text(
                      t('flashcards.back'),
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _due[_index].back,
                      style: theme.textTheme.titleLarge,
                    ),
                    if ((_due[_index].example ?? '').isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        _due[_index].example!,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ] else ...[
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: _reveal,
                      icon: const Icon(Icons.visibility_outlined),
                      label: Text(t('flashcards.reveal')),
                    ),
                  ],
                ],
              ),
            ),
            if (_revealed)
              SectionCard(
                title: t('flashcards.rate_title'),
                icon: Icons.grade_outlined,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var q = 5; q >= 0; q--) ...[
                      if (q < 5) const SizedBox(height: 8),
                      OutlinedButton(
                        onPressed: _saving ? null : () => _answer(q),
                        child: Text(
                          t('flashcards.quality_$q'),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}
