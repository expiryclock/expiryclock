import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expiryclock/screens/settings/widgets/app_update_tile.dart';
import 'package:expiryclock/shared/services/app_update_service.dart';

const installed = InstalledAppVersion(version: '1.0.0', buildNumber: 2);
final newerRelease = AppRelease(
  version: '1.0.1',
  buildNumber: 3,
  apkUrl: Uri.parse(
    'https://github.com/expiryclock/expiryclock/releases/download/v1.0.1/expiryclock-1.0.1.apk',
  ),
  releaseUrl: Uri.parse(
    'https://github.com/expiryclock/expiryclock/releases/tag/v1.0.1',
  ),
);

class FakeAppUpdateService implements AppUpdateService {
  int installedCalls = 0;
  int checkCalls = 0;
  Future<InstalledAppVersion> Function()? loadInstalled;
  Future<AppUpdateResult> Function()? check;

  @override
  Future<InstalledAppVersion> installedVersion() {
    installedCalls++;
    return loadInstalled?.call() ?? Future.value(installed);
  }

  @override
  Future<AppUpdateResult> checkForUpdate() {
    checkCalls++;
    return check?.call() ??
        Future.value(
          AppUpdateResult(installed: installed, latest: newerRelease),
        );
  }
}

Future<void> pumpTile(
  WidgetTester tester,
  FakeAppUpdateService service, {
  bool isAndroid = true,
  Future<bool> Function(Uri)? openUrl,
  double textScale = 1,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: ListView(
          children: [
            AppUpdateTile(
              service: service,
              isAndroid: isAndroid,
              openUrl: openUrl,
            ),
          ],
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> checkUpdate(WidgetTester tester) async {
  await tester.tap(find.text('업데이트 확인'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('settings loads installed metadata without requesting releases', (
    tester,
  ) async {
    final service = FakeAppUpdateService();
    await pumpTile(tester, service);

    expect(find.text('현재 버전 1.0.0 (빌드 2)'), findsOneWidget);
    expect(service.installedCalls, 1);
    expect(service.checkCalls, 0);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets(
    'pending update check shows progress and prevents duplicate taps',
    (tester) async {
      final pending = Completer<AppUpdateResult>();
      final service = FakeAppUpdateService()..check = () => pending.future;
      await pumpTile(tester, service);
      final tap = tester.widget<ListTile>(find.byType(ListTile)).onTap!;

      tap();
      tap();
      await tester.pump();
      expect(service.checkCalls, 1);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('새 버전을 확인하고 있어요…'), findsOneWidget);
      expect(tester.widget<ListTile>(find.byType(ListTile)).onTap, isNull);
      tap();
      expect(service.checkCalls, 1);

      pending.complete(
        const AppUpdateResult(installed: installed, latest: null),
      );
      await tester.pumpAndSettle();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(tester.widget<ListTile>(find.byType(ListTile)).onTap, isNotNull);
    },
  );

  testWidgets(
    'available update opens only its APK after explicit download tap',
    (tester) async {
      final service = FakeAppUpdateService();
      final opened = <Uri>[];
      await pumpTile(
        tester,
        service,
        openUrl: (url) async {
          opened.add(url);
          return true;
        },
      );
      await checkUpdate(tester);

      expect(find.text('현재 버전: 1.0.0 (빌드 2)'), findsOneWidget);
      expect(find.text('새 버전: 1.0.1 (빌드 3)'), findsOneWidget);
      expect(find.text('APK 다운로드'), findsOneWidget);
      expect(opened, isEmpty);
      expect(tester.widget<ListTile>(find.byType(ListTile)).onTap, isNull);

      await tester.tap(find.text('APK 다운로드'));
      await tester.pumpAndSettle();
      expect(opened, [newerRelease.apkUrl]);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('브라우저에서 APK 다운로드를 열었어요.'), findsOneWidget);
    },
  );

  testWidgets('postponing an available update never opens a URL', (
    tester,
  ) async {
    var opens = 0;
    await pumpTile(
      tester,
      FakeAppUpdateService(),
      openUrl: (_) async {
        opens++;
        return true;
      },
    );
    await checkUpdate(tester);
    await tester.tap(find.text('나중에'));
    await tester.pumpAndSettle();

    expect(opens, 0);
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.widget<ListTile>(find.byType(ListTile)).onTap, isNotNull);
  });

  testWidgets('an installed current or newer build needs no APK download', (
    tester,
  ) async {
    final service = FakeAppUpdateService()
      ..check = () async => AppUpdateResult(
        installed: const InstalledAppVersion(version: '1.0.2', buildNumber: 4),
        latest: newerRelease,
      );
    await pumpTile(tester, service);
    await checkUpdate(tester);

    expect(find.text('최신 버전을 사용하고 있어요.'), findsOneWidget);
    expect(find.text('현재 버전 1.0.2 (빌드 4)'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('APK 다운로드'), findsNothing);
  });

  testWidgets('no published release gives a friendly empty status', (
    tester,
  ) async {
    final service = FakeAppUpdateService()
      ..check = () async =>
          const AppUpdateResult(installed: installed, latest: null);
    await pumpTile(tester, service);
    await checkUpdate(tester);

    expect(find.text('아직 다운로드할 릴리스가 없어요.'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('safe service errors are shown and checks can be retried', (
    tester,
  ) async {
    final service = FakeAppUpdateService()
      ..check = () async =>
          throw const AppUpdateException('인터넷 연결을 확인하고 다시 시도해 주세요.');
    await pumpTile(tester, service);
    await checkUpdate(tester);
    expect(find.text('인터넷 연결을 확인하고 다시 시도해 주세요.'), findsOneWidget);

    service.check = () async =>
        const AppUpdateResult(installed: installed, latest: null);
    await checkUpdate(tester);
    expect(service.checkCalls, 2);
    expect(find.text('인터넷 연결을 확인하고 다시 시도해 주세요.'), findsNothing);
    expect(find.text('아직 다운로드할 릴리스가 없어요.'), findsOneWidget);
  });

  testWidgets('unexpected errors never display raw exception details', (
    tester,
  ) async {
    final service = FakeAppUpdateService()
      ..check = () async => throw StateError('private_token_or_url');
    await pumpTile(tester, service);
    await checkUpdate(tester);

    expect(find.text('업데이트를 확인하지 못했어요. 잠시 후 다시 시도해 주세요.'), findsOneWidget);
    expect(find.textContaining('private_token'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('local metadata errors remain safe and allow checking again', (
    tester,
  ) async {
    final service = FakeAppUpdateService();
    service.loadInstalled = () async {
      throw StateError('private_platform_data');
    };
    service.check = () async =>
        const AppUpdateResult(installed: installed, latest: null);
    await pumpTile(tester, service);

    expect(find.text('현재 버전을 확인하지 못했어요.'), findsOneWidget);
    expect(find.textContaining('private_platform'), findsNothing);
    expect(service.checkCalls, 0);
    await checkUpdate(tester);
    expect(find.text('현재 버전 1.0.0 (빌드 2)'), findsOneWidget);
  });

  testWidgets(
    'installed metadata completing after disposal has no side effects',
    (tester) async {
      final pending = Completer<InstalledAppVersion>();
      final service = FakeAppUpdateService()
        ..loadInstalled = () => pending.future;
      await pumpTile(tester, service);
      await tester.pumpWidget(const SizedBox.shrink());

      pending.complete(installed);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(service.checkCalls, 0);
    },
  );

  for (final fails in [false, true]) {
    testWidgets('disposed check ignores a late ${fails ? 'error' : 'result'}', (
      tester,
    ) async {
      final pending = Completer<AppUpdateResult>();
      final service = FakeAppUpdateService()..check = () => pending.future;
      await pumpTile(tester, service);
      await tester.tap(find.text('업데이트 확인'));
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());

      if (fails) {
        pending.completeError(StateError('late_private_error'));
      } else {
        pending.complete(
          AppUpdateResult(installed: installed, latest: newerRelease),
        );
      }
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(AlertDialog), findsNothing);
    });
  }

  for (final throwsError in [false, true]) {
    testWidgets(
      'browser ${throwsError ? 'exception' : 'refusal'} is visible safely',
      (tester) async {
        await pumpTile(
          tester,
          FakeAppUpdateService(),
          openUrl: (_) async {
            if (throwsError) throw StateError('private_launcher_error');
            return false;
          },
        );
        await checkUpdate(tester);
        await tester.tap(find.text('APK 다운로드'));
        await tester.pumpAndSettle();

        expect(find.text('다운로드를 열지 못했어요. 잠시 후 다시 시도해 주세요.'), findsOneWidget);
        expect(find.textContaining('private_launcher'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'pending browser launch blocks duplicates and tolerates disposal',
    (tester) async {
      final pending = Completer<bool>();
      final service = FakeAppUpdateService();
      var opens = 0;
      await pumpTile(
        tester,
        service,
        openUrl: (_) {
          opens++;
          return pending.future;
        },
      );
      await checkUpdate(tester);
      await tester.tap(find.text('APK 다운로드'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('브라우저를 열고 있어요…'), findsOneWidget);
      expect(tester.widget<ListTile>(find.byType(ListTile)).onTap, isNull);
      expect(opens, 1);
      expect(service.checkCalls, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      pending.complete(false);
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'non-Android platforms explain support without querying releases',
    (tester) async {
      final service = FakeAppUpdateService();
      var opens = 0;
      await pumpTile(
        tester,
        service,
        isAndroid: false,
        openUrl: (_) async {
          opens++;
          return true;
        },
      );

      expect(find.text('현재 버전 1.0.0 (빌드 2)'), findsOneWidget);
      expect(find.text('APK 업데이트는 Android에서만 사용할 수 있어요.'), findsOneWidget);
      expect(tester.widget<ListTile>(find.byType(ListTile)).onTap, isNull);
      await tester.tap(find.text('업데이트 확인'));
      await tester.pump();
      expect(service.checkCalls, 0);
      expect(opens, 0);
      expect(find.text('APK 다운로드'), findsNothing);
    },
  );

  testWidgets('update dialog fits a narrow display with enlarged text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpTile(tester, FakeAppUpdateService(), textScale: 1.6);
    await checkUpdate(tester);

    expect(find.text('APK 다운로드'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('나중에'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
