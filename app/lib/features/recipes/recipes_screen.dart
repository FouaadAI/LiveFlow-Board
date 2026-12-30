import 'dart:async';

import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/db/content_repository.dart';
import '../../core/i18n/i18n.dart';
import '../../core/i18n/number_format.dart';
import '../../core/services/app_services.dart';
import '../../core/services/recipe_scaling.dart';
import '../../core/services/recipe_shopping.dart';
import '../../core/services/step_session.dart';
import '../common/widgets.dart';
import '../voice/voice_sheet.dart';

class RecipesScreen extends StatefulWidget {
  const RecipesScreen({super.key, this.initialQuery});

  /// Pre-filled search (voice intent `recipes_search`): when set, the
  /// screen opens with the search already run.
  final String? initialQuery;

  @override
  State<RecipesScreen> createState() => _RecipesScreenState();
}

class _RecipesScreenState extends State<RecipesScreen> {
  final TextEditingController _queryController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  List<RecipeSummary> _results = const [];
  String _query = '';
  int _total = 0;
  bool _loading = true;
  bool _loadingMore = false;

  /// Stufe 0, Fix 2: the stock is filtered to the app language by default
  /// (an installed `recipes.<lang>` pack wins, else the base stock is
  /// filtered). "All languages" is the user's explicit choice, never a
  /// silent fallback.
  bool _onlyMyLang = true;

  /// Change-set 7: cuisine/category filters over the stock's own
  /// dimensions (measured data situation in `listRecipeCuisines` /
  /// `listRecipeCategories`). Both combine with the search text and the
  /// language scope; changing the cuisine resets the category, whose
  /// value set depends on the cuisine scope.
  String? _cuisine;
  String? _category;
  List<RecipeFacet> _cuisineFacets = const [];
  List<RecipeFacet> _categoryFacets = const [];

  String? _effectiveLangCode(AppServices services) =>
      _onlyMyLang ? services.settings.lang : null;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final initial = widget.initialQuery;
      if (initial != null && initial.trim().isNotEmpty) {
        _queryController.text = initial;
        unawaited(_search(initial));
      } else {
        unawaited(_search(''));
      }
    });
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _queryController.dispose();
    super.dispose();
  }

  Future<void> _search(String query) async {
    final services = AppScope.of(context);
    if (!mounted) return;
    setState(() => _loading = true);
    final langCode = _effectiveLangCode(services);
    final total = await services.content.countRecipes(
      query,
      langCode: langCode,
      cuisine: _cuisine,
      category: _category,
    );
    final results = await services.content.searchRecipes(
      query,
      langCode: langCode,
      cuisine: _cuisine,
      category: _category,
    );
    if (!mounted) return;
    setState(() {
      _query = query;
      _total = total;
      _results = results;
      _loading = false;
    });
    unawaited(_loadFacets());
  }

  /// Reloads the filter dimensions for the current language scope (and
  /// the current cuisine, for the category list).
  Future<void> _loadFacets() async {
    final services = AppScope.of(context);
    final langCode = _effectiveLangCode(services);
    final cuisines =
        await services.content.listRecipeCuisines(langCode: langCode);
    final categories = await services.content.listRecipeCategories(
      langCode: langCode,
      cuisine: _cuisine,
    );
    if (!mounted) return;
    setState(() {
      _cuisineFacets = cuisines;
      _categoryFacets = categories;
    });
  }

  Future<void> _setOnlyMyLang(bool value) async {
    if (value == _onlyMyLang) return;
    setState(() => _onlyMyLang = value);
    await _search(_query);
  }

  Future<void> _setCuisine(String? value) async {
    if (value == _cuisine) return;
    setState(() {
      _cuisine = value;
      _category = null;
    });
    await _search(_query);
  }

  Future<void> _setCategory(String? value) async {
    if (value == _category) return;
    setState(() => _category = value);
    await _search(_query);
  }

  /// Localized label for a cuisine value: the stock's 39 cuisine keys
  /// are a closed set and carry i18n entries; an unknown future value
  /// falls back to the data value itself (never to a raw key).
  String _cuisineLabel(String value) {
    final slug = value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_');
    final key = 'recipes.cuisine_$slug';
    final label = context.tr(key);
    return label == key ? value : label;
  }

  /// Bottom-sheet picker over one filter dimension: an "All" entry plus
  /// every value with its count in the current scope, filterable by a
  /// search field (the Turkish category folksonomy alone has 286
  /// values). Calls [onPick] only when the user actually picks.
  Future<void> _pickFacet({
    required String title,
    required List<RecipeFacet> facets,
    required String? current,
    required String Function(RecipeFacet facet) labelOf,
    required void Function(String? value) onPick,
  }) async {
    final t = context.tr;
    var filterText = '';
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final needle = filterText.trim().toLowerCase();
          final visible = needle.isEmpty
              ? facets
              : facets
                  .where((f) =>
                      f.value.toLowerCase().contains(needle) ||
                      labelOf(f).toLowerCase().contains(needle))
                  .toList();
          return SafeArea(
            child: SizedBox(
              height: MediaQuery.of(sheetContext).size.height * 0.7,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                    child: Text(
                      title,
                      style: Theme.of(sheetContext).textTheme.titleMedium,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: TextField(
                      decoration: InputDecoration(
                        hintText: t('recipes.search_hint'),
                        prefixIcon: const Icon(Icons.search),
                        isDense: true,
                      ),
                      onChanged: (value) =>
                          setSheetState(() => filterText = value),
                    ),
                  ),
                  Expanded(
                    child: ListView(
                      children: [
                        ListTile(
                          leading: const Icon(Icons.clear_all),
                          title: Text(t('recipes.filter_all')),
                          selected: current == null,
                          onTap: () {
                            Navigator.of(sheetContext).pop();
                            onPick(null);
                          },
                        ),
                        for (final facet in visible)
                          ListTile(
                            title: Text(labelOf(facet)),
                            trailing: Text(formatIntForLang(
                                facet.count, sheetContext.lang)),
                            selected: current == facet.value,
                            onTap: () {
                              Navigator.of(sheetContext).pop();
                              onPick(facet.value);
                            },
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  /// Pages through the whole stock while scrolling — the list is a window
  /// onto all matches, not a capped subset.
  void _onScroll() {
    if (_loading || _loadingMore || _results.length >= _total) return;
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - 400) {
      unawaited(_loadMore());
    }
  }

  Future<void> _loadMore() async {
    final services = AppScope.of(context);
    setState(() => _loadingMore = true);
    final page = await services.content.searchRecipes(
      _query,
      langCode: _effectiveLangCode(services),
      cuisine: _cuisine,
      category: _category,
      offset: _results.length,
    );
    if (!mounted) return;
    setState(() {
      _results = [..._results, ...page];
      _loadingMore = false;
    });
  }

  void _openDetail(RecipeSummary summary) {
    final services = AppScope.of(context);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.8,
        maxChildSize: 0.95,
        builder: (context, scrollController) => _RecipeDetailSheet(
          services: services,
          summary: summary,
          scrollController: scrollController,
          langCode: _effectiveLangCode(services),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final t = context.tr;
    if (!services.content.hasRecipes) {
      return Scaffold(
        appBar: AppBar(title: Text(t('recipes.title'))),
        body: EmptyHint(
          icon: Icons.restaurant_menu,
          title: t('recipes.no_pack'),
          message: t('recipes.install_hint'),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: Text(t('recipes.title'))),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: TextField(
              controller: _queryController,
              textInputAction: TextInputAction.search,
              onSubmitted: _search,
              decoration: InputDecoration(
                hintText: t('recipes.search_hint'),
                prefixIcon: const Icon(Icons.search),
                suffixIcon: IconButton(
                  icon: const Icon(Icons.arrow_forward),
                  onPressed: () => _search(_queryController.text),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: SegmentedButton<bool>(
              segments: [
                ButtonSegment(
                  value: true,
                  icon: const Icon(Icons.language, size: 18),
                  label: Text(t('recipes.only_my_language')),
                ),
                ButtonSegment(
                  value: false,
                  icon: const Icon(Icons.public, size: 18),
                  label: Text(t('recipes.all_languages')),
                ),
              ],
              selected: {_onlyMyLang},
              onSelectionChanged: (selection) =>
                  _setOnlyMyLang(selection.first),
              showSelectedIcon: false,
            ),
          ),
          if (_cuisineFacets.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Row(
                children: [
                  Expanded(
                    child: ActionChip(
                      avatar: const Icon(Icons.restaurant_menu, size: 18),
                      label: Text(
                        '${t('recipes.cuisine')}: '
                        '${_cuisine == null ? t('recipes.filter_all') : _cuisineLabel(_cuisine!)}',
                        overflow: TextOverflow.ellipsis,
                      ),
                      onPressed: () => _pickFacet(
                        title: t('recipes.cuisine'),
                        facets: _cuisineFacets,
                        current: _cuisine,
                        labelOf: (facet) => _cuisineLabel(facet.value),
                        onPick: _setCuisine,
                      ),
                    ),
                  ),
                  if (_categoryFacets.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Expanded(
                      child: ActionChip(
                        avatar: const Icon(Icons.category_outlined, size: 18),
                        label: Text(
                          '${t('recipes.category')}: '
                          '${_category ?? t('recipes.filter_all')}',
                          overflow: TextOverflow.ellipsis,
                        ),
                        onPressed: () => _pickFacet(
                          title: t('recipes.category'),
                          facets: _categoryFacets,
                          current: _category,
                          // Category values are source-language data
                          // (folksonomy) and are shown as stored.
                          labelOf: (facet) => facet.value,
                          onPick: _setCategory,
                        ),
                      ),
                    ),
                  ],
                  if (_cuisine != null || _category != null)
                    IconButton(
                      tooltip: t('recipes.filter_all'),
                      icon: const Icon(Icons.filter_alt_off_outlined),
                      onPressed: () async {
                        setState(() {
                          _cuisine = null;
                          _category = null;
                        });
                        await _search(_query);
                      },
                    ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                t('recipes.results',
                    args: {'count': formatIntForLang(_total, context.lang)}),
                style: Theme.of(context).textTheme.labelMedium,
              ),
            ),
          ),
          Expanded(
            child: ReadingRulerOverlay.fromSettings(
              settings: services.settings,
              active: true,
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _results.isEmpty
                      ? EmptyHint(
                          icon: Icons.search_off,
                          title: _onlyMyLang
                              ? t('recipes.none_in_language', args: {
                                  'lang': context.i18n
                                      .languageName(services.settings.lang),
                                })
                              : t('recipes.empty'),
                        )
                      : ListView.builder(
                          controller: _scrollController,
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                          itemCount: _results.length + (_loadingMore ? 1 : 0),
                          itemBuilder: (context, index) {
                            if (index >= _results.length) {
                              return const Padding(
                                padding: EdgeInsets.all(16),
                                child: Center(child: CircularProgressIndicator()),
                              );
                            }
                            final recipe = _results[index];
                            return Card(
                              child: ListTile(
                                title: Text(recipe.title),
                                subtitle: Text(
                                  [
                                    if (recipe.cuisine != null) recipe.cuisine!,
                                    if (recipe.category != null) recipe.category!,
                                    if (recipe.prepMinutes != null || recipe.cookMinutes != null)
                                      '${formatIntForLang((recipe.prepMinutes ?? 0) + (recipe.cookMinutes ?? 0), context.lang)} ${t('recipes.minutes')}',
                                  ].join(' · '),
                                ),
                                trailing: const Icon(Icons.chevron_right),
                                onTap: () => _openDetail(recipe),
                              ),
                            );
                          },
                        ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Recipe detail with a servings stepper (ingredient amounts scale live,
/// via recipe_scaling.dart — the Python `RecipesEngine.scale` port) and
/// an entry point into the step-by-step cook mode.
class _RecipeDetailSheet extends StatefulWidget {
  const _RecipeDetailSheet({
    required this.services,
    required this.summary,
    required this.scrollController,
    this.langCode,
  });

  final AppServices services;
  final RecipeSummary summary;
  final ScrollController scrollController;

  /// The language the list was filtered to (null = all languages): the
  /// detail must resolve from the same database as the list — a language
  /// pack's recipe ids are its own.
  final String? langCode;

  @override
  State<_RecipeDetailSheet> createState() => _RecipeDetailSheetState();
}

class _RecipeDetailSheetState extends State<_RecipeDetailSheet> {
  RecipeDetail? _detail;
  bool _loaded = false;
  bool _addingToList = false;

  /// Current scaling factor; bounded by recipeScaleMin..recipeScaleMax.
  double _factor = 1.0;

  @override
  void initState() {
    super.initState();
    widget.services.content
        .getRecipe(widget.summary.id, langCode: widget.langCode)
        .then((detail) {
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _loaded = true;
      });
    });
  }

  int? get _baseServings => _detail?.summary.servings;

  /// Target servings implied by the current factor (null without a base).
  double? get _targetServings {
    final base = _baseServings;
    if (base == null) return null;
    return scaleServings(base, _factor);
  }

  void _setFactor(double factor) {
    setState(() {
      _factor = factor.clamp(recipeScaleMin, recipeScaleMax).toDouble();
    });
  }

  void _stepServings(int delta) {
    final base = _baseServings;
    final target = _targetServings;
    if (base == null || target == null) return;
    final next = (target + delta).clamp(1, 999).toDouble();
    _setFactor(next / base);
  }

  /// Change-set 7: puts the ingredients — scaled by the servings
  /// stepper's current factor — onto the shopping list (the shared
  /// `lists_items` model; duplicates with matching unit are combined,
  /// see recipe_shopping.dart) and confirms with the number of
  /// positions taken over.
  Future<void> _addToShoppingList() async {
    final detail = _detail;
    if (detail == null || _addingToList) return;
    final t = context.tr;
    setState(() => _addingToList = true);
    try {
      final result = await addRecipeIngredientsToShoppingList(
        widget.services.db,
        scaleIngredients(detail.ingredients, _factor),
        langCode: detail.summary.langCode ?? widget.services.settings.lang,
      );
      if (!mounted) return;
      var message = t('recipes.shopping_added', args: {
        'count': formatIntForLang(result.total, context.lang),
      });
      if (result.merged > 0) {
        message += ' ${t('recipes.shopping_merged_note', args: {
              'count': formatIntForLang(result.merged, context.lang),
            })}';
      }
      showAppSnack(context, message);
    } finally {
      if (mounted) setState(() => _addingToList = false);
    }
  }

  void _openCookMode(RecipeDetail detail) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => _CookModeSheet(
        services: widget.services,
        title: detail.summary.title,
        steps: parseCookingSteps(detail.steps),
      ),
    );
  }

  String _formatIngredient(dynamic ingredient) {
    final lang = widget.services.settings.lang;
    if (ingredient is String) return ingredient;
    if (ingredient is Map) {
      final amount = ingredient['amount'];
      final parts = <String>[
        if (amount != null && formatAmount(amount, lang: lang).isNotEmpty)
          formatAmount(amount, lang: lang),
        if (ingredient['unit'] != null && '${ingredient['unit']}'.trim().isNotEmpty)
          '${ingredient['unit']}'.trim(),
        if (ingredient['name'] != null && '${ingredient['name']}'.trim().isNotEmpty)
          '${ingredient['name']}'.trim(),
      ];
      if (parts.isNotEmpty) return parts.join(' ');
      // Fallback for packs with different key names.
      final fallback = <String>[];
      for (final key in ['amount', 'unit', 'name', 'item', 'ingredient']) {
        final value = ingredient[key];
        if (value != null && '$value'.trim().isNotEmpty) {
          fallback.add(
              key == 'amount' ? formatAmount(value, lang: lang) : '$value'.trim());
        }
      }
      if (fallback.isNotEmpty) return fallback.join(' ');
    }
    return '$ingredient';
  }

  String _formatStep(dynamic step) {
    if (step is String) return step;
    if (step is Map) {
      final text = step['text'] ?? step['instruction'] ?? step['step'];
      if (text != null) return '$text';
    }
    return '$step';
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    final detail = _detail;
    if (detail == null) {
      return Center(
        child: _loaded
            ? Text(t('recipes.empty'))
            : const CircularProgressIndicator(),
      );
    }
    final s = detail.summary;
    final scaledIngredients = scaleIngredients(detail.ingredients, _factor);
    final targetServings = _targetServings;
    return ListView(
      controller: widget.scrollController,
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
      children: [
        Text(s.title, style: Theme.of(context).textTheme.headlineSmall),
        if (s.summary != null && s.summary!.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(s.summary!),
        ],
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (s.cuisine != null) Chip(label: Text(s.cuisine!)),
            if (s.category != null) Chip(label: Text(s.category!)),
            if (s.prepMinutes != null)
              Chip(label: Text('${t('recipes.minutes')}: ${formatIntForLang(s.prepMinutes!, context.lang)}')),
            if (s.cookMinutes != null)
              Chip(label: Text('${t('recipes.minutes')}: ${formatIntForLang(s.cookMinutes!, context.lang)}')),
            if (s.servings != null)
              Chip(label: Text('${t('recipes.servings')}: ${formatIntForLang(s.servings!, context.lang)}')),
          ],
        ),
        const SizedBox(height: 16),
        // Servings / factor stepper: amounts below scale live.
        Row(
          children: [
            Expanded(
              child: Text(
                targetServings != null
                    ? '${t('recipes.servings')}: ${formatAmount(targetServings, lang: context.lang)} '
                        '(${formatAmountForLang(_factor, context.lang)}x)'
                    : '${t('recipes.scale_factor')}: ${formatAmountForLang(_factor, context.lang)}x',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            IconButton(
              tooltip: t('recipes.scale_less'),
              onPressed: _factor > recipeScaleMin
                  ? () => _baseServings != null
                      ? _stepServings(-1)
                      : _setFactor(_factor - 0.5)
                  : null,
              icon: const Icon(Icons.remove_circle_outline),
            ),
            IconButton(
              tooltip: t('recipes.scale_more'),
              onPressed: _factor < recipeScaleMax
                  ? () => _baseServings != null
                      ? _stepServings(1)
                      : _setFactor(_factor + 0.5)
                  : null,
              icon: const Icon(Icons.add_circle_outline),
            ),
            TextButton(
              onPressed: _factor == 1.0 ? null : () => _setFactor(1.0),
              child: Text(t('recipes.scale_reset')),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton.tonalIcon(
            onPressed: detail.ingredients.isEmpty || _addingToList
                ? null
                : _addToShoppingList,
            icon: const Icon(Icons.shopping_cart_outlined),
            label: Text(t('recipes.add_to_shopping')),
          ),
        ),
        const SizedBox(height: 8),
        Text(t('recipes.ingredients'), style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 6),
        for (final ingredient in scaledIngredients)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Text('• ${_formatIngredient(ingredient)}'),
          ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: Text(t('recipes.steps'), style: Theme.of(context).textTheme.titleMedium),
            ),
            FilledButton.tonalIcon(
              onPressed: detail.steps.isEmpty ? null : () => _openCookMode(detail),
              icon: const Icon(Icons.play_circle_outline),
              label: Text(t('recipes.cook_mode')),
            ),
          ],
        ),
        const SizedBox(height: 6),
        for (var i = 0; i < detail.steps.length; i++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Text(
                '${formatIntForLang(i + 1, context.lang)}. ${_formatStep(detail.steps[i])}'),
          ),
        if (detail.sourceName != null) ...[
          const SizedBox(height: 16),
          Text(
            '${t('models.source')}: ${detail.sourceName}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ],
    );
  }
}

/// Step-by-step cook mode: one step at a time, previous/next navigation,
/// and a pausable countdown for steps that carry `timer_sec`
/// (Python `RecipesEngine.cooking_steps` metadata). The periodic timer is
/// always cancelled in [dispose].
class _CookModeSheet extends StatefulWidget {
  const _CookModeSheet({
    required this.services,
    required this.title,
    required this.steps,
  });

  final AppServices services;
  final String title;
  final List<CookingStep> steps;

  @override
  State<_CookModeSheet> createState() => _CookModeSheetState();
}

class _CookModeSheetState extends State<_CookModeSheet> {
  int _index = 0;
  StepCountdown? _countdown;
  Timer? _timer;

  /// Voice step control for this sheet (registered while it is open):
  /// next/previous move between steps, pause toggles the step timer.
  late final StepSessionHandle _stepHandle = StepSessionHandle(
    kind: StepSessionKind.cooking,
    onNext: _voiceNext,
    onPrevious: _voicePrevious,
    onTogglePause: _voiceTogglePause,
  );

  CookingStep? get _step =>
      widget.steps.isEmpty ? null : widget.steps[_index];

  @override
  void initState() {
    super.initState();
    widget.services.stepSessions.register(_stepHandle);
    _armTimerForCurrentStep();
  }

  @override
  void dispose() {
    widget.services.stepSessions.unregister(_stepHandle);
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }

  StepPosition _position() => StepPosition(
        current: widget.steps.isEmpty ? 0 : _index + 1,
        total: widget.steps.length,
        // Unified finished contract (step_session.dart): standing on
        // the last step IS the cooking end state. This used to report
        // false unconditionally, so voice "next" on the last step
        // repeated it forever without the session ever ending.
        finished:
            widget.steps.isNotEmpty && _index >= widget.steps.length - 1,
      );

  Future<StepPosition?> _voiceNext() async {
    if (_index + 1 < widget.steps.length) _goTo(_index + 1);
    return _position();
  }

  Future<StepPosition?> _voicePrevious() async {
    if (_index > 0) _goTo(_index - 1);
    return _position();
  }

  Future<StepPosition?> _voiceTogglePause() async {
    final countdown = _countdown;
    if (countdown == null || countdown.isFinished) return null;
    final wasRunning = countdown.isRunning;
    _toggleTimer();
    return StepPosition(
      current: _index + 1,
      total: widget.steps.length,
      finished: _position().finished,
      paused: wasRunning,
    );
  }

  void _armTimerForCurrentStep() {
    _timer?.cancel();
    _timer = null;
    final seconds = _step?.timerSec;
    _countdown = seconds == null ? null : StepCountdown(seconds);
  }

  void _toggleTimer() {
    final countdown = _countdown;
    if (countdown == null) return;
    setState(() {
      if (countdown.isRunning) {
        countdown.pause();
        _timer?.cancel();
        _timer = null;
      } else {
        countdown.start();
        _timer?.cancel();
        _timer = Timer.periodic(const Duration(seconds: 1), (_) {
          if (!mounted) return;
          setState(() {
            if (countdown.tick()) {
              _timer?.cancel();
              _timer = null;
            }
          });
        });
      }
    });
  }

  void _resetTimer() {
    _timer?.cancel();
    _timer = null;
    setState(() => _countdown?.reset());
  }

  void _goTo(int index) {
    if (index < 0 || index >= widget.steps.length) return;
    setState(() {
      _index = index;
      _armTimerForCurrentStep();
    });
  }

  Future<void> _speakStep() async {
    final step = _step;
    if (step == null) return;
    final t = context.tr;
    try {
      await widget.services.tts.speak(
        '${t('recipes.step_of', args: {'current': '${_index + 1}', 'total': '${widget.steps.length}'})}: ${step.text}',
        lang: widget.services.settings.lang,
      );
    } catch (_) {
      if (mounted) showAppSnack(context, t('voice.unavailable'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    final theme = Theme.of(context);
    final step = _step;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(widget.title, style: theme.textTheme.titleLarge),
              ),
              IconButton(
                icon: const Icon(Icons.mic),
                tooltip: t('voice.title'),
                onPressed: () => runVoiceInput(context),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            t('recipes.step_of', args: {
              'current': formatIntForLang(
                  widget.steps.isEmpty ? 0 : _index + 1, context.lang),
              'total': formatIntForLang(widget.steps.length, context.lang),
            }),
            style: theme.textTheme.labelLarge,
          ),
          const SizedBox(height: 16),
          if (step == null)
            Text(t('recipes.empty'))
          else ...[
            Text(step.text, style: theme.textTheme.titleMedium),
            if (_countdown != null) ...[
              const SizedBox(height: 20),
              Text(
                formatCountdown(_countdown!.remainingSeconds,
                    lang: widget.services.settings.lang),
                textAlign: TextAlign.center,
                style: theme.textTheme.displaySmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: _countdown!.isFinished
                      ? theme.colorScheme.error
                      : theme.colorScheme.primary,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: _countdown!.isFinished ? null : _toggleTimer,
                    icon: Icon(_countdown!.isRunning ? Icons.pause : Icons.play_arrow),
                    label: Text(
                      _countdown!.isRunning
                          ? t('recipes.timer_pause')
                          : t('recipes.timer_start'),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: _resetTimer,
                    icon: const Icon(Icons.restart_alt),
                    label: Text(t('recipes.timer_reset')),
                  ),
                ],
              ),
              if (_countdown!.isFinished)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    t('recipes.timer_done'),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleSmall
                        ?.copyWith(color: theme.colorScheme.error),
                  ),
                ),
            ],
          ],
          const SizedBox(height: 20),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              OutlinedButton.icon(
                onPressed: _index > 0 ? () => _goTo(_index - 1) : null,
                icon: const Icon(Icons.arrow_back),
                label: Text(t('recipes.step_prev')),
              ),
              IconButton(
                tooltip: t('mushaf.play'),
                onPressed: step == null ? null : _speakStep,
                icon: const Icon(Icons.volume_up_outlined),
              ),
              FilledButton.icon(
                onPressed: _index < widget.steps.length - 1
                    ? () => _goTo(_index + 1)
                    : null,
                icon: const Icon(Icons.arrow_forward),
                label: Text(t('recipes.step_next')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
