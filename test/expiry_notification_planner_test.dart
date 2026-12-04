import 'package:expiryclock/core/models/expiry_item.dart';
import 'package:expiryclock/screens/settings/services/expiry_notification_planner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

void main() {
  late tz.Location seoul;
  setUpAll(() {
    tz_data.initializeTimeZones();
    seoul = tz.getLocation('Asia/Seoul');
  });

  ExpiryItem item(String id, DateTime expiry, {int daysBefore = 0}) =>
      ExpiryItem.fromDateTime(
        id: id,
        images: [],
        name: '물품 $id',
        category: '',
        expiryDate: expiry,
        registeredAt: DateTime(2026, 1, 1),
        notifyBeforeDays: daysBefore,
        memo: '',
      );

  List<PlannedExpiryNotification> plan(
    List<ExpiryItem> items, {
    tz.TZDateTime? now,
    int interval = 1,
    bool enabled = true,
    int limit = 60,
    int hour = 18,
    int minute = 25,
  }) => ExpiryNotificationPlanner.plan(
    items: items,
    now: now ?? tz.TZDateTime(seoul, 2026, 12, 4, 12),
    notificationHour: hour,
    notificationMinute: minute,
    notifyExpiredItems: enabled,
    expiredReminderIntervalDays: interval,
    limit: limit,
  );

  test('만료 당일 사전 알림과 다음 날 반복 알림을 분리한다', () {
    final notifications = plan([item('우유', DateTime(2026, 12, 4))]);
    expect(notifications[0].title, '만료기한 알림');
    expect(notifications[0].date, tz.TZDateTime(seoul, 2026, 12, 4, 18, 25));
    expect(notifications[0].body, contains('오늘'));
    expect(notifications[1].title, '만료된 물품 알림');
    expect(notifications[1].date, tz.TZDateTime(seoul, 2026, 12, 5, 18, 25));
  });

  test('미래 물품도 앱을 다시 열지 않아도 만료 후 알림을 예약한다', () {
    final notifications = plan([
      item('쿠폰', DateTime(2026, 12, 31), daysBefore: 3),
    ], interval: 7);
    expect(notifications[0].date, tz.TZDateTime(seoul, 2026, 12, 28, 18, 25));
    expect(notifications[1].date, tz.TZDateTime(seoul, 2027, 1, 1, 18, 25));
    expect(notifications[2].date, tz.TZDateTime(seoul, 2027, 1, 8, 18, 25));
  });

  test('이미 만료된 물품은 다음 주기부터 예약하고 지난 알림을 몰아서 보내지 않는다', () {
    final notifications = plan([
      item('과자', DateTime(2026, 11, 30)),
    ], interval: 3);
    expect(notifications[0].date, tz.TZDateTime(seoul, 2026, 12, 4, 18, 25));
    expect(notifications[1].date, tz.TZDateTime(seoul, 2026, 12, 7, 18, 25));

    final after = plan(
      [item('과자', DateTime(2026, 11, 30))],
      now: tz.TZDateTime(seoul, 2026, 12, 4, 18, 25),
      interval: 3,
    );
    expect(after[0].date, tz.TZDateTime(seoul, 2026, 12, 7, 18, 25));
  });

  test('앱 복귀로 보충해도 만료일 기준 3일 주기는 밀리지 않는다', () {
    final notifications = plan(
      [item('과자', DateTime(2026, 11, 30))],
      now: tz.TZDateTime(seoul, 2026, 12, 5, 12),
      interval: 3,
    );
    expect(notifications.first.date, tz.TZDateTime(seoul, 2026, 12, 7, 18, 25));
  });

  test('반복을 끄면 사전 알림만 유지하고 삭제된 물품은 제외한다', () {
    final notifications = plan([
      item('만료품', DateTime(2026, 12, 1)),
      item('미래품', DateTime(2026, 12, 6)),
    ], enabled: false);
    expect(notifications, hasLength(1));
    expect(notifications.single.body, contains('미래품'));
    expect(plan([]), isEmpty);
  });

  test('같은 시각 만료품을 묶고 예약 수와 ID를 한도 내로 유지한다', () {
    final notifications = plan([
      for (var i = 0; i < 100; i++) item('$i', DateTime(2026, 12, 1)),
    ]);
    expect(notifications, hasLength(60));
    expect(notifications.map((e) => e.id).toSet(), hasLength(60));
    expect(notifications.first.body, contains('외 97개'));
    expect(notifications.first.date, tz.TZDateTime(seoul, 2026, 12, 4, 18, 25));
    expect(notifications.last.date, tz.TZDateTime(seoul, 2027, 2, 1, 18, 25));
  });

  test('반복 예약이 먼 미래의 기존 사전 알림을 밀어내지 않는다', () {
    final notifications = plan([
      item('만료품', DateTime(2026, 12, 1)),
      item('미래품', DateTime(2027, 12, 1)),
    ]);
    expect(notifications, hasLength(60));
    expect(notifications.where((e) => e.title == '만료기한 알림'), hasLength(1));
    expect(notifications.last.body, contains('미래품'));
  });

  test('사전 알림이 많은 날도 묶어 만료 후 알림 공간을 확보한다', () {
    final notifications = plan([
      for (var i = 0; i < 100; i++) item('$i', DateTime(2026, 12, 5)),
    ]);
    expect(notifications.where((e) => e.title == '만료기한 알림'), hasLength(1));
    expect(notifications.where((e) => e.title == '만료된 물품 알림'), hasLength(59));
  });

  test('동명 물품의 다른 만료일을 각각 알림에 반영한다', () {
    final first = item('1', DateTime(2026, 12, 5))..name = '우유';
    final second = item('2', DateTime(2026, 12, 6))..name = '우유';
    final notifications = plan([first, second], enabled: false);
    expect(notifications, hasLength(2));
    expect(notifications[0].id, isNot(notifications[1].id));
    expect(notifications[0].date, isNot(notifications[1].date));
  });

  test('잘못 저장된 주기는 매일로 복구하고 음수 사전 일수와 독립적으로 반복한다', () {
    final notifications = plan([
      item('만료품', DateTime(2026, 12, 1), daysBefore: -1),
    ], interval: 0);
    expect(notifications[1].date.difference(notifications[0].date).inDays, 1);
  });

  test('서머타임에 없는 02:30은 그날만 보정하고 다음 날은 설정 시각을 유지한다', () {
    final newYork = tz.getLocation('America/New_York');
    final notifications = plan(
      [item('DST', DateTime(2026, 3, 6))],
      now: tz.TZDateTime(newYork, 2026, 3, 7),
      hour: 2,
      minute: 30,
      limit: 3,
    );
    expect(notifications[0].date, tz.TZDateTime(newYork, 2026, 3, 7, 2, 30));
    expect(notifications[1].date, tz.TZDateTime(newYork, 2026, 3, 8, 3, 30));
    expect(notifications[2].date, tz.TZDateTime(newYork, 2026, 3, 9, 2, 30));
  });

  test('첫 반복일이 서머타임 공백이어도 앱 복귀 후 설정 시각으로 보충한다', () {
    final newYork = tz.getLocation('America/New_York');
    for (final now in [
      tz.TZDateTime(newYork, 2026, 3, 8, 4),
      tz.TZDateTime(newYork, 2026, 3, 9, 1),
    ]) {
      final notifications = plan(
        [item('DST', DateTime(2026, 3, 7))],
        now: now,
        hour: 2,
        minute: 30,
        limit: 2,
      );
      expect(notifications[0].date, tz.TZDateTime(newYork, 2026, 3, 9, 2, 30));
      expect(notifications[1].date, tz.TZDateTime(newYork, 2026, 3, 10, 2, 30));
    }
  });

  test('윤년과 서머타임에도 설정한 현지 시각을 유지한다', () {
    final leap = plan(
      [item('윤년', DateTime(2028, 2, 28))],
      now: tz.TZDateTime(seoul, 2028, 2, 29, 12),
      interval: 3,
    );
    expect(leap[1].date, tz.TZDateTime(seoul, 2028, 3, 3, 18, 25));
    final newYork = tz.getLocation('America/New_York');
    final dst = plan([
      item('DST', DateTime(2026, 3, 6)),
    ], now: tz.TZDateTime(newYork, 2026, 3, 7, 12));
    expect(dst[0].date.hour, 18);
    expect(dst[1].date.hour, 18);
    expect(dst[1].date.difference(dst[0].date).inHours, 23);
  });
}
