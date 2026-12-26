import 'package:flutter/material.dart';

class ReceiptPrinterTile extends StatelessWidget {
  const ReceiptPrinterTile({
    Key? key,
    required this.printerName,
    required this.connected,
    required this.onSetup,
    this.roleLabel,
  }) : super(key: key);

  final String printerName;
  final bool connected;
  final VoidCallback onSetup;
  final String? roleLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final name = printerName.trim();
    final hasPrinter = name.isNotEmpty;
    final title = roleLabel != null
        ? (hasPrinter ? '$roleLabel: $name' : roleLabel!)
        : (hasPrinter ? name : 'Receipt printer');
    final subtitle = connected
        ? 'Connected via Bluetooth'
        : hasPrinter
            ? 'Saved but disconnected'
            : 'No Bluetooth printer connected';

    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: Icon(
        connected ? Icons.bluetooth_connected : Icons.bluetooth,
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
      trailing: TextButton(
        onPressed: onSetup,
        child: Text(hasPrinter ? 'Change' : 'Connect'),
      ),
    );
  }
}
