library;

const String receiptPrintingDisabledMessage =
    'Receipt printing is disabled. Ask an admin to enable it in Settings > Receipt & POS.';

bool canConnectPrinter({
  required bool isAdmin,
  required bool receiptPrintingEnabled,
}) {
  return isAdmin || receiptPrintingEnabled;
}
