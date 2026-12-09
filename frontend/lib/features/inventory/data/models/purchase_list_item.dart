class PurchaseListItem {
  final String itemId;
  final String name;
  final String unit;
  final String? purchaseUnit;
  final double conversionFactor;
  final double qty;
  final double unitCost;
  final bool checked;
  final int? shelfLifeDays;

  PurchaseListItem({
    required this.itemId,
    required this.name,
    required this.unit,
    this.purchaseUnit,
    this.conversionFactor = 1.0,
    required this.qty,
    required this.unitCost,
    this.checked = false,
    this.shelfLifeDays,
  });

  double get lineCost => qty * unitCost;

  String get effectivePurchaseUnit {
    final value = (purchaseUnit ?? '').trim();
    return value.isEmpty ? unit : value;
  }

  double get effectiveConversionFactor =>
      conversionFactor > 0 ? conversionFactor : 1.0;

  PurchaseListItem copyWith({
    String? itemId,
    String? name,
    String? unit,
    String? purchaseUnit,
    double? conversionFactor,
    double? qty,
    double? unitCost,
    bool? checked,
    int? shelfLifeDays,
  }) {
    return PurchaseListItem(
      itemId: itemId ?? this.itemId,
      name: name ?? this.name,
      unit: unit ?? this.unit,
      purchaseUnit: purchaseUnit ?? this.purchaseUnit,
      conversionFactor: conversionFactor ?? this.conversionFactor,
      qty: qty ?? this.qty,
      unitCost: unitCost ?? this.unitCost,
      checked: checked ?? this.checked,
      shelfLifeDays: shelfLifeDays ?? this.shelfLifeDays,
    );
  }

  factory PurchaseListItem.fromJson(Map<String, dynamic> json) {
    return PurchaseListItem(
      itemId: json['itemId'] ?? '',
      name: json['name'] ?? '',
      unit: json['unit'] ?? '',
      purchaseUnit: json['purchaseUnit']?.toString(),
      conversionFactor: (json['conversionFactor'] ?? 1.0).toDouble(),
      qty: (json['qty'] ?? 0).toDouble(),
      unitCost: (json['unitCost'] ?? 0).toDouble(),
      checked: json['checked'] ?? false,
      shelfLifeDays: json['shelfLifeDays'] == null
          ? null
          : json['shelfLifeDays'] is num
              ? (json['shelfLifeDays'] as num).toInt()
              : int.tryParse(json['shelfLifeDays'].toString()),
    );
  }

  Map<String, dynamic> toJson() => {
        'itemId': itemId,
        'name': name,
        'unit': unit,
        'purchaseUnit': purchaseUnit,
        'conversionFactor': conversionFactor,
        'qty': qty,
        'unitCost': unitCost,
        'checked': checked,
        if (shelfLifeDays != null) 'shelfLifeDays': shelfLifeDays,
      };
}
