import 'package:expiryclock/core/models/expiry_item.dart';
import 'package:flutter_test/flutter_test.dart';

ExpiryItem _itemExpiringAt(DateTime expiryDate) => ExpiryItem.fromDateTime(
  id: 'test-item',
  images: [],
  name: '테스트 아이템',
  category: '',
  expiryDate: expiryDate,
  registeredAt: DateTime(2026, 1, 1),
  notifyBeforeDays: 0,
  memo: null,
);

void main() {
  test('만료일이 오늘이면 저장된 시각이나 현재 시각에 관계없이 D-Day다', () {
    final midnight = _itemExpiringAt(DateTime(2026, 12, 4));
    final lateEvening = _itemExpiringAt(DateTime(2026, 12, 4, 23, 59));

    expect(midnight.dDayAt(DateTime(2026, 12, 4, 23, 59)), 0);
    expect(lateEvening.dDayAt(DateTime(2026, 12, 4)), 0);
  });

  test('어제 마지막 순간에 만료된 아이템도 오늘 자정부터 지난 항목이다', () {
    final item = _itemExpiringAt(DateTime(2026, 12, 3, 23, 59, 59));

    expect(item.dDayAt(DateTime(2026, 12, 4)), -1);
  });

  test('내일 만료되는 아이템은 오늘 늦은 밤에도 하루 남는다', () {
    final item = _itemExpiringAt(DateTime(2026, 12, 5));

    expect(item.dDayAt(DateTime(2026, 12, 4, 23, 59, 59)), 1);
  });

  test('같은 아이템이 만료일의 다음 날부터 지난 항목으로 바뀐다', () {
    final item = _itemExpiringAt(DateTime(2026, 12, 31, 16));

    expect(item.dDayAt(DateTime(2026, 12, 31, 23, 59, 59)), 0);
    expect(item.dDayAt(DateTime(2027, 1, 1)), -1);
  });

  test('월 경계와 윤년을 실제 달력 날짜 기준으로 계산한다', () {
    final leapDay = _itemExpiringAt(DateTime(2028, 2, 29, 23));

    expect(leapDay.dDayAt(DateTime(2028, 2, 28, 23)), 1);
    expect(leapDay.dDayAt(DateTime(2028, 3, 1)), -1);
    expect(
      _itemExpiringAt(DateTime(2027, 3, 1)).dDayAt(DateTime(2027, 2, 28)),
      1,
    );
  });
}
