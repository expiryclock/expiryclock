import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:expiryclock/shared/services/app_update_service.dart';

class AppUpdateTile extends StatefulWidget {
  const AppUpdateTile({super.key, this.service, this.isAndroid, this.openUrl});

  final AppUpdateService? service;
  final bool? isAndroid;
  final Future<bool> Function(Uri)? openUrl;

  @override
  State<AppUpdateTile> createState() => _AppUpdateTileState();
}

class _AppUpdateTileState extends State<AppUpdateTile> {
  late final AppUpdateService _service;
  InstalledAppVersion? _installed;
  bool _loadingInstalled = true;
  bool _checking = false;
  bool _showingUpdate = false;
  bool _openingDownload = false;
  String? _status;

  bool get _isAndroid =>
      widget.isAndroid ??
      (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);
  bool get _busy => _checking || _showingUpdate || _openingDownload;

  @override
  void initState() {
    super.initState();
    _service = widget.service ?? AppUpdateService();
    _loadInstalledVersion();
  }

  Future<void> _loadInstalledVersion() async {
    try {
      final installed = await _service.installedVersion();
      if (!mounted) return;
      setState(() => _installed ??= installed);
    } catch (_) {
      // 설치 정보 조회 실패는 업데이트 확인을 다시 시도할 수 있도록 표시합니다.
    } finally {
      if (mounted) setState(() => _loadingInstalled = false);
    }
  }

  Future<void> _checkForUpdate() async {
    if (!_isAndroid || _busy) return;
    setState(() {
      _checking = true;
      _status = null;
    });
    try {
      final result = await _service.checkForUpdate();
      if (!mounted) return;
      final latest = result.latest;
      setState(() {
        _installed = result.installed;
        _checking = false;
        _showingUpdate = result.updateAvailable;
        _status = latest == null
            ? '아직 다운로드할 릴리스가 없어요.'
            : result.updateAvailable
            ? '새 버전 ${latest.version}으로 업데이트할 수 있어요.'
            : '최신 버전을 사용하고 있어요.';
      });
      if (!result.updateAvailable || latest == null) return;
      final download = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          scrollable: true,
          title: const Text('새 버전이 있어요'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '현재 버전: ${_versionLabel(result.installed.version, result.installed.buildNumber)}',
              ),
              const SizedBox(height: 8),
              Text(
                '새 버전: ${_versionLabel(latest.version, latest.buildNumber)}',
              ),
              const SizedBox(height: 16),
              const Text('브라우저에서 APK 파일을 다운로드한 뒤 설치해 주세요.'),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('나중에'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('APK 다운로드'),
            ),
          ],
        ),
      );
      if (!mounted || download != true) return;
      await _openApk(latest.apkUrl);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _status = error is AppUpdateException
            ? error.message
            : '업데이트를 확인하지 못했어요. 잠시 후 다시 시도해 주세요.';
      });
    } finally {
      if (mounted) {
        setState(() {
          _checking = false;
          _showingUpdate = false;
        });
      }
    }
  }

  Future<void> _openApk(Uri url) async {
    setState(() {
      _showingUpdate = false;
      _openingDownload = true;
    });
    try {
      final opened = await (widget.openUrl ?? _launchExternal)(url);
      if (!mounted) return;
      setState(() {
        _status = opened
            ? '브라우저에서 APK 다운로드를 열었어요.'
            : '다운로드를 열지 못했어요. 잠시 후 다시 시도해 주세요.';
      });
    } catch (_) {
      if (mounted) {
        setState(() => _status = '다운로드를 열지 못했어요. 잠시 후 다시 시도해 주세요.');
      }
    } finally {
      if (mounted) setState(() => _openingDownload = false);
    }
  }

  Future<bool> _launchExternal(Uri url) =>
      launchUrl(url, mode: LaunchMode.externalApplication);

  String _versionLabel(String version, int buildNumber) =>
      '$version (빌드 $buildNumber)';

  @override
  Widget build(BuildContext context) {
    final installed = _installed;
    final versionText = installed != null
        ? '현재 버전 ${_versionLabel(installed.version, installed.buildNumber)}'
        : _loadingInstalled
        ? '현재 버전 확인 중…'
        : '현재 버전을 확인하지 못했어요.';
    return ListTile(
      leading: const Icon(Icons.system_update),
      title: const Text('업데이트 확인'),
      subtitle: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(versionText),
          if (!_isAndroid)
            const Text('APK 업데이트는 Android에서만 사용할 수 있어요.')
          else if (_checking)
            const Text('새 버전을 확인하고 있어요…')
          else if (_openingDownload)
            const Text('브라우저를 열고 있어요…')
          else if (_status != null)
            Text(_status!),
        ],
      ),
      trailing: _checking || _openingDownload
          ? const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : _isAndroid
          ? const Icon(Icons.chevron_right)
          : null,
      onTap: _isAndroid && !_busy ? _checkForUpdate : null,
    );
  }
}
