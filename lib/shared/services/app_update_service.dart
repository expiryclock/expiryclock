import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

class InstalledAppVersion {
  const InstalledAppVersion({required this.version, required this.buildNumber});

  final String version;
  final int buildNumber;
}

class AppRelease {
  const AppRelease({
    required this.version,
    required this.buildNumber,
    required this.apkUrl,
    required this.releaseUrl,
  });

  final String version;
  final int buildNumber;
  final Uri apkUrl;
  final Uri releaseUrl;
}

class AppUpdateResult {
  const AppUpdateResult({required this.installed, required this.latest});

  final InstalledAppVersion installed;
  final AppRelease? latest;

  bool get updateAvailable =>
      latest != null && latest!.buildNumber > installed.buildNumber;
}

class AppUpdateException implements Exception {
  const AppUpdateException(this.message);

  final String message;
}

class AppUpdateService {
  AppUpdateService({
    http.Client Function()? httpFactory,
    Future<InstalledAppVersion> Function()? loadInstalledVersion,
    Duration requestTimeout = const Duration(seconds: 10),
  }) : _httpFactory = httpFactory ?? http.Client.new,
       _loadInstalledVersion = loadInstalledVersion ?? _readInstalledVersion,
       _requestTimeout = requestTimeout;

  static final Uri releasesUrl = Uri.parse(
    'https://github.com/expiryclock/expiryclock/releases/latest',
  );
  static final Uri _latestReleaseApi = Uri.parse(
    'https://api.github.com/repos/expiryclock/expiryclock/releases/latest',
  );
  static const _repositoryUrl = 'https://github.com/expiryclock/expiryclock';
  static const _invalidRelease = AppUpdateException(
    '업데이트 정보를 확인할 수 없어요. 잠시 후 다시 시도해주세요.',
  );
  static const _invalidInstalledVersion = AppUpdateException(
    '설치된 앱 버전을 확인하지 못했어요. 앱을 다시 실행해주세요.',
  );

  final http.Client Function() _httpFactory;
  final Future<InstalledAppVersion> Function() _loadInstalledVersion;
  final Duration _requestTimeout;

  static Future<InstalledAppVersion> _readInstalledVersion() async {
    // 배포 시 주입한 build-name/build-number가 반영된 실제 설치 정보를 읽습니다.
    final package = await PackageInfo.fromPlatform();
    final buildNumber = int.tryParse(package.buildNumber);
    if (buildNumber == null) throw _invalidInstalledVersion;
    return InstalledAppVersion(
      version: package.version,
      buildNumber: buildNumber,
    );
  }

  Future<InstalledAppVersion> installedVersion() async {
    try {
      final installed = await _loadInstalledVersion().timeout(_requestTimeout);
      if (installed.version.trim().isEmpty ||
          installed.buildNumber < 1 ||
          installed.buildNumber > 2100000000) {
        throw _invalidInstalledVersion;
      }
      return installed;
    } catch (_) {
      throw _invalidInstalledVersion;
    }
  }

  Future<AppUpdateResult> checkForUpdate() async {
    final installed = await installedVersion();
    http.Client? client;
    try {
      client = _httpFactory();
      final response = await client
          .get(
            _latestReleaseApi,
            headers: {
              'Accept': 'application/vnd.github+json',
              'User-Agent': 'ExpiryClock',
            },
          )
          .timeout(_requestTimeout);
      if (response.statusCode == 404) {
        return AppUpdateResult(installed: installed, latest: null);
      }
      if (response.statusCode == 403 || response.statusCode == 429) {
        throw const AppUpdateException('업데이트 확인 요청이 잠시 제한됐어요. 잠시 후 다시 시도해주세요.');
      }
      if (response.statusCode != 200) {
        throw const AppUpdateException('업데이트 정보를 불러오지 못했어요. 잠시 후 다시 시도해주세요.');
      }
      final data = jsonDecode(utf8.decode(response.bodyBytes));
      return AppUpdateResult(installed: installed, latest: _parseRelease(data));
    } on AppUpdateException {
      rethrow;
    } on TimeoutException {
      throw const AppUpdateException(
        '업데이트 확인 시간이 초과됐어요. 네트워크 연결을 확인하고 다시 시도해주세요.',
      );
    } on FormatException {
      throw _invalidRelease;
    } catch (_) {
      throw const AppUpdateException(
        '업데이트를 확인하지 못했어요. 네트워크 연결을 확인하고 다시 시도해주세요.',
      );
    } finally {
      client?.close();
    }
  }

  AppRelease _parseRelease(Object? data) {
    if (data is! Map<String, dynamic> ||
        data['draft'] != false ||
        data['prerelease'] != false) {
      throw _invalidRelease;
    }
    final tag = data['tag_name'];
    final body = data['body'];
    final assets = data['assets'];
    if (tag is! String || body is! String || assets is! List) {
      throw _invalidRelease;
    }
    final versionMatch = RegExp(
      r'^v(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$',
    ).firstMatch(tag);
    if (versionMatch?.group(0) != tag) throw _invalidRelease;
    final metadata = body
        .split(RegExp(r'\r?\n'))
        .where((line) => line.startsWith('Android versionCode:'))
        .toList();
    if (metadata.length != 1) throw _invalidRelease;
    final buildText = RegExp(
      r'^Android versionCode: ([1-9]\d*)$',
    ).firstMatch(metadata.single)?.group(1);
    final buildNumber = buildText == null ? null : int.tryParse(buildText);
    if (buildNumber == null || buildNumber > 2100000000) {
      throw _invalidRelease;
    }
    final version = tag.substring(1);
    final apkName = 'expiryclock-$version.apk';
    final matches = assets
        .whereType<Map<String, dynamic>>()
        .where((asset) => asset['name'] == apkName)
        .toList();
    if (matches.length != 1) throw _invalidRelease;
    final asset = matches.single;
    final size = asset['size'];
    final expectedApkUrl = '$_repositoryUrl/releases/download/$tag/$apkName';
    // API 응답의 링크를 그대로 열지 않고 공식 저장소의 고정 경로와 비교합니다.
    if (asset['state'] != 'uploaded' ||
        size is! int ||
        size <= 0 ||
        asset['browser_download_url'] != expectedApkUrl) {
      throw _invalidRelease;
    }
    return AppRelease(
      version: version,
      buildNumber: buildNumber,
      apkUrl: Uri.parse(expectedApkUrl),
      releaseUrl: Uri.parse('$_repositoryUrl/releases/tag/$tag'),
    );
  }
}
