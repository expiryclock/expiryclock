import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expiryclock/screens/settings/widgets/chatgpt_connection_tile.dart';
import 'package:expiryclock/shared/ai/chatgpt/chatgpt_auth.dart';

class FakeChatGptAuth extends ChangeNotifier implements ChatGptAuth {
  @override
  bool isConnected = false;
  @override
  bool hasPlanPermission = false;
  @override
  bool isEnabled = false;
  @override
  String? email = 'test@example.com';
  @override
  String? selectedModel;
  @override
  String? lastErrorMessage;

  Completer<void>? pendingSignIn;
  int cancellations = 0;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> signIn() {
    pendingSignIn = Completer<void>();
    return pendingSignIn!.future;
  }

  @override
  void cancelSignIn() {
    cancellations++;
    final pending = pendingSignIn;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(StateError('cancelled'));
    }
  }

  @override
  Future<void> setEnabled(bool value) async {
    isEnabled = value;
    notifyListeners();
  }

  @override
  Future<void> selectModel(String value) async {
    selectedModel = value;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('other platforms explain Android availability without sign-in', (
    tester,
  ) async {
    final auth = FakeChatGptAuth();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatGptConnectionDialog(
            auth: auth,
            isAndroid: false,
            loadModels: () async => [],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('현재 시제품은 Android에서 연결할 수 있어요.'), findsOneWidget);
    expect(find.text('Continue with ChatGPT'), findsNothing);
  });

  testWidgets('identity-only account cannot enable plan or fetch models', (
    tester,
  ) async {
    final auth = FakeChatGptAuth()..isConnected = true;
    var modelLoads = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatGptConnectionDialog(
            auth: auth,
            isAndroid: true,
            loadModels: () async {
              modelLoads++;
              return [];
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(modelLoads, 0);
    expect(find.byType(SwitchListTile), findsNothing);
    expect(find.text('사진 분석을 사용하려면 ChatGPT 구독 사용 권한을 허용해주세요.'), findsOneWidget);
    expect(find.text('ChatGPT 다시 연결'), findsOneWidget);
  });

  testWidgets('model failures show safe message and can be retried', (
    tester,
  ) async {
    final auth = FakeChatGptAuth()
      ..isConnected = true
      ..hasPlanPermission = true;
    var modelLoads = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatGptConnectionDialog(
            auth: auth,
            isAndroid: true,
            loadModels: () async {
              modelLoads++;
              throw StateError('secret_token_should_not_be_shown');
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('모델 목록을 불러오지 못했어요. 다시 시도해주세요.'), findsOneWidget);
    expect(find.textContaining('secret_token'), findsNothing);
    await tester.tap(find.text('모델 새로고침'));
    await tester.pumpAndSettle();
    expect(modelLoads, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('closing dialog cancels its pending browser login', (
    tester,
  ) async {
    final auth = FakeChatGptAuth();
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => ChatGptConnectionDialog(
                  auth: auth,
                  isAndroid: true,
                  loadModels: () async => [],
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue with ChatGPT'));
    await tester.pump();
    expect(find.text('로그인 취소'), findsOneWidget);
    await tester.tap(find.text('닫기'));
    await tester.pumpAndSettle();
    expect(auth.cancellations, 1);
    expect(tester.takeException(), isNull);
  });
  testWidgets('reopened connection shows the saved sign-in failure', (
    tester,
  ) async {
    final auth = FakeChatGptAuth()
      ..lastErrorMessage = '이전 로그인 처리가 중단되었습니다. 다시 연결해주세요. (AUTH_INTERRUPTED)';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatGptConnectionDialog(
            auth: auth,
            isAndroid: true,
            loadModels: () async => [],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('AUTH_INTERRUPTED'), findsOneWidget);
    expect(find.text('Continue with ChatGPT'), findsOneWidget);
  });
}
