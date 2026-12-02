import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:expiryclock/shared/ai/chatgpt/chatgpt_auth.dart';
import 'package:expiryclock/shared/ai/chatgpt/chatgpt_client.dart';

class _Auth extends ChatGptAuth {
  bool enabled = true;
  String? model = 'image-model';
  void disable() {
    enabled = false;
    notifyListeners();
  }

  @override
  Future<void> initialize() async {}
  @override
  bool get isEnabled => enabled;
  @override
  String? get selectedModel => model;
  @override
  Future<String> accessToken() async => 'test-oauth-token';
}

void main() {
  late Directory directory;
  late String imagePath;
  late _Auth auth;
  const result = '{"item":"우유","category":"유제품","expiryDate":"2027.01.01"}';

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'expiryclock_chatgpt_test_',
    );
    imagePath = '${directory.path}/photo.jpg';
    await File(imagePath).writeAsBytes([0xff, 0xd8, 0xff, 0xd9]);
    auth = _Auth();
  });
  tearDown(() async {
    await directory.delete(recursive: true);
    auth.dispose();
  });

  String event(Map<String, Object?> data) => 'data: ${jsonEncode(data)}\n\n';
  Future<String> analyze(ChatGptClient client) => client
      .requestCompletionWithImage(prompt: '제품을 분석해주세요.', imagePath: imagePath);
  ChatGptClient withStream(
    String body, {
    void Function(http.BaseRequest)? inspect,
  }) => ChatGptClient(
    auth: auth,
    httpFactory: () => MockClient.streaming((request, _) async {
      inspect?.call(request);
      // UTF-8 한글 및 이벤트가 임의의 네트워크 청크로 분리되는 경우.
      final chunks = utf8.encode(body).map((byte) => [byte]);
      return http.StreamedResponse(Stream.fromIterable(chunks), 200);
    }),
  );

  test(
    'uses OAuth Responses contract and waits for completed image result',
    () async {
      var sawRequest = false;
      final body =
          event({'type': 'response.output_text.delta', 'delta': result}) +
          event({
            'type': 'response.completed',
            'response': {'status': 'completed'},
          });
      final client = withStream(
        body,
        inspect: (request) {
          sawRequest = true;
          expect(request.url.toString(), 'https://api.openai.com/v1/responses');
          expect(request.headers['Authorization'], 'Bearer test-oauth-token');
          final payload = jsonDecode((request as http.Request).body);
          expect(payload['model'], 'image-model');
          expect(payload['store'], false);
          expect(payload['stream'], true);
          expect(payload.containsKey('max_tokens'), false);
          expect(payload.containsKey('temperature'), false);
          final content = payload['input'][0]['content'];
          expect(content[0]['type'], 'input_text');
          expect(content[1]['type'], 'input_image');
          expect(
            content[1]['image_url'],
            startsWith('data:image/jpeg;base64,'),
          );
        },
      );
      expect(await analyze(client), result);
      expect(sawRequest, true);
    },
  );

  test(
    'partial valid JSON without response.completed is not accepted',
    () async {
      final client = withStream(
        event({'type': 'response.output_text.delta', 'delta': result}),
      );
      await expectLater(analyze(client), throwsA(isA<ChatGptException>()));
    },
  );

  test('usage limit after text arrives prevents successful analysis', () async {
    final client = withStream(
      event({'type': 'response.output_text.delta', 'delta': result}) +
          event({
            'type': 'response.failed',
            'response': {
              'error': {
                'code': 'subscription_sharing_usage_limit_exceeded',
                'message': 'sensitive diagnostic must not appear',
              },
            },
          }),
    );
    await expectLater(
      analyze(client),
      throwsA(
        isA<ChatGptException>()
            .having((e) => e.isUsageLimit, 'usage limit', true)
            .having(
              (e) => e.message,
              'safe message',
              isNot(contains('sensitive')),
            ),
      ),
    );
  });

  test('completed response output works without delta events', () async {
    final client = withStream(
      event({
        'type': 'response.completed',
        'response': {
          'status': 'completed',
          'output': [
            {
              'type': 'message',
              'content': [
                {'type': 'output_text', 'text': result},
              ],
            },
          ],
        },
      }),
    );
    expect(await analyze(client), result);
  });

  test('incomplete and malformed results cannot update an item', () async {
    for (final body in [
      event({'type': 'response.incomplete'}),
      event({'type': 'response.output_text.delta', 'delta': '{"item":7}'}) +
          event({'type': 'response.completed'}),
    ]) {
      await expectLater(
        analyze(withStream(body)),
        throwsA(isA<ChatGptException>()),
      );
    }
  });

  test(
    'model discovery filters hidden/text models and keeps server ordering',
    () async {
      final client = ChatGptClient(
        auth: auth,
        httpFactory: () => MockClient((request) async {
          expect(request.headers['Authorization'], 'Bearer test-oauth-token');
          return http.Response(
            jsonEncode({
              'models': [
                {'slug': 'hidden', 'visibility': 'hide'},
                {
                  'slug': 'text',
                  'visibility': 'list',
                  'input_modalities': ['text'],
                },
                {
                  'slug': 'vision',
                  'visibility': 'list',
                  'display_name': 'Vision',
                  'input_modalities': ['text', 'image'],
                },
                {'slug': 'second', 'visibility': 'list'},
              ],
            }),
            200,
          );
        }),
      );
      expect((await client.listModels()).map((m) => m.id), [
        'vision',
        'second',
      ]);
    },
  );

  test('admission detail body is sanitized and not retried', () async {
    var calls = 0;
    final client = ChatGptClient(
      auth: auth,
      httpFactory: () => MockClient((_) async {
        calls++;
        return http.Response('{"detail":"private backend diagnostic"}', 403);
      }),
    );
    await expectLater(
      client.listModels(),
      throwsA(
        isA<ChatGptException>().having(
          (e) => e.message,
          'safe error',
          isNot(contains('private')),
        ),
      ),
    );
    expect(calls, 1);
  });

  test('disabled or missing model does not send a billable request', () async {
    final client = ChatGptClient(
      auth: auth,
      httpFactory: () => MockClient((_) async {
        fail('must not send request');
      }),
    );
    auth.enabled = false;
    await expectLater(analyze(client), throwsA(isA<ChatGptException>()));
    auth.enabled = true;
    auth.model = null;
    await expectLater(analyze(client), throwsA(isA<ChatGptException>()));
  });
  test('turning ChatGPT off during a response discards its result', () async {
    Stream<List<int>> events() async* {
      yield utf8.encode(
        event({'type': 'response.output_text.delta', 'delta': result}),
      );
      auth.disable();
      yield utf8.encode(event({'type': 'response.completed'}));
    }

    final client = ChatGptClient(
      auth: auth,
      httpFactory: () => MockClient.streaming(
        (_, _) async => http.StreamedResponse(events(), 200),
      ),
    );
    await expectLater(analyze(client), throwsA(isA<ChatGptException>()));
  });
}
