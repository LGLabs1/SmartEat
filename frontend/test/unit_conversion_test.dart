import 'package:flutter_test/flutter_test.dart';
import 'package:smarteat/features/inventory/data/models/purchase_list_item.dart';
import 'package:smarteat/features/inventory/domain/services/unit_conversion.dart';

void main() {
  group('UnitConversion catalog', () {
    test('catalog excludes dozen but still supports legacy dozen', () {
      expect(UnitConversion.catalogCodes, isNot(contains('dozen')));
      expect(UnitConversion.isKnownUnit('dozen'), isTrue);
      expect(UnitConversion.convert(1, 'dozen', 'pcs'), 1);
    });

    test('maps legacy can and bottle units to pcs', () {
      expect(UnitConversion.normalizeUnit('bottle'), 'pcs');
      expect(UnitConversion.normalizeUnit('bottles'), 'pcs');
      expect(UnitConversion.normalizeUnit('can'), 'pcs');
      expect(UnitConversion.normalizeUnit('cans'), 'pcs');
      expect(UnitConversion.isKnownUnit('can'), isTrue);
      expect(UnitConversion.convert(1, 'bottle', 'pcs'), 1);
      expect(UnitConversion.catalogCodes, isNot(contains('bottle')));
      expect(UnitConversion.catalogCodes, isNot(contains('can')));
    });

    test('catalog contains metric and count units', () {
      expect(
        UnitConversion.catalogCodes,
        containsAll(<String>[
          'mg',
          'g',
          'kg',
          'ml',
          'l',
          'pcs',
          'pack',
          'box',
        ]),
      );
    });

    test('unitsForFamily and familyOf resolve families', () {
      expect(UnitConversion.unitsForFamily('mass'), ['mg', 'g', 'kg']);
      expect(UnitConversion.unitsForFamily('volume'), ['ml', 'l']);
      expect(UnitConversion.familyOf('KG'), 'mass');
      expect(UnitConversion.familyOf('unknown'), isNull);
    });

    test('conversionHint shows static equivalences', () {
      expect(UnitConversion.conversionHint('kg'), '1 kg = 1000 g');
      expect(UnitConversion.conversionHint('g'), 'Base unit: g');
      expect(UnitConversion.conversionHint('pcs'), isNull);
    });

    test('catalog excludes cl and dl', () {
      expect(UnitConversion.catalogCodes, isNot(contains('cl')));
      expect(UnitConversion.catalogCodes, isNot(contains('dl')));
      expect(UnitConversion.isKnownUnit('cl'), isFalse);
      expect(UnitConversion.isKnownUnit('dl'), isFalse);
      expect(UnitConversion.isKnownUnit('centiliter'), isFalse);
      expect(UnitConversion.isKnownUnit('deciliter'), isFalse);
    });

    test('catalog labels show full units with shorthand', () {
      expect(UnitConversion.definitionFor('mg')?.label, 'Milligrams(mg)');
      expect(UnitConversion.definitionFor('g')?.label, 'Grams(g)');
      expect(UnitConversion.definitionFor('pcs')?.label, 'Pieces(pcs)');
      expect(UnitConversion.definitionFor('can')?.label, 'Pieces(pcs)');
    });

    test('formatNumber shows decimals only when fractional', () {
      expect(UnitConversion.formatNumber(10), '10');
      expect(UnitConversion.formatNumber(10.0), '10');
      expect(UnitConversion.formatNumber(10.5), '10.5');
      expect(UnitConversion.formatNumber(10.25), '10.25');
      expect(UnitConversion.formatNumber(10.2), '10.2');
    });

    test('describeConversion formats live values', () {
      expect(
          UnitConversion.describeConversion(2.5, 'kg', 'g'), '2.5 kg = 2500 g');
      expect(UnitConversion.describeConversion(1, 'l', 'ml'), '1 l = 1000 ml');
      expect(UnitConversion.describeConversion(1, 'kg', 'pcs'), isNull);
      expect(UnitConversion.describeConversion(1, 'kg', 'kg'), isNull);
    });

    test('costPerUnit converts inventory cost to the recipe unit', () {
      final cost = UnitConversion.costPerUnit(
        inventoryUnitCost: 100,
        inventoryUnit: 'kg',
        recipeUnit: 'g',
      );
      expect(cost, closeTo(0.1, 1e-9));
    });
  });

  group('PurchaseListItem conversion', () {
    test('falls back to the base unit when no purchase unit is set', () {
      final item = PurchaseListItem(
        itemId: 'i1',
        name: 'Rice',
        unit: 'kg',
        qty: 2,
        unitCost: 50,
      );
      expect(item.effectivePurchaseUnit, 'kg');
      expect(item.effectiveConversionFactor, 1.0);
    });

    test('converts purchase quantity and cost to base units', () {
      final item = PurchaseListItem(
        itemId: 'i2',
        name: 'Rice',
        unit: 'kg',
        purchaseUnit: 'sack',
        conversionFactor: 25,
        qty: 2,
        unitCost: 1250,
      );
      final qtyBase = item.qty * item.effectiveConversionFactor;
      final unitCostPerBase = item.unitCost / item.effectiveConversionFactor;
      expect(qtyBase, 50);
      expect(unitCostPerBase, 50);
    });
  });
}
