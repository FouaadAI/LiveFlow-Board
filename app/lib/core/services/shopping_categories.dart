/// Supermarket categories for the shopping list (Phase 4).
///
/// The category is a stable KEY stored in `lists_items.category`
/// (schema v2 column); the UI localizes it via
/// `lists.cat_<key>`. The order below is a typical supermarket walk
/// order — the grouped shopping view follows it, with uncategorized
/// items (null/empty/unknown key) in a final group of their own.
/// Categories are assigned by hand in the lists view: recipe
/// transfers and voice-added items carry no category data, so
/// nothing is ever guessed or auto-assigned silently.
library;

/// The category keys in display (supermarket walk) order.
const List<String> shoppingCategoryKeys = [
  'produce',
  'bakery',
  'dairy',
  'meat_fish',
  'frozen',
  'pantry',
  'drinks',
  'household',
  'other',
];

/// One group of the grouped shopping view: [category] is a
/// `shoppingCategoryKeys` entry, or null for the uncategorized group.
class ShoppingGroup {
  const ShoppingGroup({required this.category, required this.items});

  final String? category;
  final List<Map<String, Object?>> items;
}

/// Groups shopping rows by their stored category: known categories in
/// [shoppingCategoryKeys] order, uncategorized (and unknown keys)
/// last. Empty groups are omitted; item order inside a group is the
/// input order.
List<ShoppingGroup> groupShoppingItems(List<Map<String, Object?>> items) {
  final byCategory = <String, List<Map<String, Object?>>>{};
  final uncategorized = <Map<String, Object?>>[];
  for (final item in items) {
    final category = (item['category'] as String?)?.trim() ?? '';
    if (category.isNotEmpty && shoppingCategoryKeys.contains(category)) {
      byCategory.putIfAbsent(category, () => []).add(item);
    } else {
      uncategorized.add(item);
    }
  }
  return [
    for (final key in shoppingCategoryKeys)
      if ((byCategory[key] ?? const []).isNotEmpty)
        ShoppingGroup(category: key, items: byCategory[key]!),
    if (uncategorized.isNotEmpty)
      ShoppingGroup(category: null, items: uncategorized),
  ];
}
