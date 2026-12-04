import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'package:expiryclock/shared/services/app_update_service.dart';

class _TrackingClient extends MockClient {
  _TrackingClient(super.fn);

  bool closed = false;

  @override
  void close() {
    closed = true;
    super.close();
  }
}

const _installed = InstalledAppVersion(version: '1.0.0', buildNumber: 2);

Map<String, Object?> _release({String version = '1.0.1', int buildNumber = 3}) {
  return {
    'tag_name': 'v$version',
    'draft': false,
    'prerelease': false,
    'body': 'Source commit: example\nAndroid versionCode: $buildNumber\n',
    'html_url':
        'https://github.com/expiryclock/expiryclock/releases/tag/v$version',
    'assets': [
      <String, Object?>{
        'name': 'expiryclock-$version.apk',
        'state': 'uploaded',
        'size': 12000,
        'browser_download_url':
            'https://github.com/expiryclock/expiryclock/releases/download/v$version/expiryclock-$version.apk',
      },
    ],
  };
}

Map<String, Object?> _apk(Map<String, Object?> release) =>
    (release['assets']! as List).single as Map<String, Object?>;

http.Response _response(Object? body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

AppUpdateService _service(
  _TrackingClient client, {
  InstalledAppVersion installed = _installed,
  Duration requestTimeout = const Duration(seconds: 10),
}) => AppUpdateService(
  httpFactory: () => client,
  loadInstalledVersion: () async => installed,
  requestTimeout: requestTimeout,
);

Matcher _safeError([String? message]) => throwsA(
  isA<AppUpdateException>()
      .having(
        (error) => error.message,
        'safe message',
        isNot(contains('private')),
      )
      .having(
        (error) => error.message,
        'guidance',
        message == null ? isNotEmpty : contains(message),
      ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'default loader uses installed native package version and build number',
    () async {
      PackageInfo.setMockInitialValues(
        appName: '만료시계',
        packageName: 'com.expiryclock.appr',
        version: '2.7.4',
        buildNumber: '37',
        buildSignature: '',
      );
      final installed = await AppUpdateService().installedVersion();
      expect(installed.version, '2.7.4');
      expect(installed.buildNumber, 37);
    },
  );

  test(
    'public request has no credentials and returns trusted release links',
    () async {
      final body = _release()
        ..['html_url'] = 'https://attacker.invalid/private';
      final client = _TrackingClient((request) async {
        expect(request.method, 'GET');
        expect(
          request.url.toString(),
          'https://api.github.com/repos/expiryclock/expiryclock/releases/latest',
        );
        expect(request.headers['accept'], 'application/vnd.github+json');
        expect(request.headers['authorization'], isNull);
        expect(request.headers['cookie'], isNull);
        return _response(body);
      });
      final result = await _service(client).checkForUpdate();
      expect(result.installed, same(_installed));
      expect(result.updateAvailable, true);
      expect(result.latest!.version, '1.0.1');
      expect(result.latest!.buildNumber, 3);
      expect(
        result.latest!.apkUrl.toString(),
        'https://github.com/expiryclock/expiryclock/releases/download/v1.0.1/expiryclock-1.0.1.apk',
      );
      expect(
        result.latest!.releaseUrl.toString(),
        'https://github.com/expiryclock/expiryclock/releases/tag/v1.0.1',
      );
      expect(
        AppUpdateService.releasesUrl.toString(),
        'https://github.com/expiryclock/expiryclock/releases/latest',
      );
      expect(client.closed, true);
    },
  );

  test(
    'Android build numbers decide newer, same and older releases including same app version',
    () async {
      for (final entry in [(2, true), (3, false), (4, false)]) {
        final client = _TrackingClient((_) async => _response(_release()));
        final result = await _service(
          client,
          installed: InstalledAppVersion(
            version: '1.0.1',
            buildNumber: entry.$1,
          ),
        ).checkForUpdate();
        expect(result.updateAvailable, entry.$2);
        expect(client.closed, true);
      }
    },
  );

  test('404 means no published release and closes the client', () async {
    final client = _TrackingClient((_) async => http.Response('private', 404));
    final result = await _service(client).checkForUpdate();
    expect(result.latest, isNull);
    expect(result.updateAvailable, false);
    expect(client.closed, true);
  });

  test(
    'only stable published release tags and one valid Android code are accepted',
    () async {
      final variants = <Map<String, Object?>>[
        _release()..['draft'] = true,
        _release()..['prerelease'] = true,
        _release()..remove('draft'),
        _release()..['tag_name'] = '1.0.1',
        _release()..['tag_name'] = 'v01.0.1',
        _release()..['tag_name'] = 'v1.0.1-beta',
        _release()..['tag_name'] = 'v1.0.1\n',
        _release()..['body'] = null,
        _release()..['body'] = 'No Android metadata',
        _release()..['body'] = 'Android versionCode: 0\n',
        _release()..['body'] = 'Android versionCode: 03\n',
        _release()..['body'] = 'Android versionCode: 3.0\n',
        _release()..['body'] = 'Android versionCode: 2100000001\n',
        _release()
          ..['body'] = 'Android versionCode: 999999999999999999999999\n',
        _release()
          ..['body'] = 'Android versionCode: 3\nAndroid versionCode: 4\n',
      ];
      for (final body in variants) {
        final client = _TrackingClient((_) async => _response(body));
        await expectLater(_service(client).checkForUpdate(), _safeError('정보'));
        expect(client.closed, true);
      }
      final body = _release(buildNumber: 2100000000)
        ..['body'] =
            'Source commit: example\r\nAndroid versionCode: 2100000000\r\n';
      final client = _TrackingClient((_) async => _response(body));
      expect(
        (await _service(client).checkForUpdate()).latest!.buildNumber,
        2100000000,
      );
      expect(client.closed, true);
    },
  );

  test(
    'release must contain one uploaded positive-size universal APK',
    () async {
      final variants = <Map<String, Object?>>[
        _release()..['assets'] = [],
        _release()..['assets'] = null,
        _release()..['assets'] = ['private'],
      ];
      for (final change in <void Function(Map<String, Object?>)>[
        (asset) => asset['name'] = 'expiryclock-arm64-v8a.apk',
        (asset) => asset['state'] = 'new',
        (asset) => asset['size'] = 0,
        (asset) => asset['size'] = -1,
        (asset) => asset['size'] = 1.5,
        (asset) => asset['size'] = '12000',
        (asset) => asset['browser_download_url'] = null,
      ]) {
        final body = _release();
        change(_apk(body));
        variants.add(body);
      }
      final duplicate = _release();
      (duplicate['assets']! as List).add(
        Map<String, Object?>.from(_apk(duplicate)),
      );
      variants.add(duplicate);
      for (final body in variants) {
        final client = _TrackingClient((_) async => _response(body));
        await expectLater(_service(client).checkForUpdate(), _safeError());
        expect(client.closed, true);
      }
    },
  );

  test(
    'foreign, malformed and modified APK download links are rejected',
    () async {
      const expected =
          'https://github.com/expiryclock/expiryclock/releases/download/v1.0.1/expiryclock-1.0.1.apk';
      for (final url in [
        expected.replaceFirst('https:', 'http:'),
        expected.replaceFirst('github.com', 'github.com.attacker.invalid'),
        expected.replaceFirst('github.com', 'github.com@attacker.invalid'),
        expected.replaceFirst('/expiryclock/', '/attacker/'),
        expected.replaceFirst('v1.0.1/', 'v9.0.0/'),
        expected.replaceFirst('.apk', '.aab'),
        '$expected?redirect=private',
        '$expected#private',
        '$expected\n',
        'javascript:private',
        '/expiryclock/expiryclock/releases/download/private',
      ]) {
        final body = _release();
        _apk(body)['browser_download_url'] = url;
        final client = _TrackingClient((_) async => _response(body));
        await expectLater(_service(client).checkForUpdate(), _safeError());
        expect(client.closed, true);
      }
    },
  );

  test(
    'rate limits and server errors have safe Korean messages and close clients',
    () async {
      for (final status in [403, 429, 500, 302]) {
        final client = _TrackingClient(
          (_) async => http.Response('private backend details', status),
        );
        await expectLater(
          _service(client).checkForUpdate(),
          _safeError(status == 403 || status == 429 ? '제한' : '불러오지'),
        );
        expect(client.closed, true);
      }
    },
  );

  test(
    'malformed JSON and invalid UTF-8 are sanitized and close clients',
    () async {
      for (final response in [
        http.Response('{private', 200),
        _response([]),
        _response(null),
        http.Response.bytes([0xff], 200),
      ]) {
        final client = _TrackingClient((_) async => response);
        await expectLater(_service(client).checkForUpdate(), _safeError('정보'));
        expect(client.closed, true);
      }
    },
  );

  test('network failures are sanitized and close clients', () async {
    for (final error in [
      http.ClientException('private URL and diagnostic'),
      const SocketException('private socket detail'),
    ]) {
      final client = _TrackingClient((_) async => throw error);
      await expectLater(_service(client).checkForUpdate(), _safeError('네트워크'));
      expect(client.closed, true);
    }
  });

  test('timeout closes the active HTTP client', () async {
    final pending = Completer<http.Response>();
    final client = _TrackingClient((_) => pending.future);
    await expectLater(
      _service(
        client,
        requestTimeout: const Duration(milliseconds: 10),
      ).checkForUpdate(),
      _safeError('초과'),
    );
    expect(client.closed, true);
    pending.complete(_response(_release()));
  });

  test(
    'native version failures are safe and never start a network request',
    () async {
      var clientsCreated = 0;
      final service = AppUpdateService(
        loadInstalledVersion: () async =>
            throw StateError('private native detail'),
        httpFactory: () {
          clientsCreated++;
          return MockClient((_) async => _response(_release()));
        },
      );
      await expectLater(service.installedVersion(), _safeError('설치된 앱 버전'));
      await expectLater(service.checkForUpdate(), _safeError('설치된 앱 버전'));
      expect(clientsCreated, 0);
      PackageInfo.setMockInitialValues(
        appName: '만료시계',
        packageName: 'com.expiryclock.appr',
        version: '1.0.0',
        buildNumber: 'invalid',
        buildSignature: '',
      );
      await expectLater(
        AppUpdateService().installedVersion(),
        _safeError('설치된 앱 버전'),
      );
    },
  );
  test(
    'a stalled native version reply times out without creating an HTTP client',
    () async {
      final pending = Completer<InstalledAppVersion>();
      var clientsCreated = 0;
      final service = AppUpdateService(
        loadInstalledVersion: () => pending.future,
        requestTimeout: const Duration(milliseconds: 10),
        httpFactory: () {
          clientsCreated++;
          return MockClient((_) async => _response(_release()));
        },
      );
      await expectLater(service.checkForUpdate(), _safeError('설치된 앱 버전'));
      expect(clientsCreated, 0);
      pending.complete(_installed);
    },
  );
}
