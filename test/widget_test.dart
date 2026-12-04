// This is a basic Flutter widget test.
//
// To perform an interaction with a widget in your test, use the WidgetTester
// utility in the flutter_test package. For example, you can send tap and scroll
// gestures. You can also use WidgetTester to find child widgets in the widget
// tree, read text, and verify that the values of widget properties are correct.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expiryclock/core/app/app.dart';

void main() {
  testWidgets('ExpiryClockApp smoke test', (WidgetTester tester) async {
    // 테스트용 빈 카메라 목록으로 앱 빌드
    await tester.pumpWidget(const ExpiryClockApp(cameras: []));

    // 앱이 정상적으로 빌드되는지 확인
    expect(find.byType(MaterialApp), findsOneWidget);
  });

  testWidgets('ExpiryClockApp has correct title', (WidgetTester tester) async {
    // 테스트용 빈 카메라 목록으로 앱 빌드
    await tester.pumpWidget(const ExpiryClockApp(cameras: []));

    // MaterialApp의 현재 앱 제목 확인
    final MaterialApp app = tester.widget(find.byType(MaterialApp));
    expect(app.title, 'Expiration Clock');
  });

  testWidgets('ExpiryClockApp shows fallback when no cameras are available', (
    WidgetTester tester,
  ) async {
    // 테스트용 빈 카메라 목록으로 앱 빌드
    await tester.pumpWidget(const ExpiryClockApp(cameras: []));

    // 카메라를 사용할 수 없을 때 사용자 안내가 표시되는지 확인
    expect(find.text('사용 가능한 카메라가 없습니다.'), findsOneWidget);
  });
}
