import 'package:expiryclock/core/models/expiry_item.dart';
import 'package:timezone/timezone.dart' as tz;

class PlannedExpiryNotification {
  const PlannedExpiryNotification({
    required this.id,
    required this.date,
    required this.title,
    required this.body,
  });

  final int id;
  final tz.TZDateTime date;
  final String title;
  final String body;
}

/// 운영체제의 예약 한도를 넘지 않도록 가까운 알림부터 예약합니다.
/// 앱 시작/복귀 및 물품/설정 변경 시 예약을 보충합니다.
class ExpiryNotificationPlanner {
  static const maxPendingNotifications = 60;
  static const supportedIntervals = [1, 3, 7];

  static List<PlannedExpiryNotification> plan({
    required List<ExpiryItem> items,
    required tz.TZDateTime now,
    required int notificationHour,
    required int notificationMinute,
    required bool notifyExpiredItems,
    required int expiredReminderIntervalDays,
    int limit = maxPendingNotifications,
  }) {
    if (limit <= 0) return [];
    final interval = supportedIntervals.contains(expiredReminderIntervalDays)
        ? expiredReminderIntervalDays
        : 1;
    // DST로 존재하지 않는 시각이 보정되어도 다음 날짜에는 설정 시각으로 복귀합니다.
    tz.TZDateTime addDays(tz.TZDateTime date, int days) => tz.TZDateTime(
      date.location,
      date.year,
      date.month,
      date.day + days,
      notificationHour,
      notificationMinute,
    );
    final upcoming = <({ExpiryItem item, tz.TZDateTime date})>[];
    final expired = <({ExpiryItem item, tz.TZDateTime date})>[];

    for (final item in items) {
      final expiry = item.expiryDate;
      if (item.notifyBeforeDays >= 0) {
        final date = tz.TZDateTime(
          now.location,
          expiry.year,
          expiry.month,
          expiry.day - item.notifyBeforeDays,
          notificationHour,
          notificationMinute,
        );
        if (date.isAfter(now)) upcoming.add((item: item, date: date));
      }
      if (!notifyExpiredItems) continue;

      // 만료 당일은 기존 당일 알림의 영역이며, 다음 날부터 반복합니다.
      var next = tz.TZDateTime(
        now.location,
        expiry.year,
        expiry.month,
        expiry.day + 1,
        notificationHour,
        notificationMinute,
      );
      final elapsedDays = DateTime.utc(
        now.year,
        now.month,
        now.day,
      ).difference(DateTime.utc(next.year, next.month, next.day)).inDays;
      if (elapsedDays > 0) {
        next = addDays(next, (elapsedDays ~/ interval) * interval);
      }
      if (!next.isAfter(now)) next = addDays(next, interval);
      expired.add((item: item, date: next));
    }

    upcoming.sort((a, b) {
      final byDate = a.date.compareTo(b.date);
      return byDate != 0 ? byDate : a.item.id.compareTo(b.item.id);
    });
    final result = <PlannedExpiryNotification>[];
    var upcomingIndex = 0;
    // 반복 알림 때문에 먼 미래의 기존 사전 알림이 밀려나지 않게 보존합니다.
    // 같은 시각의 사전 알림도 한 건으로 묶고 반복 알림에 최소 한 자리를 남깁니다.
    final upcomingLimit = expired.isEmpty ? limit : limit - 1;
    while (upcomingIndex < upcoming.length && result.length < upcomingLimit) {
      final next = upcoming[upcomingIndex];
      final due = <ExpiryItem>[];
      while (upcomingIndex < upcoming.length &&
          upcoming[upcomingIndex].date == next.date) {
        due.add(upcoming[upcomingIndex++].item);
      }
      final item = due.first;
      result.add(
        PlannedExpiryNotification(
          id: 0,
          date: next.date,
          title: '만료기한 알림',
          body: due.length == 1
              ? (item.notifyBeforeDays == 0
                    ? '${item.name}의 만료기한이 오늘입니다'
                    : '${item.name}의 만료기한이 ${item.notifyBeforeDays}일 남았습니다')
              : '${_itemNames(due)}의 만료기한이 다가옵니다. 물품을 확인해주세요.',
        ),
      );
    }
    while (expired.isNotEmpty && result.length < limit) {
      tz.TZDateTime? nextExpired;
      for (final reminder in expired) {
        if (nextExpired == null || reminder.date.isBefore(nextExpired)) {
          nextExpired = reminder.date;
        }
      }
      // 같은 시각에 만료 알림이 여러 개면 묶어서 과도한 알림을 줄입니다.
      final due = <ExpiryItem>[];
      for (var i = 0; i < expired.length; i++) {
        final reminder = expired[i];
        if (reminder.date == nextExpired) {
          due.add(reminder.item);
          expired[i] = (
            item: reminder.item,
            date: addDays(reminder.date, interval),
          );
        }
      }
      due.sort((a, b) => a.id.compareTo(b.id));
      result.add(
        PlannedExpiryNotification(
          id: 0,
          date: nextExpired!,
          title: '만료된 물품 알림',
          body: '${_itemNames(due)}의 만료기한이 지났습니다. 물품을 확인해주세요.',
        ),
      );
    }
    result.sort((a, b) => a.date.compareTo(b.date));
    // 전체 재예약 전에 모두 취소하므로 이름/해시 충돌 없이 고유 ID를 부여합니다.
    return [
      for (var i = 0; i < result.length; i++)
        PlannedExpiryNotification(
          id: i + 1,
          date: result[i].date,
          title: result[i].title,
          body: result[i].body,
        ),
    ];
  }

  static String _itemNames(List<ExpiryItem> items) {
    final names = items.take(3).map((item) => item.name).join(', ');
    return items.length > 3 ? '$names 외 ${items.length - 3}개' : names;
  }
}
