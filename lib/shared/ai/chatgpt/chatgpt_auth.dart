import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:jose/jose.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:expiryclock/core/security/key_store.dart';
import 'package:expiryclock/core/security/secure_storage_key_store.dart';

typedef ChatGptBrowserLauncher = Future<bool> Function(Uri uri);

/// Completes on resume or cancellation and releases any lifecycle listeners.
typedef ChatGptForegroundWaiter = Future<void> Function(Future<void> cancelled);

/// User-facing errors never contain credentials or raw OAuth responses.
class ChatGptAuthException implements Exception {
  const ChatGptAuthException(this._message, {this.diagnosticCode});
  final String _message;
  final String? diagnosticCode;
  String get message =>
      diagnosticCode == null ? _message : '$_message (코드: $diagnosticCode)';
  @override
  String toString() => message;
}

/// Only app-defined codes are passed here, never remote messages or credentials.
ChatGptAuthException _authFailure(String message, String code) {
  debugPrint('[ChatGPT OAuth] failure=$code');
  return ChatGptAuthException(message, diagnosticCode: code);
}

/// Public-client OAuth: registration survives logout; credentials do not.
class ChatGptAuth extends ChangeNotifier {
  ChatGptAuth({
    KeyStore? keyStore,
    http.Client? httpClient,
    ChatGptBrowserLauncher? browserLauncher,
    ChatGptForegroundWaiter? foregroundWaiter,
    DateTime Function()? now,
    Duration signInTimeout = const Duration(minutes: 3),
  }) : _keyStore = keyStore ?? SecureStorageKeyStore(),
       _http = httpClient ?? http.Client(),
       _ownsHttp = httpClient == null,
       _browserLauncher = browserLauncher ?? _launchBrowser,
       _foregroundWaiter = foregroundWaiter ?? _waitForAppResume,
       _now = now ?? DateTime.now,
       _signInTimeout = signInTimeout;

  static final ChatGptAuth instance = ChatGptAuth();
  static const storageKey = 'chatgpt_oauth_session_v1';
  static const _issuer = 'https://auth.openai.com';
  static const _resource = 'https://api.openai.com/v1';
  static const _requestedScopes =
      'openid profile email offline_access resource.invoke chatgpt.tokens.use.direct';
  static final _authorizeUri = Uri.parse('$_issuer/api/accounts/authorize');
  static final _tokenUri = Uri.parse('$_issuer/api/accounts/oauth/token');
  static final _discoveryUri = Uri.parse(
    '$_issuer/.well-known/openid-configuration',
  );

  final KeyStore _keyStore;
  final http.Client _http;
  final bool _ownsHttp;
  final ChatGptBrowserLauncher _browserLauncher;
  final ChatGptForegroundWaiter _foregroundWaiter;
  final DateTime Function() _now;
  final Duration _signInTimeout;
  final Random _random = Random.secure();
  Future<void>? _initialization;
  Future<void> _writes = Future<void>.value();
  Future<_Tokens>? _refreshFuture;
  Future<void>? _signOutFuture;
  _SignInAttempt? _attempt;
  _Tokens? _tokens;
  String? _hostId;
  String? _clientId;
  String? _subject;
  String? _email;
  String? _selectedModel;
  bool _enabled = false;
  bool _disposed = false;
  int _generation = 0;
  int _requestVersion = 0;
  Map<String, dynamic>? _discovery;
  String? _lastErrorCode;
  bool _signInPending = false;

  int get sessionVersion => _generation;
  int get requestVersion => _requestVersion;
  bool get isConnected => _tokens != null;
  bool get isEnabled => _enabled;
  bool get isSigningIn => _attempt != null;
  bool get hasPlanPermission => _tokens?.hasPlanPermission ?? false;
  String? get email => _email;
  String? get selectedModel => _selectedModel;
  String? get lastErrorMessage => _lastErrorCode == null
      ? null
      : _lastErrorCode == 'interrupted_login'
      ? '앱 실행이 바뀌어 이전 ChatGPT 로그인 완료를 확인하지 못했습니다. 다시 연결해주세요. (코드: interrupted_login)'
      : '이전 ChatGPT 연결을 완료하지 못했습니다. 다시 연결해주세요. (코드: $_lastErrorCode)';

  static Future<bool> _launchBrowser(Uri uri) =>
      launchUrl(uri, mode: LaunchMode.externalApplication);

  static Future<void> _waitForAppResume(Future<void> cancelled) async {
    if (!Platform.isAndroid) return;
    final binding = WidgetsBinding.instance;
    bool isForeground() =>
        binding.lifecycleState == null ||
        binding.lifecycleState == AppLifecycleState.resumed;
    if (isForeground()) return;

    final resumed = Completer<void>();
    final listener = AppLifecycleListener(
      binding: binding,
      onResume: () {
        if (!resumed.isCompleted) resumed.complete();
      },
    );
    try {
      // Cover a resume occurring between the initial check and registration.
      if (isForeground()) return;
      await Future.any<void>([resumed.future, cancelled]);
    } finally {
      listener.dispose();
    }
  }

  Future<void> initialize() => _initialization ??= _initialize();

  Future<void> _initialize() async {
    try {
      final raw = await _keyStore.read(storageKey);
      if (raw != null) {
        final saved = _object(jsonDecode(raw));
        _hostId = _optionalString(saved['host_id']);
        _clientId = _optionalString(saved['client_id']);
        _subject = _optionalString(saved['subject']);
        _email = _optionalString(saved['email']);
        _selectedModel = _optionalString(saved['selected_model']);
        _enabled = saved['enabled'] == true;
        final savedError = _optionalString(saved['last_error_code']);
        _lastErrorCode = _isSafeDiagnosticCode(savedError) ? savedError : null;
        _signInPending = saved['sign_in_pending'] == true;
        if (saved['tokens'] is Map) {
          _tokens = _Tokens.fromStorage(_object(saved['tokens']));
        }
        if (_clientId == null || _subject == null) _tokens = null;
      }
      if (_hostId == null || !_hostId!.startsWith('urn:uuid:')) {
        _hostId = _newHostId();
        await _persist();
      }
      if (_signInPending) {
        _signInPending = false;
        _lastErrorCode = 'interrupted_login';
        await _persist();
      }
      _notify();
    } catch (_) {
      _initialization = null;
      throw const ChatGptAuthException('ChatGPT 연결 정보를 읽지 못했습니다. 다시 시도해주세요.');
    }
  }

  Future<void> selectModel(String model) async {
    await initialize();
    if (model.trim().isEmpty) {
      throw const ChatGptAuthException('사용할 모델을 선택해주세요.');
    }
    _selectedModel = model.trim();
    await _persist();
    _notify();
  }

  Future<void> setEnabled(bool enabled) async {
    await initialize();
    if (enabled && (!isConnected || !hasPlanPermission)) {
      throw const ChatGptAuthException('ChatGPT에 로그인하고 요금제 사용 권한을 허용해주세요.');
    }
    if (_enabled != enabled) _requestVersion++;
    _enabled = enabled;
    await _persist();
    _notify();
  }

  Future<void> signIn() async {
    await initialize();
    if (_attempt != null || _signOutFuture != null) {
      throw const ChatGptAuthException('진행 중인 연결 작업이 끝난 뒤 다시 시도해주세요.');
    }
    final attempt = _SignInAttempt(
      state: _randomString(),
      nonce: _randomString(),
      verifier: _randomString(64),
      clientId: _clientId,
      subject: _subject,
    );
    _attempt = attempt;
    _lastErrorCode = null;
    _signInPending = true;
    _notify();
    var stage = 'callback_listener';
    HttpServer? server;
    StreamSubscription<HttpRequest>? listener;
    try {
      await _persist();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _checkAttempt(attempt);
      final callback = Uri(
        scheme: 'http',
        host: '127.0.0.1',
        port: server.port,
        path: '/auth/callback',
      );
      listener = server.listen((request) {
        unawaited(_handleCallback(request, attempt));
      });
      final parameters = <String, String>{
        'client_id': attempt.clientId ?? 'dynamic_agent_client',
        if (attempt.clientId == null) 'agent_name_hint': 'ExpiryClock',
        'ext_agent_host_id': _hostId!,
        'response_type': 'code',
        'redirect_uri': callback.toString(),
        'scope': _requestedScopes,
        'resource': _resource,
        'state': attempt.state,
        'nonce': attempt.nonce,
        'code_challenge_method': 'S256',
        'code_challenge': _base64Url(
          sha256.convert(ascii.encode(attempt.verifier)).bytes,
        ),
        if (attempt.clientId != null && _tokens != null)
          'id_token_hint': _tokens!.idToken,
        if (attempt.clientId != null && _email != null) 'login_hint': _email!,
        if (isConnected && !hasPlanPermission) 'prompt': 'consent',
      };
      // Attach a handler before launch; cancellation during launch is safe.
      final callbackResult = attempt.callback.future.timeout(_signInTimeout);
      unawaited(callbackResult.then<void>((_) {}, onError: (Object _) {}));
      stage = 'browser_launch';
      if (!await _browserLauncher(
        _authorizeUri.replace(queryParameters: parameters),
      )) {
        throw const ChatGptAuthException('로그인용 브라우저를 열지 못했습니다.');
      }
      stage = 'callback';
      final returned = await callbackResult;
      _checkAttempt(attempt);
      stage = 'client_registration';
      final returnedClient = _optionalString(
        returned.queryParameters['client_id'],
      );
      if (attempt.clientId == null) {
        if (returnedClient == null ||
            returnedClient.trim().isEmpty ||
            returnedClient == 'dynamic_agent_client') {
          throw const ChatGptAuthException(
            'ChatGPT 앱 등록이 완료되지 않았습니다. 다시 로그인해주세요.',
          );
        }
        // Persist the issued ID even if the subsequent code exchange fails.
        _clientId = returnedClient;
        await _persist();
      } else if (returnedClient != null && returnedClient != attempt.clientId) {
        throw const ChatGptAuthException('로그인한 ChatGPT 연결 정보가 일치하지 않습니다.');
      }
      _checkAttempt(attempt);
      final clientId = attempt.clientId ?? returnedClient!;
      stage = 'app_resume';
      await _foregroundWaiter(attempt.stopped.future).timeout(_signInTimeout);
      _checkAttempt(attempt);
      stage = 'token_exchange';
      final response = await _tokenRequest({
        'grant_type': 'authorization_code',
        'client_id': clientId,
        'code': returned.queryParameters['code']!,
        'code_verifier': attempt.verifier,
        'redirect_uri': callback.toString(),
        'resource': _resource,
      });
      _checkAttempt(attempt);
      stage = 'id_token';
      final identity = await _validateIdToken(
        _requiredString(response['id_token']),
        clientId: clientId,
        nonce: attempt.nonce,
        expectedSubject: attempt.subject,
      );
      _checkAttempt(attempt);
      stage = 'token_response';
      final tokens = _Tokens.fromResponse(response, _now());
      _generation++;
      _requestVersion++;
      _tokens = tokens;
      _subject = identity['sub'] as String;
      _email = _optionalString(identity['email']);
      _enabled = tokens.hasPlanPermission;
      stage = 'credential_storage';
      _signInPending = false;
      await _persist();
      _notify();
      if (!hasPlanPermission) {
        stage = 'plan_permission';
        throw const ChatGptAuthException(
          'ChatGPT 로그인은 완료되었지만 요금제 사용 권한이 없습니다. 다시 연결하여 사용 권한을 허용해주세요.',
        );
      }
    } on _TokenEndpointException catch (error) {
      throw _rememberFailure(
        _authFailure(
          error.code == 'invalid_grant'
              ? 'ChatGPT 로그인 코드가 만료되었거나 사용됐습니다. 다시 로그인해주세요.'
              : 'ChatGPT 로그인 코드를 연결 정보로 교환하지 못했습니다. 다시 시도해주세요.',
          error.diagnosticCode,
        ),
      );
    } on ChatGptAuthException catch (error) {
      if (error.diagnosticCode != null) throw _rememberFailure(error);
      throw _rememberFailure(_authFailure(error.message, 'signin_$stage'));
    } on TimeoutException {
      throw _rememberFailure(
        _authFailure('ChatGPT 로그인 시간이 초과되었습니다. 다시 시도해주세요.', 'timeout_$stage'),
      );
    } catch (_) {
      throw _rememberFailure(
        _authFailure('ChatGPT 연결 처리 중 오류가 발생했습니다. 다시 시도해주세요.', 'signin_$stage'),
      );
    } finally {
      attempt.cancel();
      if (!attempt.callback.isCompleted) {
        attempt.callback.completeError(
          const ChatGptAuthException('ChatGPT 로그인이 취소되었습니다.'),
        );
      }
      await listener?.cancel();
      await server?.close(force: true);
      if (identical(_attempt, attempt)) _attempt = null;
      _signInPending = false;
      try {
        await _persist();
      } catch (_) {
        // Preserve the original error if protected storage itself failed.
      }
      _notify();
    }
  }

  ChatGptAuthException _rememberFailure(ChatGptAuthException error) {
    _lastErrorCode = error.diagnosticCode ?? 'signin_unknown';
    return error;
  }

  void cancelSignIn() {
    final attempt = _attempt;
    if (attempt == null) return;
    attempt.cancel();
    if (!attempt.callback.isCompleted) {
      attempt.callback.completeError(
        const ChatGptAuthException('ChatGPT 로그인이 취소되었습니다.'),
      );
    }
  }

  Future<void> _handleCallback(
    HttpRequest request,
    _SignInAttempt attempt,
  ) async {
    var title = 'ChatGPT 연결 처리 중';
    var message = '브라우저 인증 결과를 받았습니다. 앱으로 돌아가 연결 결과를 확인해주세요.';
    try {
      final query = request.uri.queryParametersAll;
      if (request.method != 'GET' || request.uri.path != '/auth/callback') {
        request.response.statusCode = HttpStatus.notFound;
        title = '요청을 찾을 수 없습니다';
        message = '앱에서 ChatGPT 연결을 다시 시작해주세요.';
      } else if (attempt.cancelled ||
          attempt.callback.isCompleted ||
          query['state']?.length != 1 ||
          query['state']!.single != attempt.state) {
        request.response.statusCode = HttpStatus.badRequest;
        title = '로그인 요청을 확인하지 못했습니다';
        message = '유효하지 않거나 이미 끝난 요청입니다. 앱에서 진행 중인 연결을 확인해주세요.';
      } else if (query.containsKey('error')) {
        request.response.statusCode = HttpStatus.forbidden;
        title = 'ChatGPT 연결이 완료되지 않았습니다';
        final declined =
            query['error']?.length == 1 &&
            query['error']!.single == 'access_denied';
        message = declined
            ? '연결 권한이 허용되지 않았습니다. 앱에서 다시 연결할 수 있습니다.'
            : '브라우저 인증을 완료하지 못했습니다. 앱에서 다시 연결해주세요.';
        attempt.callback.completeError(
          _authFailure(
            declined
                ? 'ChatGPT 연결이 허용되지 않았습니다. 다시 연결할 수 있습니다.'
                : 'ChatGPT 브라우저 인증을 완료하지 못했습니다. 다시 연결해주세요.',
            declined ? 'callback_access_denied' : 'callback_oauth_error',
          ),
        );
      } else if (query['code']?.length != 1 ||
          query['code']!.single.isEmpty ||
          (query['client_id'] != null && query['client_id']!.length != 1)) {
        request.response.statusCode = HttpStatus.badRequest;
        title = '로그인 응답을 확인하지 못했습니다';
        message = '로그인 응답이 올바르지 않습니다. 앱에서 다시 연결해주세요.';
      } else {
        attempt.callback.complete(request.uri);
      }
      request.response.headers.contentType = ContentType.html;
      request.response.headers.set('Cache-Control', 'no-store');
      request.response.headers.set('Referrer-Policy', 'no-referrer');
      request.response.headers.set(
        'Content-Security-Policy',
        "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; frame-ancestors 'none'",
      );
      // title/message contain only fixed local strings, never callback data.
      request.response.write(
        '<!doctype html><html lang="ko"><meta charset="utf-8">'
        '<meta name="viewport" content="width=device-width,initial-scale=1">'
        '<title>ExpiryClock</title><body><h1>$title</h1>'
        '<p>$message</p>'
        '<a href="expiryclock://oauth/complete">앱으로 돌아가기</a></body></html>',
      );
      await request.response.close();
    } catch (_) {
      // A closed browser tab must not abort the app or expose credentials.
    }
  }

  Future<String> accessToken() async {
    await initialize();
    final tokens = _tokens;
    final clientId = _clientId;
    final generation = _generation;
    if (tokens == null || clientId == null || !tokens.hasPlanPermission) {
      throw const ChatGptAuthException('ChatGPT 연결을 확인하고 요금제 사용을 활성화해주세요.');
    }
    final now = _now();
    if (tokens.expiresAt.isAfter(now.add(const Duration(seconds: 60)))) {
      return tokens.accessToken;
    }
    if (tokens.earliestRefreshAt?.isAfter(now) == true) {
      if (tokens.expiresAt.isAfter(now)) return tokens.accessToken;
      throw const ChatGptAuthException('ChatGPT 연결을 잠시 후 다시 시도해주세요.');
    }
    final pending = _refreshFuture ??= _refresh(tokens, clientId, generation);
    try {
      final refreshed = await pending;
      if (generation != _generation || _tokens == null) {
        throw const ChatGptAuthException('ChatGPT 연결이 변경되었습니다. 다시 시도해주세요.');
      }
      if (!refreshed.hasPlanPermission) {
        throw const ChatGptAuthException('ChatGPT 요금제 사용 권한을 다시 허용해주세요.');
      }
      return refreshed.accessToken;
    } finally {
      if (identical(_refreshFuture, pending)) _refreshFuture = null;
    }
  }

  Future<_Tokens> _refresh(
    _Tokens previous,
    String clientId,
    int generation,
  ) async {
    try {
      final response = await _tokenRequest({
        'grant_type': 'refresh_token',
        'client_id': clientId,
        'refresh_token': previous.refreshToken,
        'resource': _resource,
      });
      final idToken = _optionalString(response['id_token']);
      if (idToken != null) {
        await _validateIdToken(
          idToken,
          clientId: clientId,
          expectedSubject: _subject,
        );
      }
      final refreshed = _Tokens.fromResponse(
        response,
        _now(),
        previous: previous,
      );
      if (generation == _generation && identical(_tokens, previous)) {
        if (previous.hasPlanPermission != refreshed.hasPlanPermission) {
          _requestVersion++;
        }
        _tokens = refreshed;
        await _persist(expectedGeneration: generation);
        _notify();
      }
      return refreshed;
    } on _TokenEndpointException catch (error) {
      if (generation == _generation && error.invalidatesSession) {
        _requestVersion++;
        _tokens = null;
        // Keep the chosen billing route: no silent fallback to another key.
        await _persist(expectedGeneration: generation);
        _notify();
      }
      throw ChatGptAuthException(
        error.invalidatesSession
            ? 'ChatGPT 연결이 만료되거나 해제되었습니다. 다시 로그인해주세요.'
            : 'ChatGPT 연결을 갱신하지 못했습니다. 잠시 후 다시 시도해주세요.',
      );
    } on ChatGptAuthException {
      rethrow;
    } catch (_) {
      throw const ChatGptAuthException(
        'ChatGPT 연결을 갱신하지 못했습니다. 잠시 후 다시 시도해주세요.',
      );
    }
  }

  Future<void> signOut() async {
    await initialize();
    final active = _signOutFuture;
    if (active != null) return active;
    final pending = _signOut();
    _signOutFuture = pending;
    try {
      await pending;
    } finally {
      if (identical(_signOutFuture, pending)) _signOutFuture = null;
    }
  }

  Future<void> _signOut() async {
    cancelSignIn();
    _generation++;
    _requestVersion++;
    var tokens = _tokens;
    final clientId = _clientId;
    final refreshing = _refreshFuture;
    _tokens = null;
    _enabled = false;
    _notify();
    var revoked = true;
    try {
      if (refreshing != null) {
        try {
          // If logout races rotation, revoke the replacement refresh token.
          tokens = await refreshing;
        } catch (_) {
          // Otherwise revoke the last known refresh token.
        }
      }
      if (tokens != null && clientId != null) {
        revoked = await _revoke(tokens.refreshToken, clientId);
      }
    } finally {
      await _persist();
      _notify();
    }
    if (!revoked) {
      throw const ChatGptAuthException(
        '앱에서 로그아웃했습니다. 서버의 연결 해제는 확인하지 못했습니다. ChatGPT 설정에서 이 앱의 연결을 해제할 수 있습니다.',
      );
    }
  }

  Future<bool> _revoke(String refreshToken, String clientId) async {
    try {
      final discovery = await _loadDiscovery();
      final uri = _trustedAuthUri(discovery['revocation_endpoint']);
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          final response = await _send(
            uri,
            fields: {
              'token': refreshToken,
              'token_type_hint': 'refresh_token',
              'client_id': clientId,
            },
          );
          if (response.statusCode == 200) return true;
          if (response.statusCode < 500) return false;
        } catch (_) {
          // A bounded retry; never include raw errors in logs or UI.
        }
        if (attempt == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
      }
    } catch (_) {
      return false;
    }
    return false;
  }

  Future<Map<String, dynamic>> _tokenRequest(Map<String, String> fields) async {
    late final http.Response response;
    try {
      response = await _send(_tokenUri, fields: fields);
    } on TimeoutException {
      rethrow;
    } on SocketException catch (error) {
      final errorCode = error.osError?.errorCode;
      final safeErrno = errorCode != null && errorCode >= -1 && errorCode <= 255
          ? errorCode.toString()
          : 'other';
      debugPrint('[ChatGPT OAuth] token_socket errno=$safeErrno');
      // IOClient socket failures also implement ClientException.
      throw _authFailure(
        'ChatGPT 서버에 연결하지 못했습니다. 네트워크 연결을 확인해주세요.',
        'token_socket',
      );
    } on TlsException {
      // Includes HandshakeException; never bypass certificate validation.
      throw _authFailure(
        'ChatGPT 서버와 보안 연결을 맺지 못했습니다. 잠시 후 다시 시도해주세요.',
        'token_tls',
      );
    } on http.ClientException {
      throw _authFailure(
        'ChatGPT 연결 정보를 주고받지 못했습니다. 다시 시도해주세요.',
        'token_transport',
      );
    } on HttpException {
      throw _authFailure(
        'ChatGPT 서버의 응답을 받지 못했습니다. 다시 시도해주세요.',
        'token_http_transport',
      );
    } catch (_) {
      throw _authFailure(
        'ChatGPT 연결 요청을 처리하지 못했습니다. 다시 시도해주세요.',
        'token_unexpected',
      );
    }
    if (response.statusCode != 200) {
      String? code;
      try {
        final body = _object(jsonDecode(response.body));
        final error = body['error'];
        code = error is String
            ? error
            : error is Map && error['code'] is String
            ? error['code'] as String
            : null;
      } catch (_) {}
      throw _TokenEndpointException(code, response.statusCode);
    }
    try {
      return _object(jsonDecode(response.body));
    } on FormatException {
      throw _tokenResponseFailure(
        response,
        'ChatGPT 서버의 응답을 해석하지 못했습니다. 다시 시도해주세요.',
        'token_response_decode',
      );
    } on TypeError {
      throw _tokenResponseFailure(
        response,
        'ChatGPT 서버의 응답 형식이 올바르지 않습니다. 다시 시도해주세요.',
        'token_response_shape',
      );
    } catch (_) {
      throw _tokenResponseFailure(
        response,
        'ChatGPT 연결 응답을 처리하지 못했습니다. 다시 시도해주세요.',
        'token_unexpected',
      );
    }
  }

  ChatGptAuthException _tokenResponseFailure(
    http.Response response,
    String message,
    String code,
  ) {
    final mediaType = response.headers['content-type']
        ?.split(';')
        .first
        .trim()
        .toLowerCase();
    final content = switch (mediaType) {
      'application/json' => 'json',
      'text/html' || 'application/xhtml+xml' => 'html',
      _ => 'other',
    };
    // Only a fixed category is logged, never a remote header or body.
    debugPrint('[ChatGPT OAuth] token_response status=200 content=$content');
    return _authFailure(message, code);
  }

  Future<Map<String, dynamic>> _validateIdToken(
    String token, {
    required String clientId,
    String? nonce,
    String? expectedSubject,
  }) async {
    var stage = 'discovery';
    try {
      final discovery = await _loadDiscovery();
      stage = 'jwks_fetch';
      final response = await _send(_trustedAuthUri(discovery['jwks_uri']));
      if (response.statusCode != 200) {
        throw _authFailure(
          'ChatGPT 로그인 검증 키를 불러오지 못했습니다. 잠시 후 다시 시도해주세요.',
          'jwks_http_${response.statusCode}',
        );
      }
      stage = 'jwks_format';
      final store = JsonWebKeyStore()
        ..addKeySet(JsonWebKeySet.fromJson(_object(jsonDecode(response.body))));
      stage = 'id_signature';
      final signature = JsonWebSignature.fromCompactSerialization(token);
      final payload = await signature.getPayload(
        store,
        allowedAlgorithms: ['RS256', 'ES256'],
      );
      stage = 'id_claims_format';
      final claims = _object(payload.jsonContent);
      final audience = claims['aud'];
      final correctAudience =
          audience == clientId ||
          (audience is List && audience.contains(clientId));
      final expires = claims['exp'];
      final subject = _requiredString(claims['sub']);
      final nowSeconds = _now().toUtc().millisecondsSinceEpoch ~/ 1000;
      String? failure;
      if (claims['iss'] != _issuer) {
        failure = 'id_issuer';
      } else if (!correctAudience) {
        failure = 'id_audience';
      } else if (expires is! num || expires <= nowSeconds) {
        failure = 'id_expired';
      } else if (claims['nbf'] is num &&
          (claims['nbf'] as num) > nowSeconds + 30) {
        failure = 'id_not_yet_valid';
      } else if (nonce != null && claims['nonce'] != nonce) {
        failure = 'id_nonce';
      } else if (expectedSubject != null && subject != expectedSubject) {
        failure = 'id_subject';
      } else if ((audience is List &&
              audience.length > 1 &&
              claims['azp'] != clientId) ||
          (claims['azp'] != null && claims['azp'] != clientId)) {
        failure = 'id_authorized_party';
      }
      if (failure != null) {
        throw _authFailure(
          failure == 'id_expired' || failure == 'id_not_yet_valid'
              ? 'ChatGPT 로그인 시간 검증에 실패했습니다. 휴대폰 시간을 확인하고 다시 로그인해주세요.'
              : 'ChatGPT 로그인 정보를 검증하지 못했습니다. 다시 로그인해주세요.',
          failure,
        );
      }
      return claims;
    } on ChatGptAuthException {
      rethrow;
    } catch (_) {
      throw _authFailure('ChatGPT 로그인 정보를 검증하지 못했습니다. 다시 로그인해주세요.', stage);
    }
  }

  Future<Map<String, dynamic>> _loadDiscovery() async {
    final cached = _discovery;
    if (cached != null) return cached;
    final response = await _send(_discoveryUri);
    if (response.statusCode != 200) {
      throw _authFailure(
        'ChatGPT 인증 설정을 불러오지 못했습니다. 잠시 후 다시 시도해주세요.',
        'discovery_http_${response.statusCode}',
      );
    }
    final data = _object(jsonDecode(response.body));
    if (data['issuer'] != _issuer) {
      throw _authFailure('ChatGPT 인증 설정을 검증하지 못했습니다.', 'discovery_issuer');
    }
    try {
      _trustedAuthUri(data['jwks_uri']);
    } catch (_) {
      throw _authFailure('ChatGPT 인증 설정을 검증하지 못했습니다.', 'discovery_jwks_uri');
    }
    return _discovery = data;
  }

  Uri _trustedAuthUri(dynamic value) {
    final uri = Uri.parse(_requiredString(value));
    if (uri.scheme != 'https' ||
        uri.host != 'auth.openai.com' ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      throw const FormatException();
    }
    return uri;
  }

  Future<http.Response> _send(Uri uri, {Map<String, String>? fields}) async {
    final request = http.Request(fields == null ? 'GET' : 'POST', uri)
      ..followRedirects = false
      ..headers['Accept'] = 'application/json';
    if (fields != null) request.bodyFields = fields;
    final streamed = await _http
        .send(request)
        .timeout(const Duration(seconds: 20));
    return http.Response.fromStream(
      streamed,
    ).timeout(const Duration(seconds: 20));
  }

  Future<void> _persist({int? expectedGeneration}) {
    final snapshot = jsonEncode({
      'host_id': _hostId,
      'client_id': _clientId,
      'subject': _subject,
      'email': _email,
      'selected_model': _selectedModel,
      'enabled': _enabled,
      'sign_in_pending': _signInPending,
      if (_lastErrorCode != null) 'last_error_code': _lastErrorCode,
      if (_tokens != null) 'tokens': _tokens!.toStorage(),
    });
    final operation = _writes.then((_) async {
      if (expectedGeneration != null && expectedGeneration != _generation) {
        return;
      }
      try {
        await _keyStore.save(name: storageKey, value: snapshot);
      } catch (_) {
        throw const ChatGptAuthException('ChatGPT 연결 정보를 안전하게 저장하지 못했습니다.');
      }
    });
    _writes = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }

  void _checkAttempt(_SignInAttempt attempt) {
    if (attempt.cancelled || !identical(_attempt, attempt) || _disposed) {
      throw const ChatGptAuthException('ChatGPT 로그인이 취소되었습니다.');
    }
  }

  String _randomString([int length = 32]) =>
      _base64Url(List<int>.generate(length, (_) => _random.nextInt(256)));

  String _newHostId() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return 'urn:uuid:${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    cancelSignIn();
    if (_ownsHttp) _http.close();
    super.dispose();
  }
}

class _SignInAttempt {
  _SignInAttempt({
    required this.state,
    required this.nonce,
    required this.verifier,
    this.clientId,
    this.subject,
  }) {
    unawaited(callback.future.then<void>((_) {}, onError: (Object _) {}));
  }
  final String state;
  final String nonce;
  final String verifier;
  final String? clientId;
  final String? subject;
  final Completer<Uri> callback = Completer<Uri>();
  final Completer<void> stopped = Completer<void>();
  bool cancelled = false;

  void cancel() {
    cancelled = true;
    if (!stopped.isCompleted) stopped.complete();
  }
}

class _Tokens {
  _Tokens({
    required this.accessToken,
    required this.refreshToken,
    required this.idToken,
    required this.expiresAt,
    required this.scopes,
    this.earliestRefreshAt,
  });
  final String accessToken;
  final String refreshToken;
  final String idToken;
  final DateTime expiresAt;
  final DateTime? earliestRefreshAt;
  final Set<String> scopes;
  bool get hasPlanPermission =>
      scopes.contains('chatgpt.tokens.use.direct') &&
      scopes.contains('resource.invoke');

  factory _Tokens.fromResponse(
    Map<String, dynamic> data,
    DateTime now, {
    _Tokens? previous,
  }) {
    final expiresIn = data['expires_in'];
    if (data['token_type'] is! String ||
        (data['token_type'] as String).toLowerCase() != 'bearer' ||
        expiresIn is! num ||
        expiresIn <= 0) {
      throw const FormatException();
    }
    final scope = _optionalString(data['scope']);
    if (scope == null && previous == null) throw const FormatException();
    return _Tokens(
      accessToken: _requiredString(data['access_token']),
      refreshToken: _requiredString(data['refresh_token']),
      idToken:
          _optionalString(data['id_token']) ??
          previous?.idToken ??
          (throw const FormatException()),
      expiresAt: now.toUtc().add(Duration(seconds: expiresIn.toInt())),
      earliestRefreshAt: _parseRefreshTime(data['earliest_refresh_at']),
      scopes: scope?.split(RegExp(r'\s+')).toSet() ?? previous!.scopes,
    );
  }

  factory _Tokens.fromStorage(Map<String, dynamic> data) => _Tokens(
    accessToken: _requiredString(data['access_token']),
    refreshToken: _requiredString(data['refresh_token']),
    idToken: _requiredString(data['id_token']),
    expiresAt: DateTime.parse(_requiredString(data['expires_at'])).toUtc(),
    earliestRefreshAt: _parseRefreshTime(data['earliest_refresh_at']),
    scopes: (data['scopes'] as List).cast<String>().toSet(),
  );

  Map<String, dynamic> toStorage() => {
    'access_token': accessToken,
    'refresh_token': refreshToken,
    'id_token': idToken,
    'expires_at': expiresAt.toIso8601String(),
    if (earliestRefreshAt != null)
      'earliest_refresh_at': earliestRefreshAt!.toIso8601String(),
    'scopes': scopes.toList(),
  };

  static DateTime? _parseRefreshTime(dynamic value) {
    if (value == null) return null;
    if (value is num) {
      return DateTime.fromMillisecondsSinceEpoch(
        value.toInt() * 1000,
        isUtc: true,
      );
    }
    if (value is String) return DateTime.tryParse(value)?.toUtc();
    return null;
  }
}

class _TokenEndpointException implements Exception {
  _TokenEndpointException(String? rawCode, this.status)
    : code = _knownCodes.contains(rawCode) ? rawCode! : 'unknown_oauth_error';
  final String code;
  final int status;
  static const _knownCodes = {
    'invalid_grant',
    'invalid_refresh_token',
    'token_expired',
    'refresh_token_expired',
    'refresh_token_invalidated',
    'refresh_token_reused',
    'invalid_client',
    'invalid_request',
    'invalid_scope',
    'unauthorized_client',
    'unsupported_grant_type',
    'access_denied',
    'server_error',
    'temporarily_unavailable',
  };
  String get diagnosticCode => 'token_http_${status}_$code';
  bool get invalidatesSession => const {
    'invalid_grant',
    'invalid_refresh_token',
    'token_expired',
    'refresh_token_expired',
    'refresh_token_invalidated',
    'refresh_token_reused',
  }.contains(code);
}

bool _isSafeDiagnosticCode(String? code) {
  if (code == null) return false;
  if (const {
    'interrupted_login',
    'signin_unknown',
    'token_socket',
    'token_tls',
    'token_transport',
    'token_http_transport',
    'token_unexpected',
    'token_response_decode',
    'token_response_shape',
    'callback_access_denied',
    'callback_oauth_error',
    'discovery',
    'discovery_issuer',
    'discovery_jwks_uri',
    'jwks_fetch',
    'jwks_format',
    'id_signature',
    'id_claims_format',
    'id_issuer',
    'id_audience',
    'id_expired',
    'id_not_yet_valid',
    'id_nonce',
    'id_subject',
    'id_authorized_party',
  }.contains(code)) {
    return true;
  }
  if (RegExp(
    r'^(signin|timeout)_(callback_listener|browser_launch|callback|client_registration|app_resume|token_exchange|id_token|token_response|credential_storage|plan_permission)$',
  ).hasMatch(code)) {
    return true;
  }
  if (RegExp(r'^(discovery|jwks)_http_[1-5][0-9]{2}$').hasMatch(code)) {
    return true;
  }
  final token = RegExp(
    r'^token_http_[1-5][0-9]{2}_([a-z_]+)$',
  ).firstMatch(code);
  return token != null &&
      (token.group(1) == 'unknown_oauth_error' ||
          _TokenEndpointException._knownCodes.contains(token.group(1)));
}

String _base64Url(List<int> bytes) =>
    base64UrlEncode(bytes).replaceAll('=', '');
String? _optionalString(dynamic value) =>
    value is String && value.isNotEmpty ? value : null;
String _requiredString(dynamic value) =>
    _optionalString(value) ?? (throw const FormatException());
Map<String, dynamic> _object(dynamic value) =>
    Map<String, dynamic>.from(value as Map);
