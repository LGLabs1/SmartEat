import 'package:flutter/material.dart';

class ReceiptPrinterTile extends StatelessWidget {
  const ReceiptPrinterTile({
    Key? key,
    required this.printerName,
    required this.connected,
    this.onSetup,
    this.roleLabel,
    this.connectionType = 'Bluetooth',
  }) : super(key: key);

  final String printerName;
  final bool connected;
  final VoidCallback? onSetup;
  final String? roleLabel;
  final String connectionType;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final name = printerName.trim();
    final hasPrinter = name.isNotEmpty;
    final title = roleLabel != null
        ? (hasPrinter ? '$roleLabel: $name' : roleLabel!)
        : (hasPrinter ? name : 'Receipt printer');
    final subtitle = connected
        ? 'Connected via $connectionType'
        : hasPrinter
            ? 'Unavailable via $connectionType'
            : 'No $connectionType printer connected';

    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: Icon(
        connectionType == 'USB'
            ? Icons.usb_outlined
            : connected
                ? Icons.bluetooth_connected
                : Icons.bluetooth,
        color: connected
            ? theme.colorScheme.primary
            : theme.colorScheme.onSurfaceVariant,
      ),
      title: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: Text(subtitle),
      trailing: onSetup == null
          ? null
          : TextButton(
              onPressed: onSetup,
              child: Text(hasPrinter ? 'Change' : 'Connect'),
            ),
    );
  }
}
