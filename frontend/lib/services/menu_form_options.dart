const List<String> menuCategoryOptions = <String>[
  'Chicken',
  'Pork',
  'Beef',
  'Seafood',
  'Veggies',
  'Egg',
  'Tofu',
  'Rice',
  'Noodles',
  'Pasta',
  'Soup',
  'Salad',
  'Sandwich',
  'Burger',
  'Pizza',
  'Snacks',
  'Breakfast',
  'Dessert',
  'Drinks',
  'Coffee',
  'Tea',
  'Juices',
  'Others',
];

List<String> menuCategoryChoices(Iterable<String> categoriesInUse) {
  final base = menuCategoryOptions.toSet();
  final custom = <String>{};

  for (final raw in categoriesInUse) {
    final category = raw.trim();
    if (category.isNotEmpty && !base.contains(category)) {
      custom.add(category);
    }
  }

  final sortedCustom = custom.toList()..sort();

  return <String>[...menuCategoryOptions, ...sortedCustom];
}
