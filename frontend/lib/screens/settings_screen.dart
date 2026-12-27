import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import '../config/app_version.dart';
import '../services/api_service.dart';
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
  bool _kitchenPrintingEnabled = false;
  bool _autoPrintKitchenTicketEnabled = true;
  String _receiptFooter = 'Powered by SmartEat';
  int _receiptPaperWidthMm = PosSettings.defaultReceiptPaperWidthMm;
  bool _tableSelectionEnabled = false;
  int _tableCount = 0;
  final TextEditingController _tableCountController = TextEditingController();
  bool _gcashEnabled = false;
  String _gcashAccountName = '';
  String _gcashAccountNumber = '';
  String _gcashQrBase64 = '';
  bool _gcashBusy = false;
  String _defaultPosView = PosSettings.defaultGridView;
  bool _usbReceiptPrintingEnabled =
      PosSettings.defaultUsbReceiptPrintingEnabled;
  String _usbPrinterApiBaseUrl = PosSettings.defaultUsbPrinterApiBaseUrl;
  String _usbCounterPrinterName = PosSettings.defaultUsbCounterPrinterName;
  String _usbKitchenPrinterName = PosSettings.defaultUsbKitchenPrinterName;
  int _orderAutoVoidAfterHours = PosSettings.defaultOrderAutoVoidAfterHours;
  int _orderAutoVoidWarningMinutes =
      PosSettings.defaultOrderAutoVoidWarningMinutes;
  List<String> _availableUsbPrinterNames = const <String>[];
  final TextEditingController _usbPrinterApiBaseUrlController =
      TextEditingController(text: PosSettings.defaultUsbPrinterApiBaseUrl);
  bool _usbPrinterTesting = false;
  String? _usbPrinterStatusMessage;
  final Map<PrinterRole, BluetoothPrinterDevice?> _savedPrinters = {
    PrinterRole.counter: null,
    PrinterRole.kitchen: null,
  };
  final Map<PrinterRole, bool> _printerConnected = {
    PrinterRole.counter: false,
    PrinterRole.kitchen: false,
  };
  final Map<PrinterRole, bool> _printerLoading = {
    PrinterRole.counter: false,
    PrinterRole.kitchen: false,
  };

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
      _loadPrinters(),
      _loadAttendanceSettings(),
      _loadProfile(),
    ]);
    if (!mounted) return;
    setState(() => _isLoading = false);
  }

  @override
  void dispose() {
    _authProvider?.removeListener(_onAuthChanged);
    _tableCountController.dispose();
    _usbPrinterApiBaseUrlController.dispose();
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
        _kitchenPrintingEnabled = settings.kitchenPrintingEnabled;
        _autoPrintKitchenTicketEnabled = settings.autoPrintKitchenTicketEnabled;
        _receiptFooter = settings.receiptFooter;
        _receiptPaperWidthMm = settings.receiptPaperWidthMm;
        _tableSelectionEnabled = settings.tableSelectionEnabled;
        _tableCount = settings.tableCount;
        _gcashEnabled = settings.gcashEnabled;
        _gcashAccountName = settings.gcashAccountName;
        _gcashAccountNumber = settings.gcashAccountNumber;
        _gcashQrBase64 = settings.gcashQrBase64;
        _defaultPosView = PosSettings.normalizeDefaultPosView(
          settings.defaultPosView,
        );
        _usbReceiptPrintingEnabled = settings.usbReceiptPrintingEnabled;
        _usbPrinterApiBaseUrl = PosSettings.normalizeUsbPrinterApiBaseUrl(
          settings.usbPrinterApiBaseUrl,
        );
        _usbPrinterApiBaseUrlController.text = _usbPrinterApiBaseUrl;
        _usbCounterPrinterName = settings.usbCounterPrinterName;
        _usbKitchenPrinterName = settings.usbKitchenPrinterName;
        _orderAutoVoidAfterHours = settings.orderAutoVoidAfterHours;
        _orderAutoVoidWarningMinutes = settings.orderAutoVoidWarningMinutes;
        _tableCountController.text = '$_displayTableCount';
      });
    } catch (_) {
      // Defaults stay in effect; the section still renders.
    }
  }

  int get _displayTableCount => _tableCount > 0 ? _tableCount : 5;

  void _syncTableCountController() {
    final next = '$_displayTableCount';
    if (_tableCountController.text != next) {
      _tableCountController.text = next;
    }
  }

  void _setTableCountFromInput(String value) {
    final parsed = int.tryParse(value.trim());
    if (parsed == null || parsed < 1) return;
    _updateReceiptSettings(tableCount: parsed);
  }

  Future<void> _updateReceiptSettings({
    bool? receiptPrintingEnabled,
    bool? autoPrintReceiptEnabled,
    bool? kitchenPrintingEnabled,
    bool? autoPrintKitchenTicketEnabled,
    String? receiptFooter,
    int? receiptPaperWidthMm,
    bool? tableSelectionEnabled,
    int? tableCount,
    bool? gcashEnabled,
    String? gcashAccountName,
    String? gcashAccountNumber,
    String? gcashQrBase64,
    String? defaultPosView,
    bool? usbReceiptPrintingEnabled,
    String? usbPrinterApiBaseUrl,
    String? usbCounterPrinterName,
    String? usbKitchenPrinterName,
    int? orderAutoVoidAfterHours,
    int? orderAutoVoidWarningMinutes,
  }) async {
    final previousEnabled = _receiptPrintingEnabled;
    final previousAutoPrint = _autoPrintReceiptEnabled;
    final previousKitchenEnabled = _kitchenPrintingEnabled;
    final previousAutoKitchen = _autoPrintKitchenTicketEnabled;
    final previousFooter = _receiptFooter;
    final previousPaperWidth = _receiptPaperWidthMm;
    final previousTableSelection = _tableSelectionEnabled;
    final previousTableCount = _tableCount;
    final previousGcashEnabled = _gcashEnabled;
    final previousGcashName = _gcashAccountName;
    final previousGcashNumber = _gcashAccountNumber;
    final previousGcashQr = _gcashQrBase64;
    final previousDefaultPosView = _defaultPosView;
    final previousUsbEnabled = _usbReceiptPrintingEnabled;
    final previousUsbBaseUrl = _usbPrinterApiBaseUrl;
    final previousUsbCounterPrinterName = _usbCounterPrinterName;
    final previousUsbKitchenPrinterName = _usbKitchenPrinterName;
    final previousOrderAutoVoidAfterHours = _orderAutoVoidAfterHours;
    final previousOrderAutoVoidWarningMinutes = _orderAutoVoidWarningMinutes;
    setState(() {
      if (receiptPrintingEnabled != null) {
        _receiptPrintingEnabled = receiptPrintingEnabled;
      }
      if (autoPrintReceiptEnabled != null) {
        _autoPrintReceiptEnabled = autoPrintReceiptEnabled;
      }
      if (kitchenPrintingEnabled != null) {
        _kitchenPrintingEnabled = kitchenPrintingEnabled;
      }
      if (autoPrintKitchenTicketEnabled != null) {
        _autoPrintKitchenTicketEnabled = autoPrintKitchenTicketEnabled;
      }
      if (receiptFooter != null) {
        _receiptFooter = receiptFooter.trim();
      }
      if (receiptPaperWidthMm != null) {
        _receiptPaperWidthMm =
            PosSettings.normalizeReceiptPaperWidthMm(receiptPaperWidthMm);
      }
      if (tableSelectionEnabled != null) {
        _tableSelectionEnabled = tableSelectionEnabled;
      }
      if (tableCount != null) {
        _tableCount = PosSettings.normalizeTableCount(tableCount);
      }
      if (gcashEnabled != null) _gcashEnabled = gcashEnabled;
      if (gcashAccountName != null) _gcashAccountName = gcashAccountName.trim();
      if (gcashAccountNumber != null) {
        _gcashAccountNumber = gcashAccountNumber.trim();
      }
      if (gcashQrBase64 != null) _gcashQrBase64 = gcashQrBase64.trim();
      if (defaultPosView != null) {
        _defaultPosView = PosSettings.normalizeDefaultPosView(defaultPosView);
      }
      if (usbReceiptPrintingEnabled != null) {
        _usbReceiptPrintingEnabled = usbReceiptPrintingEnabled;
      }
      if (usbPrinterApiBaseUrl != null) {
        _usbPrinterApiBaseUrl = PosSettings.normalizeUsbPrinterApiBaseUrl(
          usbPrinterApiBaseUrl,
        );
        _usbPrinterApiBaseUrlController.text = _usbPrinterApiBaseUrl;
      }
      if (usbCounterPrinterName != null) {
        _usbCounterPrinterName = PosSettings.normalizeUsbPrinterName(
          usbCounterPrinterName,
          PosSettings.defaultUsbCounterPrinterName,
        );
      }
      if (usbKitchenPrinterName != null) {
        _usbKitchenPrinterName = PosSettings.normalizeUsbPrinterName(
          usbKitchenPrinterName,
          PosSettings.defaultUsbKitchenPrinterName,
        );
      }
      if (orderAutoVoidAfterHours != null) {
        _orderAutoVoidAfterHours = PosSettings.normalizeOrderAutoVoidAfterHours(
          orderAutoVoidAfterHours,
        );
      }
      if (orderAutoVoidWarningMinutes != null) {
        _orderAutoVoidWarningMinutes =
            PosSettings.normalizeOrderAutoVoidWarningMinutes(
          orderAutoVoidWarningMinutes,
        );
      }
      if (!_tableSelectionEnabled) {
        _tableCount = 0;
      }
    });
    _syncTableCountController();
    try {
      await PosSettingsService.save(PosSettings(
        receiptPrintingEnabled: _receiptPrintingEnabled,
        autoPrintReceiptEnabled: _autoPrintReceiptEnabled,
        kitchenPrintingEnabled: _kitchenPrintingEnabled,
        autoPrintKitchenTicketEnabled: _autoPrintKitchenTicketEnabled,
        receiptFooter: _receiptFooter,
        receiptPaperWidthMm: _receiptPaperWidthMm,
        tableSelectionEnabled: _tableSelectionEnabled,
        tableCount: _tableCount,
        gcashEnabled: _gcashEnabled,
        gcashAccountName: _gcashAccountName,
        gcashAccountNumber: _gcashAccountNumber,
        gcashQrBase64: _gcashQrBase64,
        defaultPosView: _defaultPosView,
        usbReceiptPrintingEnabled: _usbReceiptPrintingEnabled,
        usbPrinterApiBaseUrl: _usbPrinterApiBaseUrl,
        usbCounterPrinterName: _usbCounterPrinterName,
        usbKitchenPrinterName: _usbKitchenPrinterName,
        orderAutoVoidAfterHours: _orderAutoVoidAfterHours,
        orderAutoVoidWarningMinutes: _orderAutoVoidWarningMinutes,
      ));
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _receiptPrintingEnabled = previousEnabled;
        _autoPrintReceiptEnabled = previousAutoPrint;
        _kitchenPrintingEnabled = previousKitchenEnabled;
        _autoPrintKitchenTicketEnabled = previousAutoKitchen;
        _receiptFooter = previousFooter;
        _receiptPaperWidthMm = previousPaperWidth;
        _tableSelectionEnabled = previousTableSelection;
        _tableCount = previousTableCount;
        _gcashEnabled = previousGcashEnabled;
        _gcashAccountName = previousGcashName;
        _gcashAccountNumber = previousGcashNumber;
        _gcashQrBase64 = previousGcashQr;
        _defaultPosView = previousDefaultPosView;
        _usbReceiptPrintingEnabled = previousUsbEnabled;
        _usbPrinterApiBaseUrl = previousUsbBaseUrl;
        _usbCounterPrinterName = previousUsbCounterPrinterName;
        _usbKitchenPrinterName = previousUsbKitchenPrinterName;
        _orderAutoVoidAfterHours = previousOrderAutoVoidAfterHours;
        _orderAutoVoidWarningMinutes = previousOrderAutoVoidWarningMinutes;
        _usbPrinterApiBaseUrlController.text = previousUsbBaseUrl;
        _syncTableCountController();
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Could not save the POS setting. Try again.')),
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

  Future<void> _editGcashAccount() async {
    final nameController = TextEditingController(text: _gcashAccountName);
    final numberController = TextEditingController(text: _gcashAccountNumber);
    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('GCash account details'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameController,
              decoration: const InputDecoration(
                labelText: 'Account name',
                hintText: 'e.g. Juan Dela Cruz',
              ),
              textCapitalization: TextCapitalization.words,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: numberController,
              decoration: const InputDecoration(
                labelText: 'GCash number',
                hintText: '09XXXXXXXXX',
              ),
              keyboardType: TextInputType.phone,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, {
              'name': nameController.text,
              'number': numberController.text,
            }),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    nameController.dispose();
    numberController.dispose();
    if (result == null || !mounted) return;
    await _updateReceiptSettings(
      gcashAccountName: result['name'],
      gcashAccountNumber: result['number'],
    );
  }

  Future<void> _pickGcashQr() async {
    if (_gcashBusy) return;
    setState(() => _gcashBusy = true);
    try {
      final picker = ImagePicker();
      final file = await picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 512,
        maxHeight: 512,
        imageQuality: 70,
      );
      if (file == null || !mounted) return;
      final bytes = await file.readAsBytes();
      final encoded = base64Encode(bytes);
      if (encoded.length > 700000) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
                'QR image is too large. Please choose a smaller or cropped screenshot.'),
          ),
        );
        return;
      }
      await _updateReceiptSettings(gcashQrBase64: encoded);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not load QR image. Try again.'),
        ),
      );
    } finally {
      if (mounted) setState(() => _gcashBusy = false);
    }
  }

  Future<void> _removeGcashQr() async {
    await _updateReceiptSettings(gcashQrBase64: '');
  }

  Future<void> _loadPrinters() async {
    try {
      final saved = await BluetoothPrinterService.loadAllSavedPrinters();
      final results = await Future.wait(<Future<bool>>[
        for (final role in PrinterRole.values)
          saved[role] == null
              ? Future<bool>.value(false)
              : BluetoothPrinterService.isConnected(saved[role]!.address),
      ]);
      if (!mounted) return;
      setState(() {
        for (var i = 0; i < PrinterRole.values.length; i++) {
          final role = PrinterRole.values[i];
          _savedPrinters[role] = saved[role];
          _printerConnected[role] = results[i];
          _printerLoading[role] = false;
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        for (final role in PrinterRole.values) {
          _printerLoading[role] = false;
        }
      });
    }
  }

  Future<void> _openPrinterPicker(PrinterRole role) async {
    final otherRole =
        role == PrinterRole.counter ? PrinterRole.kitchen : PrinterRole.counter;
    final selected = await showBluetoothPrinterSheet(
      context,
      role: role,
      savedPrinter: _savedPrinters[role],
      otherSavedPrinter: _savedPrinters[otherRole],
    );
    if (selected == null || !mounted) return;
    final connected =
        await BluetoothPrinterService.isConnected(selected.address);
    if (!mounted) return;
    setState(() {
      _savedPrinters[role] = selected;
      _printerConnected[role] = connected;
      _printerLoading[role] = false;
    });
    if (connected) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(
                'Connected ${role.label.toLowerCase()} printer to ${selected.displayName}')),
      );
    }
  }

  Future<void> _disconnectPrinter(PrinterRole role) async {
    final printer = _savedPrinters[role];
    if (printer == null) return;
    setState(() => _printerLoading[role] = true);
    final disconnected =
        await BluetoothPrinterService.disconnect(printer.address);
    if (!mounted) return;
    setState(() {
      _printerConnected[role] =
          disconnected ? false : (_printerConnected[role] ?? false);
      _printerLoading[role] = false;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          disconnected
              ? '${role.label} printer disconnected'
              : 'Could not disconnect the ${role.label.toLowerCase()} printer',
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
            ? Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 880),
                  child: const SkeletonSettings(
                    showIntro: false,
                    toggleCounts: [1, 1, 2, 2, 2, 2],
                  ),
                ),
              )
            : Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 880),
                  child: ListView(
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
                        const SizedBox(height: 28),
                      ],
                      _buildSectionHeader('Notifications'),
                      _buildNotificationSettingsCard(),
                      if (_isAdmin) ...[
                        const SizedBox(height: 28),
                        _buildSectionHeader('SMS Alerts'),
                        _buildSmsSettingsCard(),
                        const SizedBox(height: 28),
                        _buildSectionHeader('Attendance'),
                        _buildAttendanceSettingsCard(),
                      ],
                      const SizedBox(height: 28),
                      _buildSectionHeader('POS & Payments'),
                      ..._buildPosSectionCards(),
                      const SizedBox(height: 28),
                      _buildSectionHeader('About'),
                      _buildAboutCard(),
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  Widget _buildEateryDetailsCard() {
    final details = _eateryDetails;
    return _settingsCard(
      Column(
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
                      onPressed: _editEateryAddress,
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
    return _settingsCard(
      ListTile(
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
    return _settingsCard(
      ListTile(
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

    return _settingsCard(
      Column(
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

  List<Widget> _buildPosSectionCards() {
    return [
      _buildPosDisplayCard(),
      const SizedBox(height: 12),
      _buildReceiptPrintingCard(),
      const SizedBox(height: 12),
      _buildOrderAutoVoidCard(),
      const SizedBox(height: 12),
      _buildKitchenPrintingCard(),
      const SizedBox(height: 12),
      _buildGcashPaymentCard(),
      const SizedBox(height: 12),
      _buildBluetoothPrintersCard(),
    ];
  }

  Widget _buildPosDisplayCard() {
    final scheme = Theme.of(context).colorScheme;
    return _settingsCard(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _cardHeader(
            Icons.dashboard_outlined,
            'POS display',
            subtitle: 'Default catalog view and table setup for staff',
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Default POS view',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  'Staff can still switch views in POS',
                  style:
                      TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: 10),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(
                      value: PosSettings.defaultGridView,
                      label: Text('Grid view'),
                      icon: Icon(Icons.grid_view_outlined, size: 18),
                    ),
                    ButtonSegment(
                      value: PosSettings.defaultListView,
                      label: Text('List view'),
                      icon: Icon(Icons.view_list_outlined, size: 18),
                    ),
                  ],
                  selected: {_defaultPosView},
                  onSelectionChanged: (selection) => _updateReceiptSettings(
                    defaultPosView: selection.first,
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          SwitchListTile(
            title: const Text('Enable table selection'),
            subtitle: const Text(
                'Staff must pick a table or Takeout before creating an order'),
            value: _tableSelectionEnabled,
            onChanged: (value) => _updateReceiptSettings(
              tableSelectionEnabled: value,
              tableCount: value ? _displayTableCount : _tableCount,
            ),
            secondary: const Icon(Icons.table_restaurant_outlined),
          ),
          if (_tableSelectionEnabled) ...[
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.format_list_numbered),
              title: const Text('Number of tables'),
              subtitle: const Text('Tables are numbered 1 to N'),
              trailing: SizedBox(
                width: 116,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 30,
                        height: 30,
                      ),
                      icon: const Icon(Icons.remove_circle_outline),
                      tooltip: 'Fewer tables',
                      onPressed: _displayTableCount <= 1
                          ? null
                          : () => _updateReceiptSettings(
                                tableCount: _displayTableCount - 1,
                              ),
                    ),
                    SizedBox(
                      width: 42,
                      child: TextField(
                        controller: _tableCountController,
                        keyboardType: TextInputType.number,
                        textAlign: TextAlign.center,
                        textInputAction: TextInputAction.done,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          LengthLimitingTextInputFormatter(3),
                        ],
                        decoration: const InputDecoration(
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(vertical: 6),
                          border: InputBorder.none,
                        ),
                        onChanged: _setTableCountFromInput,
                        onSubmitted: _setTableCountFromInput,
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 30,
                        height: 30,
                      ),
                      icon: const Icon(Icons.add_circle_outline),
                      tooltip: 'More tables',
                      onPressed: _displayTableCount >= PosSettings.maxTableCount
                          ? null
                          : () => _updateReceiptSettings(
                                tableCount: _displayTableCount + 1,
                              ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildReceiptPrintingCard() {
    return _settingsCard(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _cardHeader(
            Icons.print_outlined,
            'Receipt printing',
            subtitle: 'Customer receipts printed from the POS cart',
          ),
          const Divider(height: 1),
          SwitchListTile(
            title: const Text('Enable Receipt Printing'),
            subtitle: const Text(
                'Controls whether customer receipts can print from the POS'),
            value: _receiptPrintingEnabled,
            onChanged: (value) =>
                _updateReceiptSettings(receiptPrintingEnabled: value),
            secondary: const Icon(Icons.print_outlined),
          ),
          const Divider(height: 1),
          SwitchListTile(
            title: const Text('Auto-print customer receipts'),
            subtitle: const Text(
                'Print receipts automatically when orders are created or completed'),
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
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: DropdownButtonFormField<int>(
              initialValue: _receiptPaperWidthMm,
              decoration: const InputDecoration(
                labelText: 'Printer paper width',
                helperText:
                    'Choose the width of the roll loaded in the printer.',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: PosSettings.supportedReceiptPaperWidthsMm
                  .map(
                    (width) => DropdownMenuItem<int>(
                      value: width,
                      child: Text('$width mm'),
                    ),
                  )
                  .toList(),
              onChanged: _isAdmin
                  ? (width) {
                      if (width != null) {
                        _updateReceiptSettings(receiptPaperWidthMm: width);
                      }
                    }
                  : null,
            ),
          ),
          const Divider(height: 1),
          SwitchListTile(
            title: const Text('Enable USB printer backend'),
            subtitle: const Text(
                'Use the laptop-connected USB printers for counter receipts and kitchen tickets'),
            value: _usbReceiptPrintingEnabled,
            onChanged: (value) =>
                _updateReceiptSettings(usbReceiptPrintingEnabled: value),
            secondary: const Icon(Icons.usb_outlined),
          ),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: _usbPrinterApiBaseUrlController,
                  enabled: _isAdmin && _usbReceiptPrintingEnabled,
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(
                    labelText: 'Backend printer URL',
                    hintText: 'http://192.168.1.37:3000/api',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onSubmitted: (value) {
                    if (_isAdmin && value.trim().isNotEmpty) {
                      _updateReceiptSettings(usbPrinterApiBaseUrl: value);
                    }
                  },
                ),
                const SizedBox(height: 10),
                _buildUsbPrinterDropdown(
                  label: 'Counter printer',
                  value: _usbCounterPrinterName,
                  onChanged: (value) {
                    if (value != null) {
                      _setUsbPrinterAssignment(
                        PrinterRole.counter,
                        value,
                      );
                    }
                  },
                ),
                const SizedBox(height: 10),
                _buildUsbPrinterDropdown(
                  label: 'Kitchen printer',
                  value: _usbKitchenPrinterName,
                  onChanged: (value) {
                    if (value != null) {
                      _setUsbPrinterAssignment(
                        PrinterRole.kitchen,
                        value,
                      );
                    }
                  },
                ),
                if (_availableUsbPrinterNames.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      'Check the USB printers to load the available printer names.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    if (_isAdmin)
                      TextButton.icon(
                        onPressed: () => _updateReceiptSettings(
                          usbPrinterApiBaseUrl:
                              _usbPrinterApiBaseUrlController.text,
                        ),
                        icon: const Icon(Icons.save_outlined),
                        label: const Text('Save URL'),
                      ),
                    const SizedBox(width: 8),
                    TextButton.icon(
                      onPressed: _usbPrinterTesting ? null : _testUsbPrinter,
                      icon: const Icon(Icons.check_circle_outline),
                      label: Text(_usbPrinterTesting
                          ? 'Checking...'
                          : 'Check USB printers'),
                    ),
                  ],
                ),
                if (_usbPrinterStatusMessage != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      _usbPrinterStatusMessage!,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUsbPrinterDropdown({
    required String label,
    required String value,
    required ValueChanged<String?> onChanged,
  }) {
    final names = <String>{
      ..._availableUsbPrinterNames,
      value.trim(),
    }.where((name) => name.isNotEmpty).toList();
    return DropdownButtonFormField<String>(
      initialValue: names.contains(value) ? value : null,
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
        isDense: true,
      ),
      items: names
          .map(
            (name) => DropdownMenuItem<String>(
              value: name,
              child: Text(name, overflow: TextOverflow.ellipsis),
            ),
          )
          .toList(),
      onChanged: _isAdmin && _usbReceiptPrintingEnabled ? onChanged : null,
    );
  }

  Future<void> _testUsbPrinter() async {
    setState(() {
      _usbPrinterTesting = true;
      _usbPrinterStatusMessage = null;
    });
    final status = await ApiService.getPrinterStatus(
      baseUrl: _usbPrinterApiBaseUrlController.text.trim().isEmpty
          ? _usbPrinterApiBaseUrl
          : _usbPrinterApiBaseUrlController.text,
    );
    if (!mounted) return;
    final printers = (status['printers'] as List?)
            ?.whereType<Map>()
            .map((entry) => (entry['printer'] ?? '').toString().trim())
            .where((name) => name.isNotEmpty)
            .toSet()
            .toList() ??
        const <String>[];
    final printer = (status['printer'] ?? '').toString().trim();
    final names =
        (printers.isEmpty && printer.isNotEmpty ? <String>[printer] : printers)
            .toList();
    names.sort();
    final message = status['available'] == true
        ? names.isEmpty
            ? 'USB printer backend is ready.'
            : 'USB printer${names.length == 1 ? '' : 's'} ready: ${names.join(', ')}.'
        : (status['reason'] ?? 'USB printers are unavailable.').toString();
    setState(() {
      _usbPrinterTesting = false;
      _availableUsbPrinterNames = names;
      _usbPrinterStatusMessage = message;
    });
  }

  void _setUsbPrinterAssignment(PrinterRole role, String name) {
    final otherName = role == PrinterRole.counter
        ? _usbKitchenPrinterName
        : _usbCounterPrinterName;
    if (name.toLowerCase() == otherName.trim().toLowerCase()) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Choose a different USB printer for each role.'),
        ),
      );
      return;
    }
    if (role == PrinterRole.counter) {
      _updateReceiptSettings(usbCounterPrinterName: name);
    } else {
      _updateReceiptSettings(usbKitchenPrinterName: name);
    }
  }

  Widget _buildKitchenPrintingCard() {
    return _settingsCard(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _cardHeader(
            Icons.kitchen_outlined,
            'Kitchen tickets',
            subtitle: 'Send order tickets to the kitchen printer',
          ),
          const Divider(height: 1),
          SwitchListTile(
            title: const Text('Enable Kitchen Ticket Printing'),
            subtitle: const Text(
                'Allows staff to connect a kitchen printer and print order tickets'),
            value: _kitchenPrintingEnabled,
            onChanged: (value) =>
                _updateReceiptSettings(kitchenPrintingEnabled: value),
            secondary: const Icon(Icons.restaurant_menu_outlined),
          ),
          const Divider(height: 1),
          SwitchListTile(
            title: const Text('Auto-print kitchen tickets'),
            subtitle: const Text(
                'Print kitchen tickets automatically when new orders are created'),
            value: _autoPrintKitchenTicketEnabled,
            onChanged: (value) =>
                _updateReceiptSettings(autoPrintKitchenTicketEnabled: value),
            secondary: const Icon(Icons.kitchen_outlined),
          ),
        ],
      ),
    );
  }

  Widget _buildOrderAutoVoidCard() {
    const autoVoidHourOptions = <int>[
      1,
      2,
      3,
      4,
      6,
      8,
      12,
      18,
      24,
      36,
      48,
      72,
      168,
    ];
    const warningMinuteOptions = <int>[
      5,
      10,
      15,
      30,
      60,
      120,
      240,
      480,
      720,
      1440,
    ];
    final hours = <int>{...autoVoidHourOptions, _orderAutoVoidAfterHours}
        .toList()
      ..sort();
    final maxWarningMinutes = _orderAutoVoidAfterHours * 60;
    final warningMinutes = <int>{
      ...warningMinuteOptions.where((value) => value <= maxWarningMinutes),
      _orderAutoVoidWarningMinutes,
    }.toList()
      ..sort();

    return _settingsCard(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _cardHeader(
            Icons.timer_off_outlined,
            'Automatic order voiding',
            subtitle: 'Prevent old active orders from remaining incomplete',
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: DropdownButtonFormField<int>(
              initialValue: _orderAutoVoidAfterHours,
              decoration: const InputDecoration(
                labelText: 'Void active orders after',
                helperText:
                    'Each order is timed from creation and voids when due while SmartEat is open. Closed-app orders are voided when the app reopens.',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: hours
                  .map(
                    (value) => DropdownMenuItem<int>(
                      value: value,
                      child: Text('$value ${value == 1 ? 'hour' : 'hours'}'),
                    ),
                  )
                  .toList(),
              onChanged: _isAdmin
                  ? (value) {
                      if (value != null) {
                        final maxWarningMinutes = value * 60;
                        _updateReceiptSettings(
                          orderAutoVoidAfterHours: value,
                          orderAutoVoidWarningMinutes:
                              _orderAutoVoidWarningMinutes > maxWarningMinutes
                                  ? maxWarningMinutes
                                  : _orderAutoVoidWarningMinutes,
                        );
                      }
                    }
                  : null,
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: DropdownButtonFormField<int>(
              initialValue: _orderAutoVoidWarningMinutes,
              decoration: const InputDecoration(
                labelText: 'Warn before auto-void',
                helperText:
                    'Pulse the order row and show a countdown during this period.',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: warningMinutes
                  .map(
                    (value) => DropdownMenuItem<int>(
                      value: value,
                      child: Text(
                        value < 60
                            ? '$value minutes'
                            : '${value ~/ 60} ${value == 60 ? 'hour' : 'hours'}',
                      ),
                    ),
                  )
                  .toList(),
              onChanged: _isAdmin
                  ? (value) {
                      if (value != null) {
                        _updateReceiptSettings(
                          orderAutoVoidWarningMinutes: value,
                        );
                      }
                    }
                  : null,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGcashPaymentCard() {
    final scheme = Theme.of(context).colorScheme;
    return _settingsCard(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _cardHeader(
            Icons.account_balance_wallet_outlined,
            'GCash payment',
            subtitle: 'No-cost static QR shown at checkout',
          ),
          const Divider(height: 1),
          SwitchListTile(
            title: const Text('Enable GCash payment'),
            subtitle: const Text(
                'Show static GCash QR at checkout (customer enters amount; verify in GCash app)'),
            value: _gcashEnabled,
            onChanged: (value) => _updateReceiptSettings(gcashEnabled: value),
            secondary: const Icon(Icons.account_balance_wallet_outlined),
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.badge_outlined),
            title: const Text('GCash account'),
            subtitle: Text(
              (_gcashAccountName.isEmpty && _gcashAccountNumber.isEmpty)
                  ? 'Set account name and number'
                  : '${_gcashAccountName.isEmpty ? 'No name' : _gcashAccountName} \u2022 ${_gcashAccountNumber.isEmpty ? 'No number' : _gcashAccountNumber}',
            ),
            trailing: const Icon(Icons.edit_outlined),
            onTap: _editGcashAccount,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.qr_code_2_outlined),
            title: const Text('GCash QR image'),
            subtitle: Text(_gcashQrBase64.isEmpty
                ? 'Upload the static QR from your GCash app'
                : 'QR image saved (auto-compressed)'),
            trailing: _gcashBusy
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Wrap(
                    spacing: 4,
                    children: [
                      TextButton(
                        onPressed: _pickGcashQr,
                        child:
                            Text(_gcashQrBase64.isEmpty ? 'Upload' : 'Replace'),
                      ),
                      if (_gcashQrBase64.isNotEmpty)
                        TextButton(
                            onPressed: _removeGcashQr,
                            child: const Text('Remove')),
                    ],
                  ),
          ),
          if (_gcashQrBase64.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Builder(builder: (_) {
                  try {
                    final bytes = base64Decode(_gcashQrBase64);
                    return Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: scheme.outlineVariant),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: Image.memory(
                          bytes,
                          width: 140,
                          height: 140,
                          fit: BoxFit.contain,
                          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                        ),
                      ),
                    );
                  } catch (_) {
                    return const SizedBox.shrink();
                  }
                }),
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
                    'No-cost manual flow: static QR cannot pre-fill amount. Customer enters the total; verify payment in GCash before confirming the order.',
                    style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurface.withValues(alpha: 0.6)),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBluetoothPrintersCard() {
    final scheme = Theme.of(context).colorScheme;
    return _settingsCard(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _cardHeader(
            Icons.bluetooth,
            'Bluetooth printers',
            subtitle:
                'Optional Bluetooth printers when a USB role is not assigned',
          ),
          const Divider(height: 1),
          _buildPrinterSetupSection(
            PrinterRole.counter,
            description:
                'Bluetooth fallback for receipts when USB printing is disabled',
          ),
          const Divider(height: 1),
          _buildPrinterSetupSection(
            PrinterRole.kitchen,
            description:
                'Bluetooth fallback when no USB kitchen printer is assigned',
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
                    'Pair any Bluetooth fallback printer in Android settings, then connect it to its role here.',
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

  Widget _buildPrinterSetupSection(
    PrinterRole role, {
    required String description,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final saved = _savedPrinters[role];
    final connected = _printerConnected[role] == true;
    final loading = _printerLoading[role] == true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          leading: Icon(
            role == PrinterRole.kitchen
                ? Icons.restaurant_outlined
                : Icons.bluetooth,
          ),
          title: Text('${role.label} Bluetooth Printer'),
          subtitle: Text(
            saved == null
                ? description
                : '${saved.displayName}\n${saved.address}',
          ),
          isThreeLine: saved != null,
          trailing: loading
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: connected
                        ? AppTheme.sageSuccess.withValues(alpha: 0.12)
                        : scheme.surfaceContainerHighest.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: connected
                          ? AppTheme.sageSuccess.withValues(alpha: 0.35)
                          : scheme.outline.withValues(alpha: 0.3),
                    ),
                  ),
                  child: Text(
                    connected
                        ? 'Connected'
                        : (saved == null ? 'Not Connected' : 'Saved'),
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: connected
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
                  onPressed: loading ? null : () => _openPrinterPicker(role),
                  icon: const Icon(Icons.bluetooth_searching, size: 18),
                  label: Text(
                    'Search ${role.label} Printer',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              if (connected && saved != null) ...[
                const SizedBox(width: 8),
                TextButton(
                  onPressed: loading ? null : () => _disconnectPrinter(role),
                  child: const Text('Disconnect'),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAboutCard() {
    return _settingsCard(
      Column(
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

  Widget _settingsCard(Widget child) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      color: scheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.cardRadius),
        side: BorderSide(color: scheme.outline.withValues(alpha: 0.25)),
      ),
      child: child,
    );
  }

  Widget _cardHeader(IconData icon, String title, {String? subtitle}) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: AppTheme.sageAccent.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: AppTheme.sageAccent, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10, left: 4),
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
