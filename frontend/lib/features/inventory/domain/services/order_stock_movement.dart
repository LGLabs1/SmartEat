String orderConsumptionMovementId(
  String orderId,
  String itemId, {
  String prefix = 'sale',
}) =>
    '${prefix}_${orderId.trim()}_${itemId.trim()}';

String orderConsumptionMovementPrefix({bool staffMeal = false}) =>
    staffMeal ? 'staff_meal' : 'sale';

String orderConsumptionReferenceType({bool staffMeal = false}) =>
    staffMeal ? 'staff_meal' : 'order';

String orderConsumptionReasonCode({
  required bool direct,
  bool staffMeal = false,
}) {
  if (staffMeal) {
    return direct ? 'staff_meal_direct_order' : 'staff_meal_recipe_order';
  }
  return direct ? 'pos_direct_order' : 'pos_recipe_order';
}

Map<String, dynamic> buildOrderConsumptionMovement({
  required String orderId,
  required String eateryId,
  required String itemId,
  required double qtyBeforeBase,
  required double qtyAfterBase,
  required double changeBase,
  required double unitCostAtEvent,
  required dynamic timestamp,
  String? performedBy,
  String referenceType = 'order',
  String reasonCode = 'pos_recipe_order',
  String idPrefix = 'sale',
}) {
  return <String, dynamic>{
    'id': orderConsumptionMovementId(orderId, itemId, prefix: idPrefix),
    'eateryId': eateryId,
    'itemId': itemId,
    'locationId': 'main',
    'type': 'saleConsumption',
    'referenceType': referenceType,
    'referenceId': orderId,
    'qtyBeforeBase': qtyBeforeBase,
    'qtyAfterBase': qtyAfterBase,
    'changeBase': changeBase,
    'unitCostAtEvent': unitCostAtEvent,
    'totalCostImpact': changeBase * unitCostAtEvent,
    'performedBy': performedBy ?? '',
    'reasonCode': reasonCode,
    'notes': '',
    'timestamp': timestamp,
    'createdAt': timestamp,
  };
}
