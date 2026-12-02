import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:expiryclock/shared/ai/chatgpt/chatgpt_auth.dart';
import 'package:expiryclock/shared/ai/chatgpt/chatgpt_client.dart';

/// ChatGPT 계정과 사진 분석에 사용할 구독을 관리합니다.
class ChatGptConnectionTile extends StatelessWidget {
  const ChatGptConnectionTile({super.key});

  @override
  Widget build(BuildContext context) {
    final auth = ChatGptAuth.instance;
    return AnimatedBuilder(
      animation: auth,
      builder: (context, _) => ListTile(
        leading: const Icon(Icons.auto_awesome),
        title: const Text('ChatGPT 연결'),
        subtitle: Text(
          !Platform.isAndroid
              ? 'Android에서 먼저 사용할 수 있어요'
              : auth.isEnabled && !auth.isConnected
              ? '연결 확인 필요 · 다시 연결해주세요'
              : auth.isEnabled
              ? '사진 분석에 ChatGPT 구독 사용 중'
              : auth.isConnected
              ? '연결됨 · 사진 분석 사용 안 함'
              : 'API 키 없이 내 ChatGPT 구독으로 사진 분석',
        ),
        onTap: () => showDialog<void>(
          context: context,
          builder: (context) => ChatGptConnectionDialog(
            auth: auth,
            loadModels: ChatGptClient.instance.listModels,
            isAndroid: Platform.isAndroid,
          ),
        ),
      ),
    );
  }
}

class ChatGptConnectionDialog extends StatefulWidget {
  const ChatGptConnectionDialog({
    super.key,
    required this.auth,
    required this.loadModels,
    required this.isAndroid,
  });

  final ChatGptAuth auth;
  final Future<List<ChatGptModel>> Function() loadModels;
  final bool isAndroid;

  @override
  State<ChatGptConnectionDialog> createState() =>
      _ChatGptConnectionDialogState();
}

class _ChatGptConnectionDialogState extends State<ChatGptConnectionDialog> {
  bool _initializing = true;
  bool _working = false;
  bool _signingIn = false;
  bool _loadingModels = false;
  List<ChatGptModel> _models = [];
  String? _error;
  int _modelLoadId = 0;

  bool get _busy => _initializing || _working || _signingIn || _loadingModels;
  ChatGptAuth get _auth => widget.auth;

  @override
  void initState() {
    super.initState();
    _auth.addListener(_onAuthChanged);
    _initialize();
  }

  void _onAuthChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _initialize() async {
    try {
      await _auth.initialize();
      if (mounted) setState(() => _error = _auth.lastErrorMessage);
      if (mounted && widget.isAndroid && _auth.hasPlanPermission) {
        await _refreshModels();
      }
    } catch (error) {
      _showError(error, '연결 정보를 불러오지 못했어요. 잠시 후 다시 열어주세요.');
    } finally {
      if (mounted) setState(() => _initializing = false);
    }
  }

  void _showError(Object error, String fallback) {
    if (!mounted) return;
    setState(() {
      _error = switch (error) {
        ChatGptAuthException() => error.message,
        ChatGptException() => error.message,
        _ => fallback,
      };
    });
  }

  Future<void> _refreshModels() async {
    final requestId = ++_modelLoadId;
    setState(() {
      _loadingModels = true;
      _models = [];
      _error = null;
    });
    try {
      final models = await widget.loadModels();
      if (!mounted || requestId != _modelLoadId) return;
      setState(() => _models = models);
      if (models.isEmpty) {
        setState(() => _error = '사용 가능한 모델이 없어요. 계정의 구독과 사용 권한을 확인해주세요.');
      } else if (_auth.selectedModel == null) {
        await _auth.selectModel(models.first.id);
      }
    } catch (error) {
      if (mounted && requestId == _modelLoadId) {
        _showError(error, '모델 목록을 불러오지 못했어요. 다시 시도해주세요.');
      }
    } finally {
      if (mounted && requestId == _modelLoadId) {
        setState(() => _loadingModels = false);
      }
    }
  }

  Future<void> _signIn() async {
    setState(() {
      _signingIn = true;
      _error = null;
    });
    try {
      await _auth.signIn();
      if (!mounted) return;
      setState(() => _signingIn = false);
      await _refreshModels();
    } catch (error) {
      _showError(error, 'ChatGPT 연결을 완료하지 못했어요. 다시 시도해주세요.');
    } finally {
      if (mounted) setState(() => _signingIn = false);
    }
  }

  Future<void> _update(Future<void> Function() action) async {
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      await action();
      if (!_auth.isConnected && mounted) {
        setState(() => _models = []);
      }
    } catch (error) {
      _showError(error, '설정을 변경하지 못했어요. 다시 시도해주세요.');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _openUsage() async {
    try {
      final opened = await launchUrl(
        Uri.parse('https://chatgpt.com/settings/usage'),
        mode: LaunchMode.externalApplication,
      );
      if (!opened) throw StateError('browser unavailable');
    } catch (_) {
      if (mounted) {
        setState(() => _error = '사용량 화면을 열지 못했어요. ChatGPT 설정에서 확인해주세요.');
      }
    }
  }

  @override
  void dispose() {
    ++_modelLoadId;
    _auth.removeListener(_onAuthChanged);
    if (_signingIn) _auth.cancelSignIn();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final selectedModel =
        _models.any((model) => model.id == _auth.selectedModel)
        ? _auth.selectedModel
        : null;
    return AlertDialog(
      title: const Text('ChatGPT 연결'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '내 ChatGPT 구독으로 제품 사진을 분석해요. '
                '사진은 OpenAI로 전송되며, 기존 ChatGPT 사용 한도를 함께 사용합니다.',
              ),
              const SizedBox(height: 16),
              if (!widget.isAndroid)
                const Text('현재 시제품은 Android에서 연결할 수 있어요.')
              else if (_initializing)
                const Center(child: CircularProgressIndicator())
              else ...[
                if (_auth.isConnected) ...[
                  Text(_auth.email ?? 'ChatGPT 계정 연결됨'),
                  const SizedBox(height: 8),
                  if (!_auth.hasPlanPermission)
                    const Text('사진 분석을 사용하려면 ChatGPT 구독 사용 권한을 허용해주세요.')
                  else ...[
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('사진 분석에 ChatGPT 사용'),
                      subtitle: Text(
                        _auth.isEnabled
                            ? 'ChatGPT 구독 사용 중'
                            : '꺼져 있으면 등록된 API 키를 사용해요',
                      ),
                      value: _auth.isEnabled,
                      onChanged: _busy
                          ? null
                          : (value) => _update(() => _auth.setEnabled(value)),
                    ),
                    if (_loadingModels)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: LinearProgressIndicator(),
                      )
                    else if (_models.isNotEmpty)
                      DropdownButtonFormField<String>(
                        key: ValueKey(selectedModel),
                        initialValue: selectedModel,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: '사진 분석 모델',
                        ),
                        hint: const Text('모델을 선택해주세요'),
                        items: _models
                            .map(
                              (model) => DropdownMenuItem(
                                value: model.id,
                                child: Text(
                                  model.displayName,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            )
                            .toList(),
                        onChanged: _busy
                            ? null
                            : (value) {
                                if (value != null) {
                                  _update(() => _auth.selectModel(value));
                                }
                              },
                      ),
                    TextButton.icon(
                      onPressed: _busy ? null : _refreshModels,
                      icon: const Icon(Icons.refresh),
                      label: const Text('모델 새로고침'),
                    ),
                  ],
                  TextButton.icon(
                    onPressed: _openUsage,
                    icon: const Icon(Icons.open_in_new),
                    label: const Text('ChatGPT 사용량 관리'),
                  ),
                ],
                if (_signingIn) ...[
                  const LinearProgressIndicator(),
                  const SizedBox(height: 8),
                  const Text('브라우저에서 로그인한 다음 이 앱으로 돌아와주세요.'),
                  TextButton(
                    onPressed: _auth.cancelSignIn,
                    child: const Text('로그인 취소'),
                  ),
                ] else ...[
                  FilledButton(
                    onPressed: _busy ? null : _signIn,
                    child: Text(
                      _auth.isConnected
                          ? 'ChatGPT 다시 연결'
                          : 'Continue with ChatGPT',
                    ),
                  ),
                  if (_auth.isConnected)
                    TextButton(
                      onPressed: _busy ? null : () => _update(_auth.signOut),
                      child: const Text('연결 해제'),
                    ),
                ],
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('닫기'),
        ),
      ],
    );
  }
}
