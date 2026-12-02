import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose/jose.dart';

import 'package:expiryclock/core/security/key_store.dart';
import 'package:expiryclock/shared/ai/chatgpt/chatgpt_auth.dart';

void main() {
  late JsonWebKey signingKey;
  setUpAll(() {
    signingKey = JsonWebKey.generate('RS256', keyBitLength: 2048);
  });

  test(
    'first registration validates signed identity, PKCE and persists issued client before exchange',
    () async {
      final h = _Harness(signingKey);
      addTearDown(h.dispose);
      await h.auth.signIn();
      expect(h.auth.isConnected, isTrue);
      expect(h.auth.isEnabled, isTrue);
      expect(h.auth.email, 'user@example.test');
      expect(await h.auth.accessToken(), 'access-1');
      expect(
        h.authorization!.queryParameters['client_id'],
        'dynamic_agent_client',
      );
      expect(
        h.authorization!.queryParameters['agent_name_hint'],
        'ExpiryClock',
      );
      expect(
        h.authorization!.queryParameters['ext_agent_host_id'],
        startsWith('urn:uuid:'),
      );
      expect(
        h.exchangeFields!['redirect_uri'],
        h.authorization!.queryParameters['redirect_uri'],
      );
      expect(h.exchangeFields!['client_id'], 'oaiapp_test');
      expect(h.issuedClientSavedBeforeExchange, isTrue);
      expect(
        base64UrlEncode(
          sha256
              .convert(ascii.encode(h.exchangeFields!['code_verifier']!))
              .bytes,
        ).replaceAll('=', ''),
        h.authorization!.queryParameters['code_challenge'],
      );
    },
  );

  test(
    'wrong state is rejected without consuming a later valid callback',
    () async {
      final h = _Harness(signingKey)..sendWrongStateFirst = true;
      addTearDown(h.dispose);
      await h.auth.signIn();
      expect(h.wrongStateStatus, 400);
      expect(h.tokenRequests, 1);
      expect(h.auth.isConnected, isTrue);
      expect(h.callbackBody, isNot(contains('authorization-code')));
    },
  );

  test(
    'initial callback without issued client ID cannot exchange a code',
    () async {
      final h = _Harness(signingKey)..omitClientId = true;
      addTearDown(h.dispose);
      await expectLater(h.auth.signIn(), throwsA(isA<ChatGptAuthException>()));
      expect(h.tokenRequests, 0);
      expect(h.auth.isConnected, isFalse);
    },
  );

  test('failed code exchange retains issued client for retry', () async {
    final h = _Harness(signingKey)..tokenError = 'invalid_grant';
    addTearDown(h.dispose);
    await expectLater(h.auth.signIn(), throwsA(isA<ChatGptAuthException>()));
    expect(h.store.saved['client_id'], 'oaiapp_test');
    h.tokenError = null;
    await h.auth.signIn();
    expect(h.authorization!.queryParameters['client_id'], 'oaiapp_test');
    expect(
      h.authorization!.queryParameters.containsKey('agent_name_hint'),
      isFalse,
    );
  });

  test(
    'issued client IDs are opaque rather than restricted to example prefix',
    () async {
      final h = _Harness(signingKey)..callbackClientId = 'client-opaque-123';
      addTearDown(h.dispose);
      await h.auth.signIn();
      expect(h.auth.isConnected, isTrue);
      expect(h.store.saved['client_id'], 'client-opaque-123');
      expect(h.exchangeFields!['client_id'], 'client-opaque-123');
    },
  );

  test(
    'registration placeholder cannot be retained as an issued client ID',
    () async {
      final h = _Harness(signingKey)..callbackClientId = 'dynamic_agent_client';
      addTearDown(h.dispose);
      await expectLater(
        h.auth.signIn(),
        throwsA(
          isA<ChatGptAuthException>().having(
            (e) => e.diagnosticCode,
            'stage',
            'signin_client_registration',
          ),
        ),
      );
      expect(h.tokenRequests, 0);
      expect(h.auth.isConnected, isFalse);
    },
  );

  test(
    'denied callback shows failure HTML and a safe persisted reason',
    () async {
      final h = _Harness(signingKey)..callbackError = 'access_denied';
      addTearDown(h.dispose);
      await expectLater(
        h.auth.signIn(),
        throwsA(
          isA<ChatGptAuthException>().having(
            (e) => e.diagnosticCode,
            'reason',
            'callback_access_denied',
          ),
        ),
      );
      expect(h.callbackBody, contains('연결 권한이 허용되지 않았습니다'));
      expect(h.callbackBody, isNot(contains('인증 결과를 받았습니다')));
      expect(h.tokenRequests, 0);
      expect(h.store.saved['last_error_code'], 'callback_access_denied');
      expect(h.store.saved['sign_in_pending'], false);
    },
  );

  test(
    'unknown remote error never appears in diagnostics or persisted error',
    () async {
      final h = _Harness(signingKey)
        ..tokenError = 'secret-token-and-private-error';
      addTearDown(h.dispose);
      await expectLater(
        h.auth.signIn(),
        throwsA(
          isA<ChatGptAuthException>()
              .having(
                (e) => e.diagnosticCode,
                'reason',
                'token_http_400_unknown_oauth_error',
              )
              .having(
                (e) => e.message,
                'safe message',
                isNot(contains('secret')),
              ),
        ),
      );
      expect(
        h.auth.lastErrorMessage,
        contains('token_http_400_unknown_oauth_error'),
      );
      expect(
        h.store.saved['last_error_code'],
        'token_http_400_unknown_oauth_error',
      );
      expect(
        jsonEncode(h.store.saved),
        isNot(contains('secret-token-and-private-error')),
      );
    },
  );

  test(
    'known OAuth failure retains status and reason but no response description',
    () async {
      final h = _Harness(signingKey)..tokenError = 'invalid_grant';
      addTearDown(h.dispose);
      await expectLater(
        h.auth.signIn(),
        throwsA(
          isA<ChatGptAuthException>()
              .having(
                (e) => e.diagnosticCode,
                'reason',
                'token_http_400_invalid_grant',
              )
              .having(
                (e) => e.message,
                'safe message',
                isNot(contains('secret-server-body')),
              ),
        ),
      );
      final restored = ChatGptAuth(keyStore: h.store, httpClient: h.client);
      addTearDown(restored.dispose);
      await restored.initialize();
      expect(
        restored.lastErrorMessage,
        contains('token_http_400_invalid_grant'),
      );
      h.tokenError = null;
      await h.auth.signIn();
      expect(h.auth.lastErrorMessage, isNull);
      expect(h.store.saved.containsKey('last_error_code'), isFalse);
    },
  );

  for (final failure in <({String name, Object error, String code})>[
    (
      name: 'socket',
      error: const SocketException('secret-server-data'),
      code: 'token_socket',
    ),
    (
      name: 'wrapped socket',
      error: _SocketClientFailure(),
      code: 'token_socket',
    ),
    (
      name: 'TLS handshake',
      error: const HandshakeException('secret-server-data'),
      code: 'token_tls',
    ),
    (
      name: 'TLS',
      error: const TlsException('secret-server-data'),
      code: 'token_tls',
    ),
    (
      name: 'HTTP client',
      error: http.ClientException(
        'secret-server-data',
        Uri.parse('https://secret.invalid'),
      ),
      code: 'token_transport',
    ),
    (
      name: 'HTTP transport',
      error: const HttpException('secret-server-data'),
      code: 'token_http_transport',
    ),
    (
      name: 'unexpected transport',
      error: StateError('secret-server-data'),
      code: 'token_unexpected',
    ),
    (
      name: 'timeout',
      error: TimeoutException('secret-server-data'),
      code: 'timeout_token_exchange',
    ),
  ]) {
    test('token ${failure.name} failure is classified and sanitized', () async {
      final h = _Harness(
        signingKey,
        httpClient: MockClient((_) async => throw failure.error),
      );
      addTearDown(h.dispose);
      await _expectSafeTokenFailure(h, failure.code);
    });
  }

  test('token response stream failure is classified and sanitized', () async {
    final h = _Harness(
      signingKey,
      httpClient: MockClient.streaming((request, stream) async {
        await stream.drain<void>();
        return http.StreamedResponse(
          Stream<List<int>>.error(const SocketException('secret-server-data')),
          200,
        );
      }),
    );
    addTearDown(h.dispose);
    await _expectSafeTokenFailure(h, 'token_socket');
  });

  for (final invalid
      in <({String name, http.Response response, String code, String content})>[
        (
          name: 'HTML',
          response: http.Response(
            '<html>secret-server-data</html>',
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          ),
          code: 'token_response_decode',
          content: 'html',
        ),
        (
          name: 'JSON syntax',
          response: http.Response(
            '{secret-server-data',
            200,
            headers: {'content-type': 'application/json'},
          ),
          code: 'token_response_decode',
          content: 'json',
        ),
        (
          name: 'JSON encoding',
          response: http.Response.bytes(
            [0xff],
            200,
            headers: {'content-type': 'application/json'},
          ),
          code: 'token_response_decode',
          content: 'json',
        ),
        (
          name: 'array',
          response: http.Response(
            '["secret-server-data"]',
            200,
            headers: {'content-type': 'application/json'},
          ),
          code: 'token_response_shape',
          content: 'json',
        ),
        (
          name: 'null with private content type',
          response: http.Response(
            'null',
            200,
            headers: {'content-type': 'application/secret-server-data'},
          ),
          code: 'token_response_shape',
          content: 'other',
        ),
      ]) {
    test(
      'token 200 ${invalid.name} response is classified and sanitized',
      () async {
        final h = _Harness(
          signingKey,
          httpClient: MockClient((_) async => invalid.response),
        );
        addTearDown(h.dispose);
        final logs = await _expectSafeTokenFailure(h, invalid.code);
        expect(
          logs,
          contains(
            '[ChatGPT OAuth] token_response status=200 content=${invalid.content}',
          ),
        );
      },
    );
  }

  test('token exchange waits for foreground after browser callback', () async {
    final h = _Harness(signingKey)..foregroundGate = Completer<void>();
    addTearDown(h.dispose);
    final pending = h.auth.signIn();
    await h.foregroundWaitStarted.future;
    expect(h.tokenRequests, 0);
    expect(h.auth.isConnected, isFalse);
    expect(h.foregroundWaitReleased, isFalse);
    h.foregroundGate!.complete();
    await pending;
    expect(h.tokenRequests, 1);
    expect(h.auth.isConnected, isTrue);
    expect(h.foregroundWaitReleased, isTrue);
  });

  test(
    'cancel while waiting for foreground releases wait and never exchanges code',
    () async {
      final h = _Harness(signingKey)..foregroundGate = Completer<void>();
      addTearDown(h.dispose);
      final pending = _expectSafeTokenFailure(h, 'signin_app_resume');
      await h.foregroundWaitStarted.future;
      h.auth.cancelSignIn();
      await pending;
      expect(h.foregroundWaitReleased, isTrue);
      expect(h.tokenRequests, 0);
      h.foregroundGate!.complete();
      await Future<void>.delayed(Duration.zero);
      expect(h.tokenRequests, 0);
    },
  );

  test(
    'foreground wait timeout releases wait and never exchanges code',
    () async {
      final h = _Harness(signingKey, signInTimeout: const Duration(seconds: 1))
        ..foregroundGate = Completer<void>();
      addTearDown(h.dispose);
      await _expectSafeTokenFailure(h, 'timeout_app_resume');
      expect(h.foregroundWaitReleased, isTrue);
      expect(h.tokenRequests, 0);
      h.foregroundGate!.complete();
      await Future<void>.delayed(Duration.zero);
      expect(h.tokenRequests, 0);
    },
  );

  test('already foreground proceeds to token exchange immediately', () async {
    final h = _Harness(signingKey);
    addTearDown(h.dispose);
    await h.auth.signIn();
    expect(h.foregroundWaitStarted.isCompleted, isTrue);
    expect(h.foregroundWaitReleased, isTrue);
    expect(h.tokenRequests, 1);
    expect(h.auth.isConnected, isTrue);
  });

  for (final errno in <({int? value, String safe})>[
    (value: -1, safe: '-1'),
    (value: 7, safe: '7'),
    (value: 255, safe: '255'),
    (value: -2, safe: 'other'),
    (value: 256, safe: 'other'),
    (value: null, safe: 'other'),
  ]) {
    test(
      'socket errno ${errno.value} is logged only as bounded safe data',
      () async {
        final h = _Harness(
          signingKey,
          httpClient: MockClient((_) async {
            throw SocketException(
              'secret-server-data',
              osError: errno.value == null
                  ? null
                  : OSError('secret-os-data', errno.value!),
            );
          }),
        );
        addTearDown(h.dispose);
        final logs = await _expectSafeTokenFailure(h, 'token_socket');
        expect(
          logs,
          contains('[ChatGPT OAuth] token_socket errno=${errno.safe}'),
        );
      },
    );
  }

  test(
    'pending browser marker becomes interrupted-login notice after restart',
    () async {
      final h = _Harness(signingKey)..holdBrowser = true;
      addTearDown(h.dispose);
      final pending = h.auth.signIn();
      final canceled = expectLater(
        pending,
        throwsA(isA<ChatGptAuthException>()),
      );
      await h.browserOpened.future;
      expect(h.store.saved['sign_in_pending'], true);
      final restoredStore = _MemoryKeys();
      restoredStore.values[ChatGptAuth.storageKey] = jsonEncode(h.store.saved);
      final restored = ChatGptAuth(
        keyStore: restoredStore,
        httpClient: h.client,
      );
      addTearDown(restored.dispose);
      await restored.initialize();
      expect(restored.lastErrorMessage, contains('interrupted_login'));
      expect(restoredStore.saved['sign_in_pending'], false);
      expect(restored.isConnected, false);
      h.auth.cancelSignIn();
      await canceled;
    },
  );

  for (final invalid in [
    'nonce',
    'issuer',
    'audience',
    'expiry',
    'signature',
  ]) {
    test('rejects invalid ID token $invalid', () async {
      final h = _Harness(signingKey)..invalidIdentity = invalid;
      addTearDown(h.dispose);
      await expectLater(h.auth.signIn(), throwsA(isA<ChatGptAuthException>()));
      expect(h.auth.isConnected, isFalse);
      expect(h.store.saved.containsKey('tokens'), isFalse);
      final expectedCode = {
        'nonce': 'id_nonce',
        'issuer': 'id_issuer',
        'audience': 'id_audience',
        'expiry': 'id_expired',
        'signature': 'id_signature',
      }[invalid];
      expect(h.auth.lastErrorMessage, contains(expectedCode!));
    });
  }

  test(
    'returning authorization rejects another client and another identity',
    () async {
      final h = _Harness(signingKey);
      addTearDown(h.dispose);
      await h.auth.signIn();
      h.callbackClientId = 'oaiapp_other';
      await expectLater(h.auth.signIn(), throwsA(isA<ChatGptAuthException>()));
      expect(h.tokenRequests, 1);
      expect(await h.auth.accessToken(), 'access-1');
      h.callbackClientId = 'oaiapp_test';
      h.invalidIdentity = 'subject';
      await expectLater(h.auth.signIn(), throwsA(isA<ChatGptAuthException>()));
      expect(await h.auth.accessToken(), 'access-1');
    },
  );

  test(
    'identity-only grant stays connected but disables plan use and requests reconsent',
    () async {
      final h = _Harness(signingKey)..grantPlanPermission = false;
      addTearDown(h.dispose);
      await expectLater(h.auth.signIn(), throwsA(isA<ChatGptAuthException>()));
      expect(h.auth.isConnected, isTrue);
      expect(h.auth.hasPlanPermission, isFalse);
      expect(h.auth.isEnabled, isFalse);
      await expectLater(
        h.auth.accessToken(),
        throwsA(isA<ChatGptAuthException>()),
      );
      h.grantPlanPermission = true;
      await h.auth.signIn();
      expect(h.authorization!.queryParameters['prompt'], 'consent');
      expect(h.auth.hasPlanPermission, isTrue);
      expect(h.auth.isEnabled, isTrue);
    },
  );

  test(
    'refresh is deduplicated and persists rotating credentials together',
    () async {
      final h = _Harness(signingKey)..expiresIn = 1;
      addTearDown(h.dispose);
      await h.auth.signIn();
      h.expiresIn = 3600;
      h.refreshGate = Completer<void>();
      final first = h.auth.accessToken();
      final second = h.auth.accessToken();
      await h.refreshStarted.future;
      h.refreshGate!.complete();
      expect(await Future.wait([first, second]), ['access-2', 'access-2']);
      expect(h.refreshRequests, 1);
      expect((h.store.saved['tokens'] as Map)['refresh_token'], 'refresh-2');
      expect((h.store.saved['tokens'] as Map)['access_token'], 'access-2');
      expect(h.refreshFields!.containsKey('scope'), isFalse);
    },
  );

  test(
    'terminal refresh error clears tokens but retains selected billing route',
    () async {
      final h = _Harness(signingKey)..expiresIn = 1;
      addTearDown(h.dispose);
      await h.auth.signIn();
      h.tokenError = 'refresh_token_reused';
      await expectLater(
        h.auth.accessToken(),
        throwsA(isA<ChatGptAuthException>()),
      );
      expect(h.auth.isConnected, isFalse);
      expect(h.auth.isEnabled, isTrue);
      expect(h.store.saved['client_id'], 'oaiapp_test');
      expect(h.store.saved.containsKey('tokens'), isFalse);
    },
  );

  test(
    'temporary refresh failure preserves credentials and sanitizes error',
    () async {
      final h = _Harness(signingKey)..expiresIn = 1;
      addTearDown(h.dispose);
      await h.auth.signIn();
      h.tokenError = 'server_error';
      await expectLater(
        h.auth.accessToken(),
        throwsA(
          isA<ChatGptAuthException>().having(
            (e) => e.message,
            'message',
            isNot(contains('secret-server-body')),
          ),
        ),
      );
      expect(h.auth.isConnected, isTrue);
      expect((h.store.saved['tokens'] as Map)['refresh_token'], 'refresh-1');
    },
  );

  test(
    'logout during refresh cannot restore tokens and revokes rotated replacement',
    () async {
      final h = _Harness(signingKey)..expiresIn = 1;
      addTearDown(h.dispose);
      await h.auth.signIn();
      h.refreshGate = Completer<void>();
      final access = h.auth.accessToken();
      final failedAccess = expectLater(
        access,
        throwsA(isA<ChatGptAuthException>()),
      );
      await h.refreshStarted.future;
      final logout = h.auth.signOut();
      await Future<void>.delayed(Duration.zero);
      h.refreshGate!.complete();
      await logout;
      await failedAccess;
      expect(h.revokedToken, 'refresh-2');
      expect(h.auth.isConnected, isFalse);
      expect(h.auth.isEnabled, isFalse);
      expect(h.store.saved.containsKey('tokens'), isFalse);
      expect(h.store.saved['client_id'], 'oaiapp_test');
    },
  );

  test(
    'logout revokes session but keeps host and registration without ID token hint',
    () async {
      final h = _Harness(signingKey);
      addTearDown(h.dispose);
      await h.auth.signIn();
      final hostId = h.store.saved['host_id'];
      await h.auth.selectModel('model-test');
      await h.auth.signOut();
      expect(h.revokedToken, 'refresh-1');
      expect(h.store.saved.containsKey('tokens'), isFalse);
      expect(h.auth.selectedModel, 'model-test');
      await h.auth.signIn();
      expect(h.authorization!.queryParameters['ext_agent_host_id'], hostId);
      expect(h.authorization!.queryParameters['client_id'], 'oaiapp_test');
      expect(
        h.authorization!.queryParameters.containsKey('id_token_hint'),
        isFalse,
      );
    },
  );

  test(
    'remote revocation failure still clears local tokens with a safe notice',
    () async {
      final h = _Harness(signingKey)..revocationStatus = 400;
      addTearDown(h.dispose);
      await h.auth.signIn();
      await expectLater(
        h.auth.signOut(),
        throwsA(
          isA<ChatGptAuthException>().having(
            (e) => e.message,
            'notice',
            contains('앱에서 로그아웃했습니다'),
          ),
        ),
      );
      expect(h.auth.isConnected, isFalse);
      expect(h.store.saved.containsKey('tokens'), isFalse);
    },
  );

  test('rejects discovery JWKS hosted outside trusted OpenAI origin', () async {
    final h = _Harness(signingKey)..untrustedJwks = true;
    addTearDown(h.dispose);
    await expectLater(h.auth.signIn(), throwsA(isA<ChatGptAuthException>()));
    expect(h.auth.isConnected, isFalse);
    expect(h.requestedHosts.every((host) => host == 'auth.openai.com'), isTrue);
  });

  test(
    'cancel closes loopback listener without changing saved session',
    () async {
      final h = _Harness(signingKey)..holdBrowser = true;
      addTearDown(h.dispose);
      final signIn = h.auth.signIn();
      final error = expectLater(signIn, throwsA(isA<ChatGptAuthException>()));
      await h.browserOpened.future;
      h.auth.cancelSignIn();
      await error;
      expect(h.auth.isSigningIn, isFalse);
      expect(h.auth.isConnected, isFalse);
      final uri = Uri.parse(h.authorization!.queryParameters['redirect_uri']!);
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 1);
      addTearDown(() => client.close(force: true));
      await expectLater(client.getUrl(uri), throwsA(isA<SocketException>()));
    },
  );
}

Future<List<String>> _expectSafeTokenFailure(_Harness h, String code) async {
  final logs = <String>[];
  final originalDebugPrint = debugPrint;
  debugPrint = (String? message, {int? wrapWidth}) {
    if (message != null) logs.add(message);
  };
  addTearDown(() => debugPrint = originalDebugPrint);
  await expectLater(
    h.auth.signIn(),
    throwsA(
      isA<ChatGptAuthException>()
          .having((error) => error.diagnosticCode, 'diagnostic', code)
          .having(
            (error) => error.message,
            'safe message',
            isNot(contains('secret')),
          ),
    ),
  );
  expect(h.auth.isConnected, isFalse);
  expect(h.store.saved['last_error_code'], code);
  expect(h.store.saved['sign_in_pending'], false);
  expect(jsonEncode(h.store.saved), isNot(contains('secret')));
  expect(logs.join('\n'), isNot(contains('secret')));
  final restored = ChatGptAuth(keyStore: h.store, httpClient: h.client);
  addTearDown(restored.dispose);
  await restored.initialize();
  expect(restored.lastErrorMessage, contains(code));
  return logs;
}

// Dart IOClient wraps sockets as an exception implementing both interfaces.
class _SocketClientFailure extends http.ClientException
    implements SocketException {
  _SocketClientFailure() : super('secret-server-data');
  @override
  OSError? get osError => null;
  @override
  InternetAddress? get address => null;
  @override
  int? get port => null;
}

class _MemoryKeys implements KeyStore {
  final values = <String, String>{};
  Map<String, dynamic> get saved =>
      jsonDecode(values[ChatGptAuth.storageKey]!) as Map<String, dynamic>;
  @override
  Future<void> save({required String name, required String value}) async {
    values[name] = value;
  }

  @override
  Future<String?> read(String name) async => values[name];
  @override
  Future<void> delete(String name) async {
    values.remove(name);
  }

  @override
  Stream<KeyChange> get changes => const Stream.empty();
  @override
  Future<void> dispose() async {}
}

class _Harness {
  _Harness(
    this.key, {
    http.Client? httpClient,
    Duration signInTimeout = const Duration(minutes: 3),
  }) {
    client = httpClient ?? MockClient(_handle);
    auth = ChatGptAuth(
      keyStore: store,
      httpClient: client,
      browserLauncher: _openBrowser,
      foregroundWaiter: _waitForForeground,
      signInTimeout: signInTimeout,
      now: () => now,
    );
  }
  final JsonWebKey key;
  final store = _MemoryKeys();
  late final http.Client client;
  late final ChatGptAuth auth;
  final now = DateTime.utc(2026, 12, 2);
  final browserOpened = Completer<void>();
  final refreshStarted = Completer<void>();
  final foregroundWaitStarted = Completer<void>();
  Completer<void>? foregroundGate;
  bool foregroundWaitReleased = false;
  Completer<void>? refreshGate;
  Uri? authorization;
  Map<String, String>? exchangeFields;
  Map<String, String>? refreshFields;
  int tokenRequests = 0;
  int refreshRequests = 0;
  int expiresIn = 3600;
  int revocationStatus = 200;
  int? wrongStateStatus;
  String? invalidIdentity;
  String? tokenError;
  String? callbackError;
  String? revokedToken;
  String? callbackBody;
  String callbackClientId = 'oaiapp_test';
  bool issuedClientSavedBeforeExchange = false;
  bool omitClientId = false;
  bool sendWrongStateFirst = false;
  bool grantPlanPermission = true;
  bool untrustedJwks = false;
  bool holdBrowser = false;
  final requestedHosts = <String>[];

  Future<void> _waitForForeground(Future<void> cancelled) async {
    if (!foregroundWaitStarted.isCompleted) foregroundWaitStarted.complete();
    try {
      final gate = foregroundGate;
      if (gate != null) await Future.any<void>([gate.future, cancelled]);
    } finally {
      foregroundWaitReleased = true;
    }
  }

  Future<bool> _openBrowser(Uri uri) async {
    authorization = uri;
    if (!browserOpened.isCompleted) browserOpened.complete();
    if (holdBrowser) return true;
    final callback = Uri.parse(uri.queryParameters['redirect_uri']!);
    final query = <String, String>{
      'state': uri.queryParameters['state']!,
      if (callbackError != null)
        'error': callbackError!
      else
        'code': 'authorization-code',
      if (!omitClientId) 'client_id': callbackClientId,
    };
    final browser = HttpClient();
    try {
      if (sendWrongStateFirst) {
        final bad = await (await browser.getUrl(
          callback.replace(queryParameters: {...query, 'state': 'wrong-state'}),
        )).close();
        wrongStateStatus = bad.statusCode;
        final badBody = await utf8.decoder.bind(bad).join();
        expect(badBody, contains('로그인 요청을 확인하지 못했습니다'));
        expect(badBody, isNot(contains('인증 결과를 받았습니다')));
        expect(tokenRequests, 0);
      }
      final response = await (await browser.getUrl(
        callback.replace(queryParameters: query),
      )).close();
      callbackBody = await utf8.decoder.bind(response).join();
    } finally {
      browser.close(force: true);
    }
    return true;
  }

  Future<http.Response> _handle(http.Request request) async {
    requestedHosts.add(request.url.host);
    if (request.url.path == '/.well-known/openid-configuration') {
      return _json({
        'issuer': 'https://auth.openai.com',
        'jwks_uri': untrustedJwks
            ? 'https://attacker.invalid/jwks'
            : 'https://auth.openai.com/jwks',
        'revocation_endpoint': 'https://auth.openai.com/revoke',
      });
    }
    if (request.url.path == '/jwks') {
      final public = Map<String, dynamic>.from(key.toJson())
        ..removeWhere(
          (key, _) => ['d', 'p', 'q', 'dp', 'dq', 'qi'].contains(key),
        );
      return _json({
        'keys': [public],
      });
    }
    if (request.url.path == '/revoke') {
      revokedToken = request.bodyFields['token'];
      expect(request.bodyFields['token_type_hint'], 'refresh_token');
      expect(request.bodyFields['client_id'], 'oaiapp_test');
      return http.Response('', revocationStatus);
    }
    if (request.url.path == '/api/accounts/oauth/token') {
      tokenRequests++;
      final isRefresh = request.bodyFields['grant_type'] == 'refresh_token';
      if (isRefresh) {
        refreshRequests++;
        refreshFields = request.bodyFields;
        if (!refreshStarted.isCompleted) refreshStarted.complete();
        await refreshGate?.future;
      } else {
        exchangeFields = request.bodyFields;
        issuedClientSavedBeforeExchange =
            store.saved['client_id'] == request.bodyFields['client_id'];
      }
      if (tokenError != null) {
        return _json({
          'error': tokenError,
          'error_description': 'secret-server-body',
        }, status: tokenError == 'server_error' ? 503 : 400);
      }
      return _json({
        'access_token': 'access-$tokenRequests',
        'refresh_token': 'refresh-$tokenRequests',
        'id_token': _idToken(isRefresh),
        'token_type': 'Bearer',
        'expires_in': expiresIn,
        'scope':
            'openid profile email offline_access${grantPlanPermission ? ' resource.invoke chatgpt.tokens.use.direct' : ''}',
      });
    }
    throw StateError('Unexpected HTTP endpoint');
  }

  String _idToken(bool isRefresh) {
    final builder = JsonWebSignatureBuilder()
      ..jsonContent = {
        'iss': invalidIdentity == 'issuer'
            ? 'https://attacker.invalid'
            : 'https://auth.openai.com',
        'aud': invalidIdentity == 'audience'
            ? 'other-client'
            : (authorization!.queryParameters['client_id'] ==
                      'dynamic_agent_client'
                  ? callbackClientId
                  : authorization!.queryParameters['client_id']),
        'sub': invalidIdentity == 'subject' ? 'other-subject' : 'subject-test',
        'email': 'user@example.test',
        'exp':
            now.millisecondsSinceEpoch ~/ 1000 +
            (invalidIdentity == 'expiry' ? -1 : 3600),
        if (!isRefresh)
          'nonce': invalidIdentity == 'nonce'
              ? 'wrong-nonce'
              : authorization!.queryParameters['nonce'],
      }
      ..addRecipient(key, algorithm: 'RS256');
    final token = builder.build().toCompactSerialization();
    if (invalidIdentity != 'signature') return token;
    final parts = token.split('.');
    final signature = base64Url.decode(base64Url.normalize(parts[2]));
    signature[0] ^= 1;
    parts[2] = base64UrlEncode(signature).replaceAll('=', '');
    return parts.join('.');
  }

  http.Response _json(Object body, {int status = 200}) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );

  void dispose() {
    auth.dispose();
    client.close();
  }
}
