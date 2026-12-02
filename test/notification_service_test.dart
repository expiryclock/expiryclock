import 'package:expiryclock/screens/settings/services/notification_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  final calls = <MethodCall>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    calls.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'initialize':
        case 'requestNotificationsPermission':
          return true;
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

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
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
}
