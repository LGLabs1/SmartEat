import 'package:flutter_test/flutter_test.dart';
import 'package:smarteat/utils/menu_initials.dart';

void main() {
  group('menuItemInitials', () {
    test('returns first two word initials', () {
      expect(menuItemInitials('Chicken Adobo'), 'CA');
    });

    test('returns one initial for single word', () {
      expect(menuItemInitials('Burger'), 'B');
    });

    test('ignores parenthesized and symbol text', () {
      expect(menuItemInitials('Iced Tea (Large) #2'), 'IT');
    });

    test('returns empty for blank names', () {
      expect(menuItemInitials('   '), '');
      expect(menuItemInitials('123'), '');
    });
  });
}
