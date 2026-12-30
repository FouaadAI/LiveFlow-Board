import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/services/shopping_categories.dart';
import '../common/widgets.dart';

/// The dedicated lists view (final screen audit): every `lists_items`
/// row with its list type and quantity visible — the briefing's task
/// card only ever showed open titles mixed across types, while the
/// voice assistant (`lists_add`) and the recipe → shopping transfer
/// write quantities into exactly these rows. Items can be checked off,
/// edited (title + quantity) and deleted here.
class ListsScreen extends StatefulWidget {
  const ListsScreen({super.key});

  @override
  State<ListsScreen> createState() => _ListsScreenState();
}

class _ListsScreenState extends State<ListsScreen> {
  List<Map<String, Object?>> _items = const [];
  bool _loading = true;

  /// Active type filter: null = all, otherwise 'todo' or 'shopping'.
  String? _typeFilter;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final services = AppScope.of(context);
    final items = await services.db.listListItems(listType: _typeFilter);
    if (!mounted) return;
    setState(() {
      _items = items;
      _loading = false;
    });
  }

  Future<void> _setFilter(String? type) async {
    setState(() {
      _typeFilter = type;
      _loading = true;
    });
    await _load();
  }

  Future<void> _toggle(Map<String, Object?> item, bool done) async {
    final services = AppScope.of(context);
    await services.db.setTaskDone((item['id'] as num).toInt(), done);
    await _load();
  }

  Future<void> _edit(Map<String, Object?> item) async {
    final services = AppScope.of(context);
    final isShopping = (item['list_type'] as String?) == 'shopping';
    final result =
        await showDialog<({String title, String quantity, String? category})>(
      context: context,
      builder: (_) => _ListItemEditDialog(
        title: (item['title'] as String?) ?? '',
        quantity: (item['quantity'] as String?) ?? '',
        category: (item['category'] as String?),
        showCategory: isShopping,
      ),
    );
    if (result == null || !mounted) return;
    final title = result.title.trim();
    final quantity = result.quantity.trim();
    if (title.isEmpty) return;
    await services.db.updateListItem(
      id: (item['id'] as num).toInt(),
      title: title,
      quantity: quantity.isEmpty ? null : quantity,
      category: isShopping ? result.category : (item['category'] as String?),
    );
    await _load();
  }

  Future<void> _delete(Map<String, Object?> item) async {
    final services = AppScope.of(context);
    final t = context.tr;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(t('common.are_you_sure')),
        content: Text(
          t('lists.delete_confirm',
              args: {'name': (item['title'] as String?) ?? ''}),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(t('common.no_keep')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(t('common.yes_delete')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await services.db.deleteListItem((item['id'] as num).toInt());
    if (!mounted) return;
    showAppSnack(context, t('common.deleted'));
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(t('lists.title'))),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                label: Text(t('common.all')),
                selected: _typeFilter == null,
                onSelected: (_) => _setFilter(null),
              ),
              ChoiceChip(
                label: Text(t('lists.type_todo')),
                selected: _typeFilter == 'todo',
                onSelected: (_) => _setFilter('todo'),
              ),
              ChoiceChip(
                label: Text(t('lists.type_shopping')),
                selected: _typeFilter == 'shopping',
                onSelected: (_) => _setFilter('shopping'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_loading)
            const LinearProgressIndicator(minHeight: 2)
          else if (_items.isEmpty)
            Text(t('lists.empty'), style: theme.textTheme.bodyMedium)
          else if (_typeFilter == 'shopping') ...[
            // Phase 4: the shopping list is grouped by supermarket
            // category (walk order, uncategorized last).
            for (final group in groupShoppingItems(_items)) ...[
              Padding(
                padding: const EdgeInsets.only(top: 14, bottom: 2),
                child: Text(
                  t(group.category == null
                      ? 'lists.cat_none'
                      : 'lists.cat_${group.category}'),
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
              ),
              for (final item in group.items) _itemTile(context, item),
            ],
          ] else
            for (final item in _items) _itemTile(context, item),
        ],
      ),
    );
  }

  Widget _itemTile(BuildContext context, Map<String, Object?> item) {
    final t = context.tr;
    final theme = Theme.of(context);
    final category = (item['category'] as String?) ?? '';
    return CheckboxListTile(
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      value: (item['is_done'] as num? ?? 0) != 0,
      onChanged: (value) => _toggle(item, value ?? false),
      title: Text(
        (item['title'] as String?) ?? '',
        style: (item['is_done'] as num? ?? 0) != 0
            ? TextStyle(
                decoration: TextDecoration.lineThrough,
                color: theme.colorScheme.onSurfaceVariant,
              )
            : null,
      ),
      subtitle: Wrap(
        spacing: 6,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          StatusPill(
            label: t(
              (item['list_type'] as String?) == 'shopping'
                  ? 'lists.type_shopping'
                  : 'lists.type_todo',
            ),
            color: theme.colorScheme.primary,
          ),
          if (((item['quantity'] as String?) ?? '').isNotEmpty)
            StatusPill(
              label: item['quantity'] as String,
              color: theme.colorScheme.secondary,
              icon: Icons.scale_outlined,
            ),
          if (category.isNotEmpty && shoppingCategoryKeys.contains(category))
            StatusPill(
              label: t('lists.cat_$category'),
              color: theme.colorScheme.tertiary,
              icon: Icons.storefront_outlined,
            ),
        ],
      ),
      secondary: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: t('common.edit'),
            icon: const Icon(Icons.edit_outlined),
            onPressed: () => _edit(item),
          ),
          IconButton(
            tooltip: t('common.delete'),
            icon: const Icon(Icons.delete_outline),
            onPressed: () => _delete(item),
          ),
        ],
      ),
    );
  }
}

/// List-item edit dialog (title + quantity + supermarket category
/// for shopping items). Stateful so the text controllers live and
/// die with the dialog route itself.
class _ListItemEditDialog extends StatefulWidget {
  const _ListItemEditDialog({
    required this.title,
    required this.quantity,
    required this.category,
    required this.showCategory,
  });

  final String title;
  final String quantity;
  final String? category;
  final bool showCategory;

  @override
  State<_ListItemEditDialog> createState() => _ListItemEditDialogState();
}

class _ListItemEditDialogState extends State<_ListItemEditDialog> {
  late final TextEditingController _titleController;
  late final TextEditingController _quantityController;
  late String? _category;

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(text: widget.title);
    _quantityController = TextEditingController(text: widget.quantity);
    _category = (widget.category != null &&
            shoppingCategoryKeys.contains(widget.category))
        ? widget.category
        : null;
  }

  @override
  void dispose() {
    _titleController.dispose();
    _quantityController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    return AlertDialog(
      title: Text(t('common.edit')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _titleController,
            decoration: InputDecoration(labelText: t('common.title')),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _quantityController,
            decoration: InputDecoration(labelText: t('lists.quantity')),
          ),
          if (widget.showCategory) ...[
            const SizedBox(height: 10),
            DropdownButtonFormField<String?>(
              initialValue: _category,
              decoration: InputDecoration(labelText: t('lists.category')),
              items: [
                DropdownMenuItem<String?>(
                  value: null,
                  child: Text(t('lists.cat_none')),
                ),
                for (final key in shoppingCategoryKeys)
                  DropdownMenuItem<String?>(
                    value: key,
                    child: Text(t('lists.cat_$key')),
                  ),
              ],
              onChanged: (value) => setState(() => _category = value),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(t('common.cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop((
                title: _titleController.text,
                quantity: _quantityController.text,
                category: _category,
              )),
          child: Text(t('common.save')),
        ),
      ],
    );
  }
}
