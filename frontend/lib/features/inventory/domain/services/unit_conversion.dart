class UnitConversionException implements Exception {
  const UnitConversionException(this.message);

  final String message;

  @override
  String toString() => message;
}

class UnitDefinition {
  const UnitDefinition({
    required this.code,
    required this.label,
    required this.family,
    required this.factorToBase,
  });

  final String code;
  final String label;
  final String family;
  final double factorToBase;
}

class UnitConversion {
  static const Map<String, String> _aliases = {
    'g': 'g',
    'gram': 'g',
    'grams': 'g',
    'kg': 'kg',
    'kilogram': 'kg',
    'kilograms': 'kg',
    'mg': 'mg',
    'milligram': 'mg',
    'milligrams': 'mg',
    'ml': 'ml',
    'milliliter': 'ml',
    'milliliters': 'ml',
    'millilitre': 'ml',
    'millilitres': 'ml',
    'l': 'l',
    'liter': 'l',
    'liters': 'l',
    'litre': 'l',
    'litres': 'l',
    'pc': 'pcs',
    'pcs': 'pcs',
    'piece': 'pcs',
    'pieces': 'pcs',
    'bottle': 'pcs',
    'bottles': 'pcs',
    'can': 'pcs',
    'cans': 'pcs',
    'pack': 'pack',
    'packs': 'pack',
    'box': 'box',
    'boxes': 'box',
    'dozen': 'dozen',
    'dozens': 'dozen',
  };

  static const Map<String, String> _families = {
    'g': 'mass',
    'kg': 'mass',
    'mg': 'mass',
    'ml': 'volume',
    'l': 'volume',
    'pcs': 'count',
    'pack': 'count',
    'box': 'count',
    'dozen': 'count',
  };

  static const Map<String, double> _toCanonical = {
    'mg': 0.001,
    'g': 1,
    'kg': 1000,
    'ml': 1,
    'l': 1000,
    'pcs': 1,
    'pack': 1,
    'box': 1,
    'dozen': 1,
  };

  /// Units offered in pickers. `dozen` is intentionally excluded but remains
  /// supported for legacy records through the conversion maps above.
  static const List<UnitDefinition> catalog = [
    UnitDefinition(
        code: 'mg',
        label: 'Milligrams(mg)',
        family: 'mass',
        factorToBase: 0.001),
    UnitDefinition(
        code: 'g', label: 'Grams(g)', family: 'mass', factorToBase: 1),
    UnitDefinition(
        code: 'kg', label: 'Kilograms(kg)', family: 'mass', factorToBase: 1000),
    UnitDefinition(
        code: 'ml', label: 'Milliliters(ml)', family: 'volume', factorToBase: 1),
    UnitDefinition(
        code: 'l', label: 'Liters(l)', family: 'volume', factorToBase: 1000),
    UnitDefinition(
        code: 'pcs', label: 'Pieces(pcs)', family: 'count', factorToBase: 1),
    UnitDefinition(
        code: 'pack', label: 'Packs(pack)', family: 'count', factorToBase: 1),
    UnitDefinition(
        code: 'box', label: 'Boxes(box)', family: 'count', factorToBase: 1),
  ];

  static List<String> get catalogCodes =>
      catalog.map((unit) => unit.code).toList(growable: false);

  static UnitDefinition? definitionFor(String unit) {
    final normalized = normalizeUnit(unit);
    for (final definition in catalog) {
      if (definition.code == normalized) return definition;
    }
    return null;
  }

  static String? familyOf(String unit) => _families[normalizeUnit(unit)];

  static bool isKnownUnit(String unit) =>
      _families.containsKey(normalizeUnit(unit));

  static List<String> unitsForFamily(String family) => catalog
      .where((unit) => unit.family == family)
      .map((unit) => unit.code)
      .toList(growable: false);

  static String _referenceUnitForFamily(String family) {
    switch (family) {
      case 'mass':
        return 'g';
      case 'volume':
        return 'ml';
      default:
        return 'pcs';
    }
  }

  /// A static equivalence hint such as `1 kg = 1000 g`. Returns null for
  /// count units, which do not convert between each other.
  static String? conversionHint(String unit) {
    final normalized = normalizeUnit(unit);
    final family = _families[normalized];
    final factor = _toCanonical[normalized];
    if (family == null || factor == null || family == 'count') return null;
    final reference = _referenceUnitForFamily(family);
    if (normalized == reference) {
      return 'Base unit: $reference';
    }
    final referenceFactor = _toCanonical[reference] ?? 1;
    return '1 $normalized = ${formatNumber(factor / referenceFactor)} $reference';
  }

  /// A live conversion such as `2.5 kg = 2500 g`. Returns null when the units
  /// are identical, incompatible, or count units.
  static String? describeConversion(
    double qty,
    String fromUnit,
    String toUnit,
  ) {
    final from = normalizeUnit(fromUnit);
    final to = normalizeUnit(toUnit);
    if (from.isEmpty || to.isEmpty || from == to) return null;
    final family = _families[from];
    if (family == null || family == 'count' || _families[to] != family) {
      return null;
    }
    final converted = convert(qty, from, to);
    return '${formatNumber(qty)} $from = ${formatNumber(converted)} $to';
  }

  static String formatNumber(double value) {
    if (!value.isFinite) return value.toString();
    if (value == value.roundToDouble()) return value.toStringAsFixed(0);
    final fixed = value.toStringAsFixed(2);
    return fixed
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
  }

  static double toBase(double qty, double conversionFactor) {
    if (conversionFactor <= 0) return qty;
    return qty * conversionFactor;
  }

  static double fromBase(double qtyBase, double conversionFactor) {
    if (conversionFactor <= 0) return qtyBase;
    return qtyBase / conversionFactor;
  }

  static double normalizeFactor(double? factor) {
    if (factor == null || factor <= 0) return 1.0;
    return factor;
  }

  static String normalizeUnit(String unit) {
    final normalized = unit.trim().toLowerCase();
    if (normalized.isEmpty) return '';
    return _aliases[normalized] ?? normalized;
  }

  static bool isCompatible(String fromUnit, String toUnit) {
    final from = normalizeUnit(fromUnit);
    final to = normalizeUnit(toUnit);
    if (from.isEmpty || to.isEmpty) return false;
    if (from == to) return true;
    final fromFamily = _families[from];
    final toFamily = _families[to];
    if (fromFamily == null || toFamily == null) return false;
    return fromFamily == toFamily;
  }

  static double convert(double value, String fromUnit, String toUnit) {
    final from = normalizeUnit(fromUnit);
    final to = normalizeUnit(toUnit);
    if (from.isEmpty || to.isEmpty) return value;
    if (from == to) return value;

    final fromFamily = _families[from];
    final toFamily = _families[to];
    final fromFactor = _toCanonical[from];
    final toFactor = _toCanonical[to];

    if (fromFamily == null ||
        toFamily == null ||
        fromFactor == null ||
        toFactor == null ||
        fromFamily != toFamily) {
      throw UnitConversionException(
        'Cannot convert $fromUnit to $toUnit. Use compatible mass or volume units.',
      );
    }

    return value * fromFactor / toFactor;
  }

  static double costPerUnit({
    required double inventoryUnitCost,
    required String inventoryUnit,
    required String recipeUnit,
  }) {
    return inventoryUnitCost * convert(1, recipeUnit, inventoryUnit);
  }
}
