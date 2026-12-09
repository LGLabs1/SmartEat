import 'package:flutter/material.dart';
import '../config/app_version.dart';
import '../services/attendance_settings_service.dart';
import '../services/bluetooth_printer_service.dart';
import '../services/auth_provider.dart';
import '../services/firebase_service.dart';
import '../services/pos_settings_service.dart';
import '../utils/staff_utils.dart';
import '../theme.dart';
import '../widgets/bluetooth_printer_sheet.dart';
import '../widgets/sage_header_button.dart';
import '../widgets/skeleton_loaders.dart';
import '../widgets/smart_eat_header.dart';
import 'package:provider/provider.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({Key? key}) : super(key: key);

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _isLoading = true;
  bool _isAdmin = false;
  bool _isSavingEateryName = false;
  bool _isSavingEateryAddress = false;
  Map<String, dynamic>? _eateryDetails;
  String? _eateryDetailsError;

  // Receipt printing settings (eatery-wide, persisted via
  // PosSettingsService)
  bool _receiptPrintingEnabled = false;
  bool _autoPrintReceiptEnabled = true;
  String _receiptFooter = 'Powered by SmartEat';
  BluetoothPrinterDevice? _savedPrinter;
  bool _printerConnected = false;
  bool _printerLoading = false;

  // Attendance settings (eatery-wide, admin-write)
  double _fullDayHours = 8;
  int _graceMinutes = 10;
  String _scheduledStart = '';

  AuthProvider? _authProvider;

  @override
  void initState() {
    super.initState();
    final auth = context.read<AuthProvider>();
    _authProvider = auth;
    auth.addListener(_onAuthChanged);
    _initialize();
  }

  Future<void> _initialize() async {
    await Future.wait<void>([
      _loadPosSettings(),
      _loadPrinter(),
      _loadAttendanceSettings(),
      _loadProfile(),
    ]);
    if (!mounted) return;
    setState(() => _isLoading = false);
  }

  @override
  void dispose() {
    _authProvider?.removeListener(_onAuthChanged);
    super.dispose();
  }

  void _onAuthChanged() {
    if (!mounted) return;
    _loadProfile();
  }

  Future<void> _loadProfile() async {
    try {
      var profile = await context.read<AuthProvider>().getCurrentUserProfile();
      if (profile == null) {
        await Future.delayed(const Duration(milliseconds: 150));
        if (!mounted) return;
        profile = await context.read<AuthProvider>().getCurrentUserProfile();
      }
      if (!mounted) return;
      final isAdmin = profile != null && isAdminUser(profile);
      setState(() {
        _isAdmin = isAdmin;
      });
      if (_isAdmin) {
        await _loadEateryDetails(profile);
      } else {
        setState(() {
          _eateryDetails = null;
          _eateryDetailsError = null;
        });
      }
    } catch (_) {
      // Settings remain usable for non-admin users.
    }
  }

  Future<void> _loadEateryDetails(Map<String, dynamic>? profile) async {
    final eateryId = (profile?['eateryId'] ?? '').toString().trim();
    if (eateryId.isEmpty) {
      if (!mounted) return;
      setState(() {
        _eateryDetails = null;
        _eateryDetailsError = 'No eatery is linked to this admin account.';
      });
      return;
    }

    try {
      final details = await FirebaseService.getEatery(eateryId);
      if (!mounted) return;
      setState(() {
        _eateryDetails = details;
        _eateryDetailsError =
            details == null ? 'Eatery details could not be found.' : null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _eateryDetails = null;
        _eateryDetailsError = 'Could not load eatery details: $e';
      });
    }
  }

  Future<void> _editEateryName() async {
    final details = _eateryDetails;
    if (details == null || _isSavingEateryName) return;

    final controller = TextEditingController(
      text: (details['name'] ?? '').toString(),
    );
    final formKey = GlobalKey<FormState>();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Edit eatery name'),
        content: Form(
          key: formKey,
          child: TextFormField(
            controller: controller,
            autofocus: true,
            maxLength: 100,
            decoration: const InputDecoration(labelText: 'Eatery name'),
            validator: (value) {
              final trimmed = value?.trim() ?? '';
              if (trimmed.isEmpty) return 'Enter an eatery name.';
              if (trimmed.length > 100) {
                return 'Name must be 100 characters or fewer.';
              }
              return null;
            },
            onFieldSubmitted: (_) {
              if (formKey.currentState?.validate() ?? false) {
                Navigator.of(context).pop(controller.text.trim());
              }
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (formKey.currentState?.validate() ?? false) {
                Navigator.of(context).pop(controller.text.trim());
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();

    if (name == null || !mounted) return;
    final currentName = (details['name'] ?? '').toString().trim();
    if (name == currentName) return;

    setState(() => _isSavingEateryName = true);
    try {
      final updated =
          await FirebaseService.updateCurrentEateryDetails(name: name);
      if (!mounted) return;
      setState(() {
        _eateryDetails = updated;
        _eateryDetailsError = null;
        _isSavingEateryName = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Eatery name updated.')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSavingEateryName = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not update eatery name: $e')),
      );
    }
  }

  Future<void> _editEateryAddress() async {
    final details = _eateryDetails;
    if (details == null || _isSavingEateryAddress) return;

    final controller = TextEditingController(
      text: (details['address'] ?? '').toString(),
    );
    final formKey = GlobalKey<FormState>();
    final address = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Edit eatery address'),
        content: Form(
          key: formKey,
          child: TextFormField(
            controller: controller,
            autofocus: true,
            maxLength: 200,
            minLines: 2,
            maxLines: 4,
            decoration: const InputDecoration(
              labelText: 'Eatery address',
              hintText: 'Street, city, province',
            ),
            validator: (value) {
              final trimmed = value?.trim() ?? '';
              if (trimmed.length > 200) {
                return 'Address must be 200 characters or fewer.';
              }
              return null;
            },
            onFieldSubmitted: (_) {
              if (formKey.currentState?.validate() ?? false) {
                Navigator.of(context).pop(controller.text.trim());
              }
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (formKey.currentState?.validate() ?? false) {
                Navigator.of(context).pop(controller.text.trim());
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();

    if (address == null || !mounted) return;
    final currentAddress = (details['address'] ?? '').toString().trim();
    if (address == currentAddress) return;

    setState(() => _isSavingEateryAddress = true);
    try {
      final updated =
          await FirebaseService.updateCurrentEateryDetails(address: address);
      if (!mounted) return;
      setState(() {
        _eateryDetails = updated;
        _eateryDetailsError = null;
        _isSavingEateryAddress = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Eatery address updated.')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSavingEateryAddress = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not update eatery address: $e')),
      );
    }
  }

  Future<void> _loadPosSettings() async {
    try {
      final settings = await PosSettingsService.load();
      if (!mounted) return;
      setState(() {
        _receiptPrintingEnabled = settings.receiptPrintingEnabled;
        _autoPrintReceiptEnabled = settings.autoPrintReceiptEnabled;
        _receiptFooter = settings.receiptFooter;
      });
    } catch (_) {
      // Defaults stay in effect; the section still renders.
    }
  }

  Future<void> _updateReceiptSettings({
    bool? receiptPrintingEnabled,
    bool? autoPrintReceiptEnabled,
    String? receiptFooter,
  }) async {
    final previousEnabled = _receiptPrintingEnabled;
    final previousAutoPrint = _autoPrintReceiptEnabled;
    final previousFooter = _receiptFooter;
    setState(() {
      if (receiptPrintingEnabled != null) {
        _receiptPrintingEnabled = receiptPrintingEnabled;
      }
      if (autoPrintReceiptEnabled != null) {
        _autoPrintReceiptEnabled = autoPrintReceiptEnabled;
      }
      if (receiptFooter != null) {
        _receiptFooter = receiptFooter.trim();
      }
    });
    try {
      await PosSettingsService.save(PosSettings(
        receiptPrintingEnabled: _receiptPrintingEnabled,
        autoPrintReceiptEnabled: _autoPrintReceiptEnabled,
        receiptFooter: _receiptFooter,
      ));
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _receiptPrintingEnabled = previousEnabled;
        _autoPrintReceiptEnabled = previousAutoPrint;
        _receiptFooter = previousFooter;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Could not save the receipt setting. Try again.')),
      );
    }
  }

  Future<void> _editReceiptFooter() async {
    final controller = TextEditingController(text: _receiptFooter);
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Receipt footer'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 80,
          decoration: const InputDecoration(
            hintText: PosSettings.defaultReceiptFooter,
            helperText: 'Leave blank to use the default footer.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value == null || !mounted) return;
    final trimmed = value.trim();
    await _updateReceiptSettings(
      receiptFooter:
          trimmed.isEmpty ? PosSettings.defaultReceiptFooter : trimmed,
    );
  }

  Future<void> _loadPrinter() async {
    try {
      final saved = await BluetoothPrinterService.loadSavedPrinter();
      var connected = false;
      if (saved != null) {
        connected = await BluetoothPrinterService.isConnected(saved.address);
      }
      if (!mounted) return;
      setState(() {
        _savedPrinter = saved;
        _printerConnected = connected;
        _printerLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _printerLoading = false);
    }
  }

  Future<void> _openPrinterPicker() async {
    final selected = await showBluetoothPrinterSheet(
      context,
      savedPrinter: _savedPrinter,
    );
    if (selected == null || !mounted) return;
    final connected =
        await BluetoothPrinterService.isConnected(selected.address);
    if (!mounted) return;
    setState(() {
      _savedPrinter = selected;
      _printerConnected = connected;
      _printerLoading = false;
    });
    if (connected) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Connected to ${selected.displayName}')),
      );
    }
  }

  Future<void> _disconnectPrinter() async {
    final printer = _savedPrinter;
    if (printer == null) return;
    setState(() => _printerLoading = true);
    final disconnected =
        await BluetoothPrinterService.disconnect(printer.address);
    if (!mounted) return;
    setState(() {
      _printerConnected = disconnected ? false : _printerConnected;
      _printerLoading = false;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          disconnected
              ? 'Printer disconnected'
              : 'Could not disconnect the printer',
        ),
      ),
    );
  }

  Future<void> _loadAttendanceSettings() async {
    try {
      final settings = await AttendanceSettingsService.load();
      if (!mounted) return;
      setState(() {
        _fullDayHours = settings.fullDayHours;
        _graceMinutes = settings.graceMinutes;
        _scheduledStart = settings.scheduledStart;
      });
    } catch (_) {
      // Defaults stay in effect.
    }
  }

  Future<void> _updateAttendanceSettings({
    double? fullDayHours,
    int? graceMinutes,
    String? scheduledStart,
  }) async {
    final nextFull = fullDayHours ?? _fullDayHours;
    final nextGrace = graceMinutes ?? _graceMinutes;
    final nextStart = scheduledStart ?? _scheduledStart;
    setState(() {
      _fullDayHours = nextFull;
      _graceMinutes = nextGrace;
      _scheduledStart = nextStart;
    });
    try {
      await AttendanceSettingsService.save(AttendanceSettings(
        fullDayHours: nextFull,
        graceMinutes: nextGrace,
        scheduledStart: nextStart,
      ));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not save attendance settings. Try again.'),
        ),
      );
    }
  }

  Future<void> _pickScheduledStart() async {
    final parts = _scheduledStart.split(':');
    final hour = int.tryParse(parts.isNotEmpty ? parts[0] : '') ?? 9;
    final minute = int.tryParse(parts.length > 1 ? parts[1] : '') ?? 0;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: hour, minute: minute),
    );
    if (picked == null) return;
    final value = '${picked.hour.toString().padLeft(2, '0')}:'
        '${picked.minute.toString().padLeft(2, '0')}';
    await _updateAttendanceSettings(scheduledStart: value);
  }

  List<double> _hourOptions(double current) {
    final values = <double>{2, 3, 4, 5, 6, 8, 10, 12, current};
    final sorted = values.toList()..sort();
    return sorted;
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: AppTheme.dashboardTheme,
      child: Scaffold(
        backgroundColor: AppTheme.sageNavy,
        appBar: SmartEatHeader(
          leading: Navigator.of(context).canPop()
              ? IconButton(
                  icon: const Icon(Icons.arrow_back),
                  onPressed: () => Navigator.of(context).maybePop(),
                )
              : null,
          titleText: 'Settings',
          actions: const [SageHeaderButton(), SizedBox(width: 8)],
        ),
        body: _isLoading
            ? const SkeletonSettings(
                showIntro: false, toggleCounts: const [1, 1, 2, 2, 2, 2])
            : ListView(
                padding: const EdgeInsets.fromLTRB(
                  AppTheme.pagePadding,
                  8,
                  AppTheme.pagePadding,
                  32,
                ),
                children: [
                  if (_isAdmin) ...[
                    _buildSectionHeader('Eatery Details'),
                    _buildEateryDetailsCard(),
                    const SizedBox(height: 24),
                  ],

                  // Notification Settings Section
                  _buildSectionHeader('Notifications'),
                  _buildNotificationSettingsCard(),
                  if (_isAdmin) ...[
                    const SizedBox(height: 24),
                    _buildSectionHeader('SMS Alerts'),
                    _buildSmsSettingsCard(),
                  ],
                  if (_isAdmin) ...[
                    const SizedBox(height: 24),
                    _buildSectionHeader('Attendance'),
                    _buildAttendanceSettingsCard(),
                  ],
                  const SizedBox(height: 24),

                  // Receipt Printing Section
                  _buildSectionHeader('Receipt & POS'),
                  _buildReceiptPrintingCard(),
                  const SizedBox(height: 24),

                  // About Section
                  _buildSectionHeader('About'),
                  _buildAboutCard(),
                ],
              ),
      ),
    );
  }

  Widget _buildEateryDetailsCard() {
    final scheme = Theme.of(context).colorScheme;
    final details = _eateryDetails;
    return Card(
      elevation: 0,
      color: scheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.cardRadius),
        side: BorderSide(color: scheme.outline.withValues(alpha: 0.25)),
      ),
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.storefront_outlined),
            title: const Text('Eatery name'),
            subtitle: Text(
              _eateryDetailsError ??
                  (details?['name']?.toString().trim().isNotEmpty == true
                      ? details!['name'].toString()
                      : 'Not set'),
            ),
            trailing: _isSavingEateryName
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : IconButton(
                    tooltip: 'Edit eatery name',
                    onPressed: details == null ? null : _editEateryName,
                    icon: const Icon(Icons.edit_outlined),
                  ),
          ),
          if (details != null) ...[
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.tag),
              title: const Text('Eatery ID'),
              subtitle: SelectableText(
                (details['eateryId'] ?? details['id'] ?? '').toString(),
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.location_on_outlined),
              title: const Text('Address'),
              subtitle: Text(
                (details['address'] ?? '').toString().trim().isEmpty
                    ? 'Not set'
                    : details['address'].toString(),
              ),
              trailing: _isSavingEateryAddress
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : IconButton(
                      tooltip: 'Edit eatery address',
                      onPressed: details == null ? null : _editEateryAddress,
                      icon: const Icon(Icons.edit_outlined),
                    ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildNotificationSettingsCard() {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      color: scheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.cardRadius),
        side: BorderSide(color: scheme.outline.withValues(alpha: 0.25)),
      ),
      child: ListTile(
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: AppTheme.sageAccent.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(12),
          ),
          child: const Icon(Icons.notifications_active_outlined,
              color: AppTheme.sageAccent, size: 20),
        ),
        title: const Text('Notification preferences'),
        subtitle: const Text('Alerts, reminders, and test notifications'),
        trailing: Icon(Icons.chevron_right, color: scheme.primary),
        onTap: () => Navigator.of(context).pushNamed('/settings/notifications'),
      ),
    );
  }

  Widget _buildSmsSettingsCard() {
    return Card(
      elevation: 0,
      color: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.cardRadius),
        side: BorderSide(
          color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.25),
        ),
      ),
      child: ListTile(
        leading: const Icon(Icons.sms_outlined),
        title: const Text('SMS Alerts'),
        subtitle:
            const Text('Text low stock, bill, and sales alerts to your phone'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.of(context).pushNamed('/settings/sms'),
      ),
    );
  }

  Widget _buildAttendanceSettingsCard() {
    final scheme = Theme.of(context).colorScheme;
    final graceOptions = <int>{0, 5, 10, 15, 20, 30, _graceMinutes}.toList()
      ..sort();

    return Card(
      elevation: 0,
      color: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.cardRadius),
        side: BorderSide(
          color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.25),
        ),
      ),
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.schedule),
            title: const Text('Full day hours'),
            subtitle: const Text('Shift hours needed for a full work unit'),
            trailing: DropdownButton<double>(
              value: _fullDayHours,
              underline: const SizedBox(),
              items: [
                for (final value in _hourOptions(_fullDayHours))
                  DropdownMenuItem(
                    value: value,
                    child: Text('${value.toStringAsFixed(0)} h'),
                  ),
              ],
              onChanged: (value) {
                if (value != null) {
                  _updateAttendanceSettings(fullDayHours: value);
                }
              },
            ),
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.hourglass_bottom),
            title: const Text('Grace period'),
            subtitle: const Text('Late minutes allowed after scheduled start'),
            trailing: DropdownButton<int>(
              value: _graceMinutes,
              underline: const SizedBox(),
              items: [
                for (final value in graceOptions)
                  DropdownMenuItem(value: value, child: Text('$value min')),
              ],
              onChanged: (value) {
                if (value != null) {
                  _updateAttendanceSettings(graceMinutes: value);
                }
              },
            ),
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.alarm),
            title: const Text('Scheduled start'),
            subtitle: Text(
              _scheduledStart.isEmpty
                  ? 'Not set - lateness tracking is inactive'
                  : 'Lateness uses this start time (${_scheduledStart})',
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_scheduledStart.isNotEmpty)
                  IconButton(
                    tooltip: 'Clear start time',
                    icon: const Icon(Icons.close),
                    onPressed: () =>
                        _updateAttendanceSettings(scheduledStart: ''),
                  ),
                IconButton(
                  tooltip: 'Pick start time',
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: _pickScheduledStart,
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Row(
              children: [
                Icon(Icons.info_outline,
                    size: 16, color: scheme.onSurface.withValues(alpha: 0.6)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Open 24/7: staff may Time In/Out at any hour. '
                    'Overnight shifts roll Time Out to the next day.',
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurface.withValues(alpha: 0.6),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildReceiptPrintingCard() {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      color: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.cardRadius),
        side: BorderSide(
          color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.25),
        ),
      ),
      child: Column(
        children: [
          SwitchListTile(
            title: const Text('Enable Receipt Printing'),
            subtitle: const Text(
                'Allows staff to connect printers from the POS cart and shows the Print receipt switch'),
            value: _receiptPrintingEnabled,
            onChanged: (value) =>
                _updateReceiptSettings(receiptPrintingEnabled: value),
            secondary: const Icon(Icons.print_outlined),
          ),
          const Divider(height: 1),
          SwitchListTile(
            title: const Text('Auto-print completed orders'),
            subtitle: const Text(
                'Print automatically when a connected printer is available'),
            value: _autoPrintReceiptEnabled,
            onChanged: (value) =>
                _updateReceiptSettings(autoPrintReceiptEnabled: value),
            secondary: const Icon(Icons.print),
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.notes_outlined),
            title: const Text('Receipt footer'),
            subtitle: Text(_receiptFooter),
            trailing: const Icon(Icons.edit_outlined),
            onTap: _editReceiptFooter,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.bluetooth),
            title: const Text('Bluetooth Printer'),
            subtitle: Text(
              _savedPrinter == null
                  ? 'No printer selected'
                  : '${_savedPrinter!.displayName}\n${_savedPrinter!.address}',
            ),
            isThreeLine: _savedPrinter != null,
            trailing: _printerLoading
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: _printerConnected
                          ? AppTheme.sageSuccess.withValues(alpha: 0.12)
                          : scheme.surfaceVariant.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: _printerConnected
                            ? AppTheme.sageSuccess.withValues(alpha: 0.35)
                            : scheme.outline.withValues(alpha: 0.3),
                      ),
                    ),
                    child: Text(
                      _printerConnected
                          ? 'Connected'
                          : (_savedPrinter == null ? 'Not Connected' : 'Saved'),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: _printerConnected
                            ? AppTheme.sageSuccess
                            : scheme.onSurface.withValues(alpha: 0.7),
                      ),
                    ),
                  ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _printerLoading ? null : _openPrinterPicker,
                    icon: const Icon(Icons.bluetooth_searching, size: 18),
                    label: const Text('Search Bluetooth Devices'),
                  ),
                ),
                if (_printerConnected && _savedPrinter != null) ...[
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: _printerLoading ? null : _disconnectPrinter,
                    child: const Text('Disconnect'),
                  ),
                ],
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Row(
              children: [
                Icon(Icons.info_outline,
                    size: 15, color: scheme.onSurface.withValues(alpha: 0.6)),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Connects this device directly to the printer over Bluetooth.',
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurface.withValues(alpha: 0.6),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAboutCard() {
    return Card(
      elevation: 0,
      color: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.cardRadius),
        side: BorderSide(
          color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.25),
        ),
      ),
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: const Text('About Smart Eat'),
            subtitle: Text('Version ${AppVersion.display}'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              showAboutDialog(
                context: context,
                applicationName: 'Smart Eat',
                applicationVersion: AppVersion.display,
                applicationIcon: Icon(
                  Icons.restaurant,
                  color: Theme.of(context).colorScheme.primary,
                  size: 48,
                ),
                children: [
                  const SizedBox(height: 16),
                  const Text(
                    'Smart Eat is a comprehensive eatery management system for restaurants, cafes, and food businesses.',
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, left: 4),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w800,
          color: scheme.onSurface.withValues(alpha: 0.65),
          letterSpacing: 0.5,
        ),
      ),
    );
  }
}
