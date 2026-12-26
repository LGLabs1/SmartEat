library;

const String receiptPrintingDisabledMessage =
    'Receipt printing is disabled. Ask an admin to enable it in Settings > Receipt & POS.';

const String kitchenPrintingDisabledMessage =
    'Kitchen ticket printing is disabled. Ask an admin to enable it in Settings > Receipt & POS.';

bool canConnectPrinter({
  required bool isAdmin,
  required bool receiptPrintingEnabled,
}) {
  return isAdmin || receiptPrintingEnabled;
}

bool canConnectKitchenPrinter({
  required bool isAdmin,
  required bool kitchenPrintingEnabled,
}) {
  return isAdmin || kitchenPrintingEnabled;
}

bool canManagePrinter({
  required bool isAdmin,
  required bool enabled,
}) {
  return isAdmin || enabled;
}
