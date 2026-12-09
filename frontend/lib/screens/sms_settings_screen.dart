import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../services/auth_provider.dart';
import '../services/sms_settings_service.dart';
import '../theme.dart';
import '../utils/phone_utils.dart';
import '../widgets/sage_header_button.dart';
import '../widgets/skeleton_loaders.dart';
import '../widgets/smart_eat_header.dart';

class SmsSettingsScreen extends StatefulWidget {
  const SmsSettingsScreen({Key? key}) : super(key: key);

  @override
  State<SmsSettingsScreen> createState() => _SmsSettingsScreenState();
}

class _SmsSettingsScreenState extends State<SmsSettingsScreen> {
  bool _isLoading = true;
  bool _isSaving = false;
  bool _isTesting = false;

  String? _eateryId;
  String? _uid;
  String? _error;
  SmsSettings _settings = const SmsSettings();
  SmsAdminContact? _contact;
  List<SmsLogEntry> _logs = const [];

  @override
  void initState() {
    super.initState();
    final auth = context.read<AuthProvider>();
    auth.addListener(_onAuthChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    try {
      context.read<AuthProvider>().removeListener(_onAuthChanged);
    } catch (_) {}
    super.dispose();
  }

  void _onAuthChanged() {
    if (!mounted) return;
    _load();
  }

  Future<void> _load() async {
    final auth = context.read<AuthProvider>();
    var uid = auth.user?.uid;
    if (uid == null || uid.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 150));
      if (!mounted) return;
      uid = context.read<AuthProvider>().user?.uid;
    }
    if (uid == null || uid.isEmpty) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _error = 'You must be signed in to manage SMS alerts.';
      });
      return;
    }

    try {
      final profile = await auth.getCurrentUserProfile();
      final eateryId = (profile?['eateryId'] ?? '').toString().trim();
      if (eateryId.isEmpty) {
        if (!mounted) return;
        setState(() {
          _isLoading = false;
          _error = 'Your profile is not linked to an eatery.';
        });
        return;
      }

      final settings = await SmsSettingsService.loadSettings(eateryId);
      final contact = await SmsSettingsService.loadAdminContact(eateryId);

      List<SmsLogEntry> logs = const [];
      try {
        logs = await SmsSettingsService.loadRecentLogs(eateryId);
      } catch (_) {
        logs = const [];
      }

      if (!mounted) return;
      setState(() {
        _uid = uid;
        _eateryId = eateryId;
        _settings = settings;
        _contact = contact;
        _logs = logs;
        _error = null;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  void _update(SmsSettings next) {
    setState(() => _settings = next);
  }

  Future<void> _editRecipient() async {
    final initial = _settings.hasCustomPhone
        ? PhoneUtils.formatPhMobile(_settings.alertPhone)
        : '';
    final controller = TextEditingController(text: initial);
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('SMS recipient'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.phone,
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[0-9+\s-]')),
            LengthLimitingTextInputFormatter(20),
          ],
          decoration: const InputDecoration(
            labelText: 'Mobile number',
            hintText: '0917 123 4567',
            helperText: 'Leave blank to use the admin profile number.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('Use number'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value == null || !mounted) return;

    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      _update(_settings.copyWith(clearAlertPhone: true));
      return;
    }

    final normalized = PhoneUtils.normalizePhMobile(trimmed);
    if (normalized == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a valid PH mobile number.')),
      );
      return;
    }
    _update(_settings.copyWith(alertPhone: normalized));
  }

  Future<void> _save() async {
    final eateryId = _eateryId;
    final uid = _uid;
    if (eateryId == null || uid == null) return;

    if (!_settings.hasCustomPhone && !(_contact?.hasProfilePhone ?? false)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Set a custom recipient or add a mobile number to your admin profile.',
          ),
        ),
      );
      return;
    }

    setState(() => _isSaving = true);
    try {
      await SmsSettingsService.saveSettings(
        eateryId: eateryId,
        uid: uid,
        settings: _settings,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('SMS settings saved')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Failed to save: ${e.toString().replaceFirst('Exception: ', '')}',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _sendTest() async {
    setState(() => _isTesting = true);
    try {
      await SmsSettingsService.sendTestSms(_eateryId);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Test SMS sent')),
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Test failed: ${e.toString().replaceFirst('Exception: ', '')}',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _isTesting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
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
          titleText: 'SMS Alerts',
          actions: [
            const SageHeaderButton(),
            IconButton(
              tooltip: 'Reload SMS settings',
              onPressed: _isLoading ? null : _load,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: _isLoading
            ? const SkeletonSettings(
                showIntro: true, toggleCounts: const [1, 2, 4])
            : _error != null
                ? _buildError()
                : Stack(
                    children: [
                      ListView(
                        padding: const EdgeInsets.fromLTRB(
                          AppTheme.pagePadding,
                          8,
                          AppTheme.pagePadding,
                          32,
                        ),
                        children: [
                          _buildIntroCard(scheme),
                          const SizedBox(height: 20),
                          _buildSectionHeader('Recipient'),
                          _buildCard([
                            _buildRecipientTile(scheme),
                          ]),
                          const SizedBox(height: 20),
                          _buildSectionHeader('SMS Controls'),
                          _buildCard([
                            _buildToggle(
                              icon: Icons.sms_outlined,
                              title: 'Enable SMS Alerts',
                              subtitle:
                                  'Send text alerts to the selected recipient',
                              value: _settings.enabled,
                              onChanged: (value) =>
                                  _update(_settings.copyWith(enabled: value)),
                              color: AppTheme.sageAccent,
                            ),
                          ]),
                          const SizedBox(height: 20),
                          _buildSectionHeader('Alert Types'),
                          _buildCard(_buildAlertTiles(scheme)),
                          const SizedBox(height: 20),
                          _buildSectionHeader('Test Delivery'),
                          _buildCard([
                            _buildTestTile(scheme),
                          ]),
                          const SizedBox(height: 20),
                          _buildSectionHeader('Recent SMS Activity'),
                          _buildCard(_buildHistoryTiles(scheme)),
                          const SizedBox(height: 24),
                          _buildSaveButton(),
                        ],
                      ),
                      if (_isSaving)
                        const Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: LinearProgressIndicator(
                            minHeight: 2,
                            color: AppTheme.sageAccent,
                          ),
                        ),
                    ],
                  ),
      ),
    );
  }

  Widget _buildError() {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.sms_failed_outlined,
              size: 48,
              color: scheme.onSurface.withValues(alpha: 0.5),
            ),
            const SizedBox(height: 16),
            Text(
              _error ?? 'Something went wrong',
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.75)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildIntroCard(ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: AppTheme.sageGradient,
        borderRadius: BorderRadius.circular(AppTheme.cardRadius),
      ),
      child: Row(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: scheme.onPrimary.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(Icons.sms_outlined, color: scheme.onPrimary),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Alerts that reach you',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: scheme.onPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Choose a recipient and which events should trigger a text.',
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onPrimary.withValues(alpha: 0.8),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRecipientTile(ColorScheme scheme) {
    final custom = _settings.hasCustomPhone;
    final profilePhone = _contact?.profilePhone;
    final hasProfilePhone = _contact?.hasProfilePhone ?? false;
    final masked = custom
        ? PhoneUtils.maskPhMobile(_settings.alertPhone)
        : hasProfilePhone
            ? PhoneUtils.maskPhMobile(profilePhone)
            : 'Not set';
    final label = custom
        ? 'Custom recipient'
        : hasProfilePhone
            ? 'Admin profile number'
            : 'No recipient configured';

    return ListTile(
      leading: Icon(
        custom || hasProfilePhone
            ? Icons.phone_android
            : Icons.phone_disabled_outlined,
        color:
            custom || hasProfilePhone ? AppTheme.sageSuccess : AppTheme.warning,
      ),
      title: const Text('Alert recipient'),
      subtitle: Text('$masked  •  $label'),
      trailing: TextButton(
        onPressed: _editRecipient,
        child: const Text('Edit'),
      ),
    );
  }

  List<Widget> _buildAlertTiles(ColorScheme scheme) {
    final enabled = _settings.enabled;
    return [
      _buildToggle(
        icon: Icons.inventory_2_outlined,
        title: 'Low Stock Alerts',
        subtitle: 'Text when an item crosses its low stock level',
        value: _settings.lowStockEnabled,
        onChanged: enabled
            ? (value) => _update(_settings.copyWith(lowStockEnabled: value))
            : null,
        color: AppTheme.warning,
      ),
      _buildDivider(scheme),
      _buildToggle(
        icon: Icons.receipt_long_outlined,
        title: 'Bill Reminders',
        subtitle: 'Reminder for bills due soon (checked on app open)',
        value: _settings.billRemindersEnabled,
        onChanged: enabled
            ? (value) =>
                _update(_settings.copyWith(billRemindersEnabled: value))
            : null,
        color: AppTheme.sageBlue,
      ),
      _buildDivider(scheme),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Remind me before due date',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: Slider(
                    value: _settings.billReminderDays.toDouble(),
                    min: 1,
                    max: 14,
                    divisions: 13,
                    label: '${_settings.billReminderDays} days',
                    activeColor: AppTheme.sageAccent,
                    inactiveColor: scheme.outline.withValues(alpha: 0.4),
                    onChanged: enabled && _settings.billRemindersEnabled
                        ? (value) => _update(
                              _settings.copyWith(
                                billReminderDays: value.round(),
                              ),
                            )
                        : null,
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: AppTheme.sageAccent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '${_settings.billReminderDays} days',
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      color: AppTheme.sageAccent,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      _buildDivider(scheme),
      _buildToggle(
        icon: Icons.insights_outlined,
        title: 'Daily Sales Summary',
        subtitle: 'Sent once at 12:00 AM Manila for the previous day',
        value: _settings.dailySummaryEnabled,
        onChanged: enabled
            ? (value) => _update(_settings.copyWith(dailySummaryEnabled: value))
            : null,
        color: AppTheme.sageCyan,
      ),
    ];
  }

  Widget _buildTestTile(ColorScheme scheme) {
    return ListTile(
      leading: Icon(
        Icons.outgoing_mail,
        color: scheme.primary,
      ),
      title: const Text('Send Test SMS'),
      subtitle: const Text('Send a one-off message to verify delivery'),
      trailing: _isTesting
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(Icons.send_outlined, color: scheme.primary),
      onTap: _isTesting || !_settings.enabled ? null : _sendTest,
      enabled: _settings.enabled,
    );
  }

  List<Widget> _buildHistoryTiles(ColorScheme scheme) {
    if (_logs.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Icon(
                Icons.history,
                color: scheme.onSurface.withValues(alpha: 0.5),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'No SMS activity yet.',
                  style: TextStyle(
                    color: scheme.onSurface.withValues(alpha: 0.65),
                  ),
                ),
              ),
            ],
          ),
        ),
      ];
    }

    final tiles = <Widget>[];
    for (var i = 0; i < _logs.length; i++) {
      final log = _logs[i];
      final color = log.status == 'sent'
          ? AppTheme.sageSuccess
          : log.status == 'failed'
              ? AppTheme.error
              : AppTheme.warning;
      final title = log.type.replaceAll('_', ' ');
      final detail = log.status == 'failed' && (log.error?.isNotEmpty ?? false)
          ? log.error!
          : (log.messagePreview?.isNotEmpty ?? false)
              ? log.messagePreview!
              : 'Status: ${log.status}';
      tiles.add(
        ListTile(
          leading: Icon(
            log.status == 'sent'
                ? Icons.check_circle_outline
                : log.status == 'failed'
                    ? Icons.error_outline
                    : Icons.hourglass_empty,
            color: color,
          ),
          title: Text(title),
          subtitle: Text(
            [
              detail,
              if (log.recipient?.isNotEmpty ?? false) log.recipient!,
              if (log.createdAt != null) _formatTime(log.createdAt!),
            ].join('  •  '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      );
      if (i != _logs.length - 1) tiles.add(_buildDivider(scheme));
    }
    return tiles;
  }

  Widget _buildSaveButton() {
    return SizedBox(
      height: 48,
      child: FilledButton.icon(
        onPressed: _isSaving ? null : _save,
        icon: _isSaving
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              )
            : const Icon(Icons.save_outlined),
        label: Text(_isSaving ? 'Saving...' : 'Save Settings'),
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, left: 4),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w800,
          color: scheme.onSurface.withValues(alpha: 0.6),
          letterSpacing: 0.8,
        ),
      ),
    );
  }

  Widget _buildCard(List<Widget> children) {
    return Card(
      color: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.cardRadius),
      ),
      child: Column(children: children),
    );
  }

  Widget _buildDivider(ColorScheme scheme) {
    return Divider(
      height: 1,
      color: scheme.outline.withValues(alpha: 0.18),
    );
  }

  Widget _buildToggle({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool>? onChanged,
    required Color color,
  }) {
    return SwitchListTile(
      title: Text(title),
      subtitle: Text(subtitle),
      value: value,
      onChanged: onChanged,
      secondary: Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, color: color, size: 20),
      ),
    );
  }

  String _formatTime(DateTime time) {
    final local = time.toLocal();
    final month = local.month.toString().padLeft(2, '0');
    final day = local.day.toString().padLeft(2, '0');
    final hour = local.hour.toString().padLeft(2, '0');
    final minute = local.minute.toString().padLeft(2, '0');
    return '$month/$day $hour:$minute';
  }
}
