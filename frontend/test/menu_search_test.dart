import 'package:flutter_test/flutter_test.dart';
import 'package:smarteat/utils/menu_search.dart';

void main() {
  const items = [
    {'name': 'Chicken Adobo', 'category': 'Meals', 'price': 120, 'description': 'Classic soy vinegar'},
    {'name': 'Iced Tea', 'category': 'Drinks', 'price': 45, 'description': 'Refreshing'},
    {'name': 'Pork Sisig', 'category': 'Meals', 'price': 150, 'description': 'Sizzling'},
  ];

  test('matches name tokens case-insensitively', () {
    final results = filterAndRankMenuItems(List<Map<String, dynamic>>.from(items), 'chicken');
    expect(results.map((e) => e['name']), ['Chicken Adobo']);
  });

  test('matches initials', () {
    final results = filterAndRankMenuItems(List<Map<String, dynamic>>.from(items), 'ca');
    expect(results.map((e) => e['name']), contains('Chicken Adobo'));
  });

  test('matches category and price', () {
    expect(filterAndRankMenuItems(List<Map<String, dynamic>>.from(items), 'drinks').single['name'], 'Iced Tea');
    expect(filterAndRankMenuItems(List<Map<String, dynamic>>.from(items), '150').single['name'], 'Pork Sisig');
  });

  test('returns suggestions limited and ranked', () {
    final suggestions = menuSearchSuggestions(List<Map<String, dynamic>>.from(items), 'a', limit: 2);
    expect(suggestions.length, 2);
  });
}
