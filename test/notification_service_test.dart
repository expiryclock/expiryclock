import 'dart:async';

import 'package:expiryclock/core/models/expiry_item.dart';
import 'package:expiryclock/screens/settings/services/notification_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/timezone.dart' as tz;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  const timezoneChannel = MethodChannel('flutter_timezone');
  var deviceTimezone = 'Asia/Seoul';
  final calls = <MethodCall>[];
  var exactAlarmsAllowed = true;
  var failNextSchedule = false;
  Completer<void>? scheduleBarrier;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() async {
    NotificationService.resetForTesting();
    deviceTimezone = 'Asia/Seoul';
    messenger.setMockMethodCallHandler(timezoneChannel, (call) async {
      expect(call.method, 'getLocalTimezone');
      return deviceTimezone;
    });
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    calls.clear();
    exactAlarmsAllowed = true;
    failNextSchedule = false;
    scheduleBarrier = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'initialize':
        case 'requestNotificationsPermission':
          return true;
        case 'cancel':
        case 'cancelAll':
          return null;
        case 'canScheduleExactNotifications':
          return exactAlarmsAllowed;
        case 'zonedSchedule':
          if (failNextSchedule) {
            failNextSchedule = false;
            throw PlatformException(code: 'schedule_failed');
          }
          await scheduleBarrier?.future;
          return null;
        default:
          throw PlatformException(
            code: 'unexpected_method',
            message: call.method,
          );
      }
    });
    await NotificationService.initialize();
    calls.clear();
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(timezoneChannel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  Map<dynamic, dynamic> scheduledArguments() {
    final scheduledCalls = calls.where(
      (call) => call.method == 'zonedSchedule',
    );
    expect(scheduledCalls, hasLength(1));
    return scheduledCalls.single.arguments as Map<dynamic, dynamic>;
  }

  void expectScheduledAt(DateTime expected) {
    final arguments = scheduledArguments();
    final scheduled = DateTime.parse(
      arguments['scheduledDateTimeISO8601'] as String,
    );
    expect(scheduled.toUtc(), expected.toUtc());
    expect(arguments['timeZoneName'], 'Asia/Seoul');
  }

  void expectCancelledWithoutScheduling(String name) {
    expect(calls.where((call) => call.method == 'zonedSchedule'), isEmpty);
    final cancellations = calls.where((call) => call.method == 'cancel');
    expect(cancellations, hasLength(1));
    expect((cancellations.single.arguments as Map)['id'], name.hashCode);
  }

  test('0일 전은 만료 당일 설정한 시간에 예약한다', () async {
    await NotificationService.schedule(
      0,
      DateTime(2100, 1, 2, 23, 59),
      '당일 알림',
      notificationHour: 18,
      notificationMinute: 25,
    );

    expectScheduledAt(DateTime(2100, 1, 2, 18, 25));
  });

  test('양수 알림 일수는 연도 경계를 넘어 만료일에서 차감한다', () async {
    await NotificationService.schedule(
      3,
      DateTime(2100, 1, 2),
      '3일 전 알림',
      notificationHour: 9,
      notificationMinute: 40,
    );

    expectScheduledAt(DateTime(2099, 12, 30, 9, 40));
  });

  test('음수 알림 일수는 기존 알림을 취소하고 예약하지 않는다', () async {
    const name = '잘못된 알림 일수';
    await NotificationService.schedule(-1, DateTime(2100, 1, 2), name);

    expectCancelledWithoutScheduling(name);
  });

  test('0일 전이어도 지난 만료일은 예약하지 않는다', () async {
    const name = '지난 당일 알림';
    await NotificationService.schedule(0, DateTime(2000, 1, 2), name);

    expectCancelledWithoutScheduling(name);
  });

  test('만료일이 미래여도 알림 시점이 지났으면 예약하지 않는다', () async {
    const name = '지난 사전 알림';
    final tomorrow = DateTime.now().add(const Duration(days: 1));
    await NotificationService.schedule(3, tomorrow, name);

    expectCancelledWithoutScheduling(name);
  });

  ExpiryItem expiredItem({DateTime? expiry}) => ExpiryItem.fromDateTime(
    id: 'expired-id',
    images: [],
    name: '만료된 우유',
    category: '',
    expiryDate: expiry ?? DateTime(2000, 1, 1),
    registeredAt: DateTime(2000, 1, 1),
    notifyBeforeDays: 0,
    memo: '',
  );

  Future<void> reschedule({bool enabled = true, bool expired = true}) =>
      NotificationService.rescheduleAll(
        items: [expiredItem()],
        notificationHour: 18,
        notificationMinute: 25,
        isEnabled: enabled,
        notifyExpiredItems: expired,
        expiredReminderIntervalDays: 3,
      );

  test('초기화할 때 기기 시간대를 적용한다', () async {
    NotificationService.resetForTesting();
    deviceTimezone = 'America/New_York';
    await NotificationService.initialize();
    expect(tz.local.name, 'America/New_York');
  });

  for (final invalidTimezone in [null, 'Unknown/Timezone']) {
    test('초기 시간대 조회 실패가 앱 초기화와 알림 끄기를 막지 않는다: $invalidTimezone', () async {
      NotificationService.resetForTesting();
      messenger.setMockMethodCallHandler(timezoneChannel, (call) async {
        if (invalidTimezone == null) {
          throw PlatformException(code: 'timezone_unavailable');
        }
        return invalidTimezone;
      });
      calls.clear();
      await NotificationService.initialize();
      expect(calls.any((call) => call.method == 'initialize'), isTrue);
      expect(calls.any((call) => call.method == 'cancelAll'), isFalse);
      await reschedule(enabled: false);
      expect(calls.last.method, 'cancelAll');
    });
  }

  test('기기 시간대가 바뀌면 사전 및 반복 알림을 새 현지 시각으로 재예약한다', () async {
    final item = expiredItem(expiry: DateTime(2100, 1, 2));
    Future<void> scheduleItem() => NotificationService.rescheduleAll(
      items: [item],
      notificationHour: 9,
      notificationMinute: 15,
      isEnabled: true,
      notifyExpiredItems: true,
    );

    await scheduleItem();
    var scheduled = calls.where((call) => call.method == 'zonedSchedule');
    expect(scheduled, hasLength(60));
    expect(
      scheduled.every(
        (call) => (call.arguments as Map)['timeZoneName'] == 'Asia/Seoul',
      ),
      isTrue,
    );

    deviceTimezone = 'America/New_York';
    calls.clear();
    await scheduleItem();
    expect(calls.first.method, 'cancelAll');
    scheduled = calls.where((call) => call.method == 'zonedSchedule');
    expect(scheduled, hasLength(60));
    for (final call in scheduled) {
      final arguments = call.arguments as Map;
      expect(arguments['timeZoneName'], 'America/New_York');
      final date = tz.TZDateTime.from(
        DateTime.parse(arguments['scheduledDateTimeISO8601'] as String),
        tz.getLocation('America/New_York'),
      );
      expect(date.hour, 9);
      expect(date.minute, 15);
    }
    final first = scheduled.first.arguments as Map;
    final date = tz.TZDateTime.from(
      DateTime.parse(first['scheduledDateTimeISO8601'] as String),
      tz.getLocation('America/New_York'),
    );
    expect(date.year, 2100);
    expect(date.month, 1);
    expect(date.day, 2);
    expect(first['title'], '만료기한 알림');
  });

  test('기기 시간대 조회 실패 시 기존 알림 예약을 취소하지 않는다', () async {
    messenger.setMockMethodCallHandler(timezoneChannel, (call) async {
      throw PlatformException(code: 'timezone_unavailable');
    });
    await expectLater(reschedule(), throwsA(isA<PlatformException>()));
    expect(calls, isEmpty);
    // 알림 끄기는 시간대를 조회하지 않아도 기존 예약을 취소할 수 있습니다.
    await reschedule(enabled: false);
    expect(calls.single.method, 'cancelAll');
  });

  test('만료 후 알림은 전체 취소 후 고유 ID와 선택한 시각 및 3일 주기로 예약한다', () async {
    await reschedule();
    final schedules = calls
        .where((call) => call.method == 'zonedSchedule')
        .toList();
    expect(calls.first.method, 'cancelAll');
    expect(schedules, hasLength(60));
    final arguments = schedules.map((call) => call.arguments as Map).toList();
    expect(arguments.map((args) => args['id']).toSet(), hasLength(60));
    expect(arguments.every((args) => args['title'] == '만료된 물품 알림'), isTrue);
    final dates = arguments
        .map(
          (args) => tz.TZDateTime.from(
            DateTime.parse(args['scheduledDateTimeISO8601'] as String),
            tz.getLocation('Asia/Seoul'),
          ),
        )
        .toList();
    expect(dates.first.hour, 18);
    expect(dates.first.minute, 25);
    expect(dates[1].difference(dates[0]).inDays, 3);
  });

  test('반복 또는 전체 알림을 끄면 기존 예약을 취소하고 다시 만들지 않는다', () async {
    await reschedule(expired: false);
    await reschedule(enabled: false);
    expect(calls.where((call) => call.method == 'cancelAll'), hasLength(2));
    expect(calls.where((call) => call.method == 'zonedSchedule'), isEmpty);
  });

  test('정확한 알람 권한이 없으면 허용된 예약 모드로 전환한다', () async {
    exactAlarmsAllowed = false;
    await reschedule();
    final schedule = calls.firstWhere((call) => call.method == 'zonedSchedule');
    final arguments = schedule.arguments as Map;
    expect(
      (arguments['platformSpecifics'] as Map)['scheduleMode'],
      'inexactAllowWhileIdle',
    );
  });

  test('예약 실패를 전달하고 다음 동기화는 정상 실행한다', () async {
    failNextSchedule = true;
    await expectLater(reschedule(), throwsA(isA<PlatformException>()));
    calls.clear();
    await reschedule();
    expect(
      calls.where((call) => call.method == 'zonedSchedule'),
      hasLength(60),
    );
  });

  test('알림 끄기가 앞선 예약 작업을 기다려 마지막 상태를 유지한다', () async {
    final barrier = Completer<void>();
    scheduleBarrier = barrier;
    final first = reschedule();
    // 플랫폼 호출까지 진행시킨 뒤 비활성화를 큐에 넣습니다.
    while (!calls.any((call) => call.method == 'zonedSchedule')) {
      await Future<void>.delayed(Duration.zero);
    }
    final second = reschedule(enabled: false);
    barrier.complete();
    await Future.wait([first, second]);
    expect(calls.last.method, 'cancelAll');
    expect(calls.where((call) => call.method == 'cancelAll'), hasLength(2));
  });
}
