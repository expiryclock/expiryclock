import 'dart:io';

import 'package:expiryclock/core/data/notification_settings_repository.dart';
import 'package:expiryclock/core/models/app_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';

/// 구버전 설정에 실제로 존재했던 필드만 제공하는 reader입니다.
class LegacySettingsReader implements BinaryReader {
  final List<dynamic> _values = [3, 1, 20, 2, 35, 3, false];
  int _index = 0;

  @override
  int readByte() => _values[_index++] as int;

  @override
  dynamic read([int? typeId]) => _values[_index++];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('구버전 설정은 기존 시간과 사용 여부를 유지하고 반복 알림을 끈다', () {
    final settings = NotificationSettingsAdapter().read(LegacySettingsReader());

    expect(settings.notificationHour, 20);
    expect(settings.notificationMinute, 35);
    expect(settings.isEnabled, isFalse);
    expect(settings.notifyExpiredItems, isFalse);
    expect(settings.expiredReminderIntervalDays, 1);
  });

  test('알림 시간 변경으로 만료 후 알림 주기가 초기화되지 않는다', () {
    final settings = NotificationSettings(
      notifyExpiredItems: true,
      expiredReminderIntervalDays: 7,
    ).copyWith(notificationHour: 11, notificationMinute: 25);

    expect(settings.notificationHour, 11);
    expect(settings.notificationMinute, 25);
    expect(settings.notifyExpiredItems, isTrue);
    expect(settings.expiredReminderIntervalDays, 7);
  });

  group('설정 저장', () {
    late Directory directory;
    late NotificationSettingsRepository repository;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp(
        'expiry-settings-test-',
      );
      Hive.init(directory.path);
      if (!Hive.isAdapterRegistered(1)) {
        Hive.registerAdapter(NotificationSettingsAdapter());
      }
      repository = NotificationSettingsRepository();
    });

    tearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });

    test('반복 알림 사용 여부와 주기는 저장소를 다시 열어도 유지된다', () async {
      await repository.updateSettings(
        notificationHour: 8,
        notificationMinute: 15,
        notifyExpiredItems: true,
        expiredReminderIntervalDays: 3,
      );
      await repository.close();

      final restored = await NotificationSettingsRepository().getSettings();
      expect(restored.notificationHour, 8);
      expect(restored.notificationMinute, 15);
      expect(restored.notifyExpiredItems, isTrue);
      expect(restored.expiredReminderIntervalDays, 3);
    });

    test('전체 알림을 꺼도 만료 후 알림 선택은 보존된다', () async {
      await repository.updateSettings(
        notifyExpiredItems: true,
        expiredReminderIntervalDays: 7,
      );
      await repository.updateSettings(isEnabled: false);

      final settings = await repository.getSettings();
      expect(settings.isEnabled, isFalse);
      expect(settings.notifyExpiredItems, isTrue);
      expect(settings.expiredReminderIntervalDays, 7);
    });
  });
}
