import 'dart:async';
import 'dart:io';

import 'package:expiryclock/core/data/item_repository.dart';
import 'package:expiryclock/core/data/notification_settings_repository.dart';
import 'package:expiryclock/core/models/app_settings.dart';
import 'package:expiryclock/core/models/expiry_item.dart';
import 'package:expiryclock/screens/settings/notification_settings_screen.dart';
import 'package:expiryclock/screens/settings/services/notification_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';

class EmptyItemRepository implements ItemRepository {
  @override
  final version = ValueNotifier<int>(0);

  @override
  List<ExpiryItem> getAll() => [];

  @override
  ExpiryItem? getById(String id) => null;

  @override
  Future<void> remove(String id) async {}

  @override
  Future<void> upsert(ExpiryItem item) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  const timezoneChannel = MethodChannel('flutter_timezone');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory directory;
  late NotificationSettingsRepository repository;
  late EmptyItemRepository itemRepository;
  Completer<void>? rescheduleStarted;
  var failScheduling = false;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('expiry-settings-ui-');
    Hive.init(directory.path);
    if (!Hive.isAdapterRegistered(1)) {
      Hive.registerAdapter(NotificationSettingsAdapter());
    }
    repository = NotificationSettingsRepository();
    await repository.saveSettings(NotificationSettings());
    itemRepository = EmptyItemRepository();
    failScheduling = false;
    rescheduleStarted = null;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    messenger.setMockMethodCallHandler(timezoneChannel, (call) async {
      expect(call.method, 'getLocalTimezone');
      return 'Asia/Seoul';
    });
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'initialize':
        case 'requestNotificationsPermission':
        case 'canScheduleExactNotifications':
        case 'areNotificationsEnabled':
          return true;
        case 'cancelAll':
          if (rescheduleStarted?.isCompleted == false) {
            rescheduleStarted!.complete();
          }
          if (failScheduling) {
            throw PlatformException(code: 'notification_permission_denied');
          }
          return null;
        case 'cancel':
        case 'zonedSchedule':
          return null;
        default:
          throw PlatformException(
            code: 'unexpected_method',
            message: call.method,
          );
      }
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(timezoneChannel, null);
    itemRepository.version.dispose();
    await directory.delete(recursive: true);
  });

  Future<void> pumpScreen(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [itemRepositoryProvider.overrideWithValue(itemRepository)],
        child: const MaterialApp(home: NotificationSettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> saveByTapping(WidgetTester tester, Finder finder) async {
    rescheduleStarted = Completer<void>();
    await tester.tap(finder);
    // Hive의 실제 파일 쓰기와 플랫폼 채널의 fake-async 마이크로태스크를
    // 번갈아 진행합니다. 특정 실행 시간 대신 예약 호출 완료를 기다립니다.
    for (var attempt = 0; attempt < 500; attempt++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
      if (rescheduleStarted!.isCompleted) break;
    }
    expect(rescheduleStarted!.isCompleted, isTrue);
    await tester.pumpAndSettle();
  }

  SwitchListTile switchTile(WidgetTester tester, String text) =>
      tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, text));

  ListTile intervalTile(WidgetTester tester) =>
      tester.widget<ListTile>(find.widgetWithText(ListTile, '만료 후 알림 주기'));

  void settingsTest(
    String description,
    Future<void> Function(WidgetTester tester) body,
  ) {
    testWidgets(description, (tester) async {
      NotificationService.resetForTesting();
      try {
        await body(tester);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        var closed = false;
        final closing = Hive.close().then((_) => closed = true);
        // Hive의 스트림 종료와 파일 닫기를 fake-async 영역 안에서 마칩니다.
        for (var attempt = 0; attempt < 500 && !closed; attempt++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(closed, isTrue);
        await closing;
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

  settingsTest('만료 후 알림을 켜고 주기를 바꾸면 저장되고 다시 열어도 유지된다', (tester) async {
    await pumpScreen(tester);
    expect(switchTile(tester, '만료 후 알림').value, isFalse);
    expect(intervalTile(tester).enabled, isFalse);

    await saveByTapping(tester, find.text('만료 후 알림'));
    expect(switchTile(tester, '만료 후 알림').value, isTrue);
    expect(intervalTile(tester).enabled, isTrue);

    await tester.tap(find.text('만료 후 알림 주기'));
    await tester.pumpAndSettle();
    expect(find.text('매일'), findsWidgets);
    expect(find.text('3일마다'), findsOneWidget);
    expect(find.text('매주'), findsOneWidget);
    await saveByTapping(tester, find.text('3일마다'));

    final saved = await repository.getSettings();
    expect(saved.notifyExpiredItems, isTrue);
    expect(saved.expiredReminderIntervalDays, 3);
    expect(find.text('3일마다'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await pumpScreen(tester);
    expect(switchTile(tester, '만료 후 알림').value, isTrue);
    expect(find.text('3일마다'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  settingsTest('전체 알림을 끄면 시간과 만료 후 알림 설정을 변경할 수 없다', (tester) async {
    await tester.runAsync(() async {
      await repository.updateSettings(
        notifyExpiredItems: true,
        expiredReminderIntervalDays: 7,
      );
    });
    await pumpScreen(tester);
    await saveByTapping(tester, find.text('알림 사용'));

    expect(switchTile(tester, '알림 사용').value, isFalse);
    expect(switchTile(tester, '만료 후 알림').onChanged, isNull);
    expect(intervalTile(tester).onTap, isNull);
    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, '알림 시간')).onTap,
      isNull,
    );
    final saved = await repository.getSettings();
    expect(saved.notifyExpiredItems, isTrue);
    expect(saved.expiredReminderIntervalDays, 7);

    await saveByTapping(tester, find.text('알림 사용'));
    expect(switchTile(tester, '만료 후 알림').onChanged, isNotNull);
    expect(intervalTile(tester).onTap, isNotNull);
    expect(find.text('매주'), findsOneWidget);
  });

  settingsTest('예약 실패 시 저장 성공으로 숨기지 않고 재시도 안내를 표시한다', (tester) async {
    await pumpScreen(tester);
    failScheduling = true;
    await saveByTapping(tester, find.text('만료 후 알림'));

    expect(
      find.text('설정은 저장되었지만 알림 예약에 실패했습니다. 알림 권한을 확인하고 다시 시도해주세요.'),
      findsOneWidget,
    );
    expect(find.text('설정이 저장되었습니다'), findsNothing);
    expect((await repository.getSettings()).notifyExpiredItems, isTrue);
    expect(switchTile(tester, '만료 후 알림').onChanged, isNotNull);
    expect(tester.takeException(), isNull);
  });
}
