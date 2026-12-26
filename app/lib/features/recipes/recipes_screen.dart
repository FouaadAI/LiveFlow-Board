import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/db/content_repository.dart';
import '../../core/i18n/i18n.dart';
import '../common/widgets.dart';

class RecipesScreen extends StatefulWidget {
  const RecipesScreen({super.key});

  @override
  State<RecipesScreen> createState() => _RecipesScreenState();
}

class _RecipesScreenState extends State<RecipesScreen> {
  final TextEditingController _queryController = TextEditingController();
  List<RecipeSummary> _results = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _search(''));
  }

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
  }

  Future<void> _search(String query) async {
    final services = AppScope.of(context);
    if (!mounted) return;
    setState(() => _loading = true);
    final results = await services.content.searchRecipes(query);
    if (!mounted) return;
    setState(() {
      _results = results;
      _loading = false;
    });
  }

  void _openDetail(RecipeSummary summary) {
    final services = AppScope.of(context);
    final t = context.tr;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.8,
        maxChildSize: 0.95,
        builder: (context, scrollController) => FutureBuilder<RecipeDetail?>(
          future: services.content.getRecipe(summary.id),
          builder: (context, snapshot) {
            final detail = snapshot.data;
            if (detail == null) {
              return Center(
                child: snapshot.connectionState == ConnectionState.waiting
                    ? const CircularProgressIndicator()
                    : Text(t('recipes.empty')),
              );
            }
            final s = detail.summary;
            return ListView(
              controller: scrollController,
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
                      Chip(label: Text('${t('recipes.minutes')}: ${s.prepMinutes}')),
                    if (s.cookMinutes != null)
                      Chip(label: Text('${t('recipes.minutes')}: ${s.cookMinutes}')),
                    if (s.servings != null)
                      Chip(label: Text('${t('recipes.servings')}: ${s.servings}')),
                  ],
                ),
                const SizedBox(height: 16),
                Text(t('recipes.ingredients'), style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 6),
                for (final ingredient in detail.ingredients)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text('• ${_formatIngredient(ingredient)}'),
                  ),
                const SizedBox(height: 16),
                Text(t('recipes.steps'), style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 6),
                for (var i = 0; i < detail.steps.length; i++)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Text('${i + 1}. ${_formatStep(detail.steps[i])}'),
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
          },
        ),
      ),
    );
  }

  String _formatIngredient(dynamic ingredient) {
    if (ingredient is String) return ingredient;
    if (ingredient is Map) {
      final parts = <String>[];
      for (final key in ['amount', 'unit', 'name', 'item', 'ingredient']) {
        final value = ingredient[key];
        if (value != null && '$value'.trim().isNotEmpty) parts.add('$value'.trim());
      }
      if (parts.isNotEmpty) return parts.join(' ');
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
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                t('recipes.results', args: {'count': '${_results.length}'}),
                style: Theme.of(context).textTheme.labelMedium,
              ),
            ),
          ),
          Expanded(
            child: ReadingRulerOverlay(
              enabled: services.settings.readingRuler,
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _results.isEmpty
                      ? EmptyHint(icon: Icons.search_off, title: t('recipes.empty'))
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                          itemCount: _results.length,
                          itemBuilder: (context, index) {
                            final recipe = _results[index];
                            return Card(
                              child: ListTile(
                                title: Text(recipe.title),
                                subtitle: Text(
                                  [
                                    if (recipe.cuisine != null) recipe.cuisine!,
                                    if (recipe.category != null) recipe.category!,
                                    if (recipe.prepMinutes != null || recipe.cookMinutes != null)
                                      '${(recipe.prepMinutes ?? 0) + (recipe.cookMinutes ?? 0)} ${t('recipes.minutes')}',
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
