import 'dart:async';

import 'package:expiryclock/core/data/item_repository.dart';
import 'package:expiryclock/core/data/notification_settings_repository.dart';
import 'package:expiryclock/core/models/app_settings.dart';
import 'package:expiryclock/core/models/expiry_item.dart';
import 'package:expiryclock/screens/settings/services/notification_service.dart';
import 'package:flutter/widgets.dart';

typedef NotificationScheduler =
    Future<void> Function(
      List<ExpiryItem> items,
      NotificationSettings settings,
    );

/// 물품 변경과 앱 복귀 때 저장된 최신 데이터로 예약 알림을 보충합니다.
class NotificationSyncService with WidgetsBindingObserver {
  NotificationSyncService({
    required ItemRepository itemRepository,
    NotificationSettingsRepository? settingsRepository,
    NotificationScheduler? schedule,
  }) : _items = itemRepository,
       _settings = settingsRepository ?? NotificationSettingsRepository(),
       _schedule = schedule ?? _rescheduleAll;

  final ItemRepository _items;
  final NotificationSettingsRepository _settings;
  final NotificationScheduler _schedule;
  Future<void> _pending = Future<void>.value();
  bool _started = false;

  Future<void> start() async {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    await _syncSafely();
  }

  /// 큐에 넣을 때가 아니라 실행할 때 데이터를 읽어 오래된 예약의 복원을 막습니다.
  Future<void> sync() {
    final operation = _pending.then((_) async {
      final settings = await _settings.getSettings();
      await _schedule(_items.getAll(), settings.copyWith());
    });
    // 한 번의 실패가 이후 변경 및 앱 복귀의 재시도까지 막지 않도록 합니다.
    _pending = operation.catchError((Object error, StackTrace stackTrace) {});
    return operation;
  }

  Future<void> _syncSafely() async {
    try {
      await sync();
    } catch (error) {
      debugPrint('알림 동기화 실패: $error');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_started && state == AppLifecycleState.resumed) {
      unawaited(_syncSafely());
    }
  }

  void dispose() {
    if (_started) {
      WidgetsBinding.instance.removeObserver(this);
      _started = false;
    }
  }

  static Future<void> _rescheduleAll(
    List<ExpiryItem> items,
    NotificationSettings settings,
  ) => NotificationService.rescheduleAll(
    items: items,
    notificationHour: settings.notificationHour,
    notificationMinute: settings.notificationMinute,
    isEnabled: settings.isEnabled,
    notifyExpiredItems: settings.notifyExpiredItems,
    expiredReminderIntervalDays: settings.expiredReminderIntervalDays,
  );
}
