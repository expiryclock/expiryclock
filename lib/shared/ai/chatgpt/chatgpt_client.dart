import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:expiryclock/shared/ai/chatgpt/chatgpt_auth.dart';

class ChatGptException implements Exception {
  final String message;
  final bool isUsageLimit;
  const ChatGptException(this.message, {this.isUsageLimit = false});
  @override
  String toString() => message;
}

class ChatGptModel {
  final String id;
  final String displayName;
  const ChatGptModel({required this.id, required this.displayName});
}

/// ChatGPT 구독 권한으로 공개 Responses API를 호출합니다.
class ChatGptClient {
  static final instance = ChatGptClient();
  final ChatGptAuth _auth;
  final http.Client Function() _httpFactory;
  final Duration requestTimeout;

  ChatGptClient({
    ChatGptAuth? auth,
    http.Client Function()? httpFactory,
    this.requestTimeout = const Duration(minutes: 2),
  }) : _auth = auth ?? ChatGptAuth.instance,
       _httpFactory = httpFactory ?? http.Client.new;

  Future<T> _request<T>(Future<T> Function(http.Client client) action) async {
    final client = _httpFactory();
    try {
      return await action(client).timeout(requestTimeout);
    } on ChatGptException {
      rethrow;
    } on ChatGptAuthException {
      rethrow;
    } on TimeoutException {
      throw const ChatGptException('ChatGPT 응답 시간이 초과됐습니다. 잠시 후 다시 시도해주세요.');
    } on SocketException {
      throw const ChatGptException('인터넷 연결을 확인한 뒤 다시 시도해주세요.');
    } on http.ClientException {
      throw const ChatGptException('ChatGPT에 연결하지 못했습니다. 인터넷 연결을 확인해주세요.');
    } on FormatException {
      throw const ChatGptException('ChatGPT 응답을 읽지 못했습니다. 다시 시도해주세요.');
    } finally {
      client.close();
    }
  }

  Future<List<ChatGptModel>> listModels() async {
    final token = await _auth.accessToken();
    return _request((client) async {
      final response = await client.get(
        Uri.parse('https://api.openai.com/v1/models'),
        headers: {'Authorization': 'Bearer $token'},
      );
      if (response.statusCode != 200) {
        throw _apiError(response.statusCode, _tryJson(response.body));
      }
      final catalog = _tryJson(response.body)['models'];
      if (catalog is! List) {
        throw const ChatGptException('ChatGPT 모델 목록 형식이 올바르지 않습니다.');
      }
      final models = <ChatGptModel>[];
      final ids = <String>{};
      for (final entry in catalog) {
        if (entry is! Map || entry['visibility'] != 'list') continue;
        final id = entry['slug'];
        if (id is! String || id.isEmpty || !ids.add(id)) continue;
        final modalities = entry['input_modalities'];
        if (modalities is List && !modalities.contains('image')) continue;
        final name = entry['display_name'];
        models.add(
          ChatGptModel(
            id: id,
            displayName: name is String && name.isNotEmpty ? name : id,
          ),
        );
      }
      if (models.isEmpty) {
        throw const ChatGptException(
          '이 계정에서 사진 분석에 사용할 모델을 찾지 못했습니다. ChatGPT 계정과 구독 권한을 확인해주세요.',
        );
      }
      return models;
    });
  }

  Future<String> requestCompletionWithImage({
    required String prompt,
    required String imagePath,
  }) async {
    await _auth.initialize();
    if (!_auth.isEnabled) {
      throw const ChatGptException('설정에서 ChatGPT 사진 분석을 켜주세요.');
    }
    final model = _auth.selectedModel;
    if (model == null || model.isEmpty) {
      throw const ChatGptException('설정의 ChatGPT 연결에서 사진 분석 모델을 선택해주세요.');
    }
    final version = _auth.requestVersion;
    var cancelled = false;
    http.Client? pendingClient;
    void onAuthChanged() {
      if (!_auth.isEnabled || _auth.requestVersion != version) {
        cancelled = true;
        pendingClient?.close();
      }
    }

    void ensureCurrentSession() {
      if (cancelled || !_auth.isEnabled || _auth.requestVersion != version) {
        throw const ChatGptException('ChatGPT 연결 설정이 변경되어 사진 분석을 중단했습니다.');
      }
    }

    _auth.addListener(onAuthChanged);
    try {
      final bytes = await File(imagePath).readAsBytes();
      if (bytes.length > 20 * 1024 * 1024) {
        throw const ChatGptException('사진이 너무 큽니다. 20MB 이하 사진을 선택해주세요.');
      }
      final mime = _imageMime(bytes);
      final encoded = base64Encode(bytes);
      final token = await _auth.accessToken();
      ensureCurrentSession();
      return await _request((client) async {
        pendingClient = client;
        ensureCurrentSession();
        final request = http.Request(
          'POST',
          Uri.parse('https://api.openai.com/v1/responses'),
        );
        request.headers.addAll({
          'Authorization': 'Bearer $token',
          'Content-Type': 'application/json',
          'Accept': 'text/event-stream',
        });
        request.body = jsonEncode({
          'model': model,
          'store': false,
          'stream': true,
          'input': [
            {
              'role': 'user',
              'content': [
                {'type': 'input_text', 'text': prompt},
                {
                  'type': 'input_image',
                  'image_url': 'data:$mime;base64,$encoded',
                },
              ],
            },
          ],
        });
        final response = await client.send(request);
        if (response.statusCode != 200) {
          final body = await response.stream.bytesToString();
          throw _apiError(response.statusCode, _tryJson(body));
        }
        final result = await _readResponse(response.stream);
        ensureCurrentSession();
        return result;
      });
    } finally {
      _auth.removeListener(onAuthChanged);
    }
  }

  /// 완결 이벤트까지 기다립니다. 부분 텍스트를 성공 결과로 저장하지 않습니다.
  Future<String> _readResponse(Stream<List<int>> stream) async {
    final output = StringBuffer();
    final data = <String>[];
    var complete = false;
    String? completedText;
    void consumeEvent() {
      if (data.isEmpty) return;
      final raw = data.join('\n');
      data.clear();
      if (raw == '[DONE]') return;
      final event = jsonDecode(raw);
      if (event is! Map<String, dynamic>) {
        throw const FormatException('Invalid SSE payload');
      }
      switch (event['type']) {
        case 'response.output_text.delta':
          final delta = event['delta'];
          if (delta is String) output.write(delta);
        case 'response.failed':
          final response = event['response'];
          throw _apiError(
            0,
            response is Map<String, dynamic> ? response : event,
          );
        case 'error':
          throw _apiError(0, event);
        case 'response.incomplete':
          throw const ChatGptException('사진 분석이 끝나기 전에 중단됐습니다. 다시 시도해주세요.');
        case 'response.completed':
          final response = event['response'];
          if (response is Map &&
              response['status'] != null &&
              response['status'] != 'completed') {
            throw const ChatGptException('사진 분석을 완료하지 못했습니다.');
          }
          if (response is Map) completedText = _outputText(response['output']);
          complete = true;
      }
    }

    await for (final line
        in stream.transform(utf8.decoder).transform(const LineSplitter())) {
      if (line.isEmpty) {
        consumeEvent();
        if (complete) break;
      } else if (line.startsWith('data:')) {
        final value = line.substring(5);
        data.add(value.startsWith(' ') ? value.substring(1) : value);
      }
    }
    if (!complete) consumeEvent();
    if (!complete) {
      throw const ChatGptException('ChatGPT 연결이 끊어져 사진 분석을 완료하지 못했습니다.');
    }
    final result = (completedText ?? output.toString()).trim();
    if (result.isEmpty) {
      throw const ChatGptException('ChatGPT에서 사진 분석 결과를 받지 못했습니다.');
    }
    // 기존 파서는 잘못된 JSON을 빈 결과로 삼키므로 여기서 먼저 검증합니다.
    final fence = String.fromCharCode(96) * 3;
    final clean = result
        .replaceAll(RegExp(r'^\s*' + fence + r'(?:json)?\s*'), '')
        .replaceAll(RegExp(r'\s*' + fence + r'\s*$'), '')
        .trim();
    final parsed = jsonDecode(clean);
    if (parsed is! Map<String, dynamic> ||
        ![
          'item',
          'category',
          'expiryDate',
        ].every((key) => parsed[key] is String)) {
      throw const ChatGptException('사진 분석 결과 형식이 올바르지 않습니다. 다시 시도해주세요.');
    }
    return clean;
  }

  String? _outputText(dynamic items) {
    if (items is! List) return null;
    final text = StringBuffer();
    for (final item in items) {
      if (item is! Map ||
          item['type'] != 'message' ||
          item['content'] is! List) {
        continue;
      }
      for (final content in item['content'] as List) {
        if (content is Map &&
            content['type'] == 'output_text' &&
            content['text'] is String) {
          text.write(content['text']);
        }
      }
    }
    return text.isEmpty ? null : text.toString();
  }

  Map<String, dynamic> _tryJson(String value) {
    try {
      final decoded = jsonDecode(value);
      return decoded is Map<String, dynamic> ? decoded : {};
    } on FormatException {
      return {};
    }
  }

  ChatGptException _apiError(int status, Map<String, dynamic> body) {
    final error = body['error'];
    final code = error is Map ? error['code'] : body['code'];
    if (code == 'subscription_sharing_usage_limit_exceeded' || status == 429) {
      return const ChatGptException(
        'ChatGPT 사용 한도에 도달했습니다. ChatGPT 사용량 관리에서 한도를 확인해주세요.',
        isUsageLimit: true,
      );
    }
    if (code == 'subscription_sharing_user_not_eligible') {
      return const ChatGptException(
        '이 계정 또는 워크스페이스에서는 ChatGPT 구독 사용을 지원하지 않습니다.',
      );
    }
    if (status == 401 || code == 'subscription_sharing_invalid_user') {
      return const ChatGptException('ChatGPT 인증을 확인할 수 없습니다. 설정에서 다시 연결해주세요.');
    }
    if (status == 403) {
      return const ChatGptException(
        'ChatGPT 사용 권한이 없습니다. 계정과 구독 공유 권한을 확인해주세요.',
      );
    }
    if (status == 503 ||
        code == 'subscription_sharing_usage_unavailable' ||
        code == 'subscription_sharing_user_unavailable') {
      return const ChatGptException(
        'ChatGPT를 일시적으로 사용할 수 없습니다. 잠시 후 다시 시도해주세요.',
      );
    }
    if (code == 'subscription_sharing_unsupported_capability' ||
        status == 400) {
      return const ChatGptException(
        '선택한 모델에서 사진 분석 요청을 지원하지 않습니다. 설정에서 다른 모델을 선택해주세요.',
      );
    }
    return const ChatGptException('ChatGPT 사진 분석에 실패했습니다. 잠시 후 다시 시도해주세요.');
  }

  String _imageMime(List<int> bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xff &&
        bytes[1] == 0xd8 &&
        bytes[2] == 0xff) {
      return 'image/jpeg';
    }
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        ascii.decode(bytes.sublist(1, 4), allowInvalid: true) == 'PNG') {
      return 'image/png';
    }
    if (bytes.length >= 6 &&
        ascii.decode(bytes.sublist(0, 3), allowInvalid: true) == 'GIF') {
      return 'image/gif';
    }
    if (bytes.length >= 12 &&
        ascii.decode(bytes.sublist(0, 4), allowInvalid: true) == 'RIFF' &&
        ascii.decode(bytes.sublist(8, 12), allowInvalid: true) == 'WEBP') {
      return 'image/webp';
    }
    throw const ChatGptException('지원하지 않는 사진 형식입니다. JPEG 또는 PNG 사진을 선택해주세요.');
  }
}
