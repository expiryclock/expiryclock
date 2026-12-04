import 'package:expiryclock/core/models/app_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:expiryclock/core/data/notification_settings_repository.dart';
import 'package:expiryclock/core/data/item_repository.dart';
import 'package:expiryclock/screens/settings/services/notification_service.dart';

class NotificationSettingsScreen extends ConsumerStatefulWidget {
  const NotificationSettingsScreen({super.key});

  @override
  ConsumerState<NotificationSettingsScreen> createState() =>
      _NotificationSettingsScreenState();
}

class _NotificationSettingsScreenState
    extends ConsumerState<NotificationSettingsScreen> {
  final _repository = NotificationSettingsRepository();
  NotificationSettings? _settings;
  bool _isLoading = true;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    try {
      final settings = await _repository.getSettings();
      if (!mounted) return;
      setState(() {
        _settings = settings;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
      });
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('설정을 불러오는데 실패했습니다: $e')));
      }
    }
  }

  Future<void> _updateSettings(
    NotificationSettings newSettings, {
    bool showSnackBar = true,
  }) async {
    if (_isSaving || !mounted) return;
    final itemRepository = ref.read(itemRepositoryProvider);
    setState(() => _isSaving = true);
    var settingsSaved = false;
    try {
      await _repository.saveSettings(newSettings);
      settingsSaved = true;
      if (mounted) {
        setState(() => _settings = newSettings);
      }

      // 모든 아이템의 알림을 새로운 설정으로 재스케줄링
      await _rescheduleAllNotifications(newSettings, itemRepository);

      if (mounted && showSnackBar) {
        // 기존 SnackBar를 제거하고 새로 표시
        ScaffoldMessenger.of(context).clearSnackBars();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('설정이 저장되었습니다'),
            duration: Duration(seconds: 1),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).clearSnackBars();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              settingsSaved
                  ? '설정은 저장되었지만 알림 예약에 실패했습니다. 알림 권한을 확인하고 다시 시도해주세요.'
                  : '설정 저장에 실패했습니다: $e',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  /// 모든 아이템의 알림을 재스케줄링
  Future<void> _rescheduleAllNotifications(
    NotificationSettings settings,
    ItemRepository repository,
  ) async {
    await NotificationService.rescheduleAll(
      items: repository.getAll(),
      notificationHour: settings.notificationHour,
      notificationMinute: settings.notificationMinute,
      isEnabled: settings.isEnabled,
      notifyExpiredItems: settings.notifyExpiredItems,
      expiredReminderIntervalDays: settings.expiredReminderIntervalDays,
    );
  }

  Future<void> _selectTime() async {
    if (_settings == null || _isSaving) return;

    final TimeOfDay? picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: _settings!.notificationHour,
        minute: _settings!.notificationMinute,
      ),
      builder: (context, child) {
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: false),
          child: child!,
        );
      },
    );

    if (picked != null && mounted) {
      final newSettings = _settings!.copyWith(
        notificationHour: picked.hour,
        notificationMinute: picked.minute,
      );
      await _updateSettings(newSettings);
    }
  }

  String _intervalLabel(int days) => switch (days) {
    1 => '매일',
    7 => '매주',
    _ => '$days일마다',
  };

  Future<void> _selectExpiredReminderInterval() async {
    if (_settings == null || _isSaving) return;
    final selected = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('만료 후 알림 주기'),
        children: [
          for (final days in const [1, 3, 7])
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(days),
              child: Row(
                children: [
                  Expanded(child: Text(_intervalLabel(days))),
                  if (_settings!.expiredReminderIntervalDays == days)
                    const Icon(Icons.check),
                ],
              ),
            ),
        ],
      ),
    );
    if (selected == null || !mounted) return;
    await _updateSettings(
      _settings!.copyWith(expiredReminderIntervalDays: selected),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('알림'),
        backgroundColor: Colors.white,
        elevation: 1,
        shadowColor: Colors.grey.withValues(alpha: 0.5),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _settings == null
          ? const Center(child: Text('설정을 불러올 수 없습니다'))
          : ListView(
              children: [
                if (_isSaving) const LinearProgressIndicator(),
                _buildNotificationToggle(),
                const Divider(),
                _buildNotificationTimeSection(),
                const Divider(),
                _buildExpiredNotificationToggle(),
                _buildExpiredReminderIntervalSection(),
                const Divider(),
                _buildInfoSection(),
              ],
            ),
    );
  }

  /// 알림 활성화/비활성화 토글
  Widget _buildNotificationToggle() {
    return SwitchListTile(
      title: const Text('알림 사용'),
      subtitle: const Text('만료기한 알림을 받습니다'),
      value: _settings!.isEnabled,
      onChanged: _isSaving
          ? null
          : (value) => _updateSettings(_settings!.copyWith(isEnabled: value)),
    );
  }

  /// 알림 시간 설정 섹션
  Widget _buildNotificationTimeSection() {
    return ListTile(
      leading: const Icon(Icons.access_time),
      title: const Text('알림 시간'),
      subtitle: Text(_settings!.formattedTime),
      trailing: const Icon(Icons.chevron_right),
      enabled: _settings!.isEnabled && !_isSaving,
      onTap: _settings!.isEnabled && !_isSaving ? _selectTime : null,
    );
  }

  Widget _buildExpiredNotificationToggle() {
    return SwitchListTile(
      title: const Text('만료 후 알림'),
      subtitle: const Text('만료된 물품도 반복해서 알려드립니다'),
      value: _settings!.notifyExpiredItems,
      onChanged: _settings!.isEnabled && !_isSaving
          ? (value) =>
                _updateSettings(_settings!.copyWith(notifyExpiredItems: value))
          : null,
    );
  }

  Widget _buildExpiredReminderIntervalSection() {
    final enabled =
        _settings!.isEnabled && _settings!.notifyExpiredItems && !_isSaving;
    return ListTile(
      leading: const Icon(Icons.repeat),
      title: const Text('만료 후 알림 주기'),
      subtitle: Text(_intervalLabel(_settings!.expiredReminderIntervalDays)),
      trailing: const Icon(Icons.chevron_right),
      enabled: enabled,
      onTap: enabled ? _selectExpiredReminderInterval : null,
    );
  }

  /// 알림 설정 안내 섹션
  Widget _buildInfoSection() {
    return Padding(
      padding: const EdgeInsets.all(16.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '알림 설정 안내',
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Text(
            '• 만료 전 알림은 각 물품에 설정한 날짜에 받습니다.\n'
            '• 만료 후 알림을 켜면 만료 다음 날부터 선택한 주기로 받습니다. 이미 만료된 물품에도 적용됩니다.\n'
            '• 만료 전·후 알림은 모두 위에서 설정한 시간에 받습니다.\n'
            '• 물품을 삭제하거나 만료 후 알림을 끄면 반복 알림이 중단됩니다.\n'
            '• 예약된 알림을 모두 받으면 반복 알림이 중단됩니다. 앱을 다시 열면 예약이 갱신됩니다.',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Colors.grey[700],
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}
