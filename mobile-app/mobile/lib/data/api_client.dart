import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:lifestyle_mobile/core/archive/archive_cancellation.dart';
import 'package:lifestyle_mobile/core/archive/archive_verifier.dart';
import 'package:lifestyle_mobile/features/auth/state/auth_provider.dart';
import 'package:lifestyle_mobile/l10n/app_localizations.dart';

import 'package:http/http.dart' as http;

import 'session_tokens.dart';
import 'token_store.dart';
import 'managed_stream_forwarder.dart';

part 'managed_api_event_stream.dart';

/// Cap for ordinary JSON API responses (audit C-17).
const maxJsonResponseBytes = 8 * 1024 * 1024;

// Debug-only observation of the actual shared-flight wait. No credentials or
// request data are exposed, and this does not add a public API symbol.
void _notifyRefreshFlightWaitForTest() {
  assert(() {
    final callback = Zone.current['livora.test.refreshFlightWait'];
    if (callback is void Function()) callback();
    return true;
  }());
}

class ApiException implements Exception {
  const ApiException({
    required this.statusCode,
    required this.code,
    required this.message,
    this.requestId,
  });

  final int statusCode;
  final String code;
  final String message;
  final String? requestId;

  bool get isAuthenticationFailure =>
      statusCode == 401 &&
      (code == 'INVALID_REFRESH_TOKEN' || code == 'UNAUTHENTICATED');

  @override
  String toString() => message;
}

/// Thin REST transport for the native client. It handles the server's error
/// envelope and refreshes a session only for an explicit TOKEN_EXPIRED error.
class ApiClient {
  ApiClient({
    required Uri baseUri,
    required TokenStore tokenStore,
    http.Client? httpClient,
    http.Client Function()? archiveClientFactory,
    http.Client Function()? eventStreamClientFactory,
  })  : _baseUri = baseUri.replace(
          path: baseUri.path.endsWith('/') ? baseUri.path : '${baseUri.path}/',
        ),
        _tokenStore = tokenStore,
        _httpClient = httpClient ?? http.Client(),
        _archiveClientFactory = archiveClientFactory ?? http.Client.new,
        _eventStreamClientFactory = eventStreamClientFactory ?? http.Client.new;

  final Uri _baseUri;
  final TokenStore _tokenStore;
  final http.Client _httpClient;
  final http.Client Function() _archiveClientFactory;
  final http.Client Function() _eventStreamClientFactory;
  Future<void>? _refreshFlight;

  // Only this client's completed rotations prove a token belongs to the same
  // retry chain. Never replay a request merely because storage has a new token:
  // it could belong to a different account. This is not a cross-engine fence.
  final Map<String, String> _rotationSuccessors = <String, String>{};
  static const int _maxRotationHistory = 16;
  int _sessionGeneration = 0;

  /// Invalidate pending retry/refresh work when an identity transition starts.
  /// A secure-storage write already in progress cannot be atomically cancelled.
  void invalidateSessionRetries() {
    _sessionGeneration++;
    _rotationSuccessors.clear();
  }

  /// A generation fence shared by authentication and credential storage.
  bool Function() captureCredentialGeneration() {
    final generation = _sessionGeneration;
    return () => generation == _sessionGeneration;
  }

  void _checkSessionGeneration(int generation) {
    if (generation != _sessionGeneration) throw _sessionChanged;
  }

  void _checkBoundSession(bool Function()? isCurrent) {
    if (isCurrent != null && !isCurrent()) throw _sessionChanged;
  }

  bool Function() _credentialGuard(int generation, bool Function()? session) =>
      () => generation == _sessionGeneration && (session == null || session());

  Future<SessionTokens?> _readCredentials(int generation,
      [bool Function()? session]) async {
    final store = _tokenStore;
    if (store is SessionBoundTokenStore) {
      try {
        return await store
            .readForSession(_credentialGuard(generation, session));
      } on StaleCredentialOperation {
        throw _sessionChanged;
      }
    }
    if (session != null) throw _sessionChanged;
    return store.read();
  }

  Future<bool> _replaceCredentialsIfCurrent(
      SessionTokens expected,
      SessionTokens replacement,
      int generation,
      bool Function()? session) async {
    final store = _tokenStore;
    if (store is! SessionBoundTokenStore) throw _sessionChanged;
    try {
      return await store.replaceIfMatches(
          expected, replacement, _credentialGuard(generation, session));
    } on StaleCredentialOperation {
      throw _sessionChanged;
    }
  }

  Future<bool> _clearCredentialsIfCurrent(
      SessionTokens expected, int generation, bool Function()? session) async {
    final store = _tokenStore;
    if (store is! SessionBoundTokenStore) throw _sessionChanged;
    try {
      return await store.clearIfMatches(
          expected, _credentialGuard(generation, session));
    } on StaleCredentialOperation {
      throw _sessionChanged;
    }
  }

  bool _sameTokenPair(SessionTokens? a, SessionTokens b) =>
      a != null &&
      a.accessToken == b.accessToken &&
      a.refreshToken == b.refreshToken;

  bool _isRotationSuccessor(String previous, String current) {
    var token = previous;
    for (var i = 0; i < _maxRotationHistory; i++) {
      final next = _rotationSuccessors[token];
      if (next == null || next == token) return false;
      if (next == current) return true;
      token = next;
    }
    return false;
  }

  static const _sessionChanged = ApiException(
    statusCode: 401,
    code: 'SESSION_CHANGED',
    message: 'Your session changed. Please retry after signing in.',
  );

  void close() {
    invalidateSessionRetries();
    _httpClient.close();
  }

  Future<Object?> get(
    String path, {
    Map<String, String>? query,
    bool authenticated = true,
  }) =>
      request('GET', path, query: query, authenticated: authenticated);

  Future<Object?> post(
    String path, {
    Object? body,
    Map<String, String>? headers,
    bool authenticated = true,
  }) =>
      request(
        'POST',
        path,
        body: body,
        headers: headers,
        authenticated: authenticated,
      );

  Future<Object?> put(
    String path, {
    Object? body,
    bool authenticated = true,
  }) =>
      request('PUT', path, body: body, authenticated: authenticated);

  Future<Object?> patch(
    String path, {
    Object? body,
    bool authenticated = true,
  }) =>
      request('PATCH', path, body: body, authenticated: authenticated);

  Future<Object?> delete(
    String path, {
    Object? body,
    bool authenticated = true,
  }) =>
      request('DELETE', path, body: body, authenticated: authenticated);

  Future<Object?> request(
    String method,
    String path, {
    Object? body,
    Map<String, String>? query,
    Map<String, String>? headers,
    bool authenticated = true,
    bool Function()? sessionIsCurrent,
  }) async {
    void checkSession() {
      if (sessionIsCurrent != null && !sessionIsCurrent()) {
        throw _sessionChanged;
      }
    }

    checkSession();
    final uri = _uri(path, query);
    final generation = _sessionGeneration;
    final initialTokens = authenticated
        ? await _readCredentials(generation, sessionIsCurrent)
        : null;
    if (authenticated) _checkSessionGeneration(generation);
    checkSession();
    var response = await _send(
      method,
      uri,
      body,
      initialTokens?.accessToken,
      headers: headers,
    );
    // Do not deliver a response from an earlier identity transition to the UI.
    // The server may already have acted on the request.
    if (authenticated) _checkSessionGeneration(generation);
    checkSession();
    var exception = _exceptionFor(response);

    if (authenticated &&
        initialTokens != null &&
        exception?.statusCode == 401 &&
        exception?.code == 'TOKEN_EXPIRED') {
      _checkSessionGeneration(generation);
      checkSession();
      await _refreshAfterExpiry(initialTokens, generation, sessionIsCurrent);
      final refreshedTokens =
          await _readCredentials(generation, sessionIsCurrent);
      _checkSessionGeneration(generation);
      checkSession();
      if (refreshedTokens == null) {
        throw const ApiException(
          statusCode: 401,
          code: 'INVALID_REFRESH_TOKEN',
          message: 'Your session has expired. Please sign in again.',
        );
      }
      if (!_isRotationSuccessor(
        initialTokens.accessToken,
        refreshedTokens.accessToken,
      )) {
        throw _sessionChanged;
      }
      response = await _send(
        method,
        uri,
        body,
        refreshedTokens.accessToken,
        headers: headers,
      );
      _checkSessionGeneration(generation);
      checkSession();
      exception = _exceptionFor(response);
    }

    if (exception != null) throw exception;
    return _decodeSuccess(response);
  }

  /// Dedicated streaming connection. Refresh only an explicit pre-body TOKEN_EXPIRED,
  /// once; never replay a partial archive or a lost/uncertain response.
  Stream<List<int>> streamAccountArchive(
      String password, ArchiveCancellation cancel,
      {required AuthSessionContext session}) async* {
    void checkSession() {
      if (!session.isCurrent) throw _sessionChanged;
    }

    cancel.check();
    checkSession();
    final client = _archiveClientFactory();
    final generation = _sessionGeneration;
    var closed = false;
    void close() {
      if (!closed) {
        closed = true;
        client.close();
      }
    }

    unawaited(cancel.whenCancelled.then((_) => close()));
    final deadline = Timer(const Duration(seconds: 90), cancel.cancel);
    try {
      var tokens = await cancel
          .bind(_readCredentials(generation, () => session.isCurrent));
      _checkSessionGeneration(generation);
      checkSession();
      for (var attempt = 0; attempt < 2; attempt++) {
        cancel.check();
        _checkSessionGeneration(generation);
        checkSession();
        final currentTokens = tokens;
        if (currentTokens == null) {
          throw const ApiException(
              statusCode: 401,
              code: 'UNAUTHENTICATED',
              message: 'Sign in again before exporting.');
        }
        final request =
            http.Request('POST', _uri('users/me/export/archive', null))
              ..followRedirects = false
              ..maxRedirects = 0;
        request.headers.addAll({
          'accept': 'application/x-ndjson',
          'content-type': 'application/json; charset=utf-8',
          'authorization': 'Bearer ${currentTokens.accessToken}'
        });
        request.body = jsonEncode({'currentPassword': password});
        final response = await cancel
            .bind(client.send(request).timeout(const Duration(seconds: 30)));
        _checkSessionGeneration(generation);
        checkSession();
        if (response.statusCode != 200) {
          // Error bodies are also bounded; do not use Response.fromStream or log raw bodies.
          final body = BytesBuilder(copy: false);
          await for (final chunk
              in response.stream.timeout(const Duration(seconds: 15))) {
            cancel.check();
            checkSession();
            if (body.length + chunk.length > 64 * 1024) {
              throw const ArchiveException();
            }
            body.add(chunk);
          }
          var code = 'ARCHIVE_UNAVAILABLE';
          try {
            final error = jsonDecode(utf8.decode(body.takeBytes()));
            if (error is Map<String, dynamic> &&
                error['error'] is Map<String, dynamic>) {
              final candidate =
                  (error['error'] as Map<String, dynamic>)['code'];
              if (candidate == 'TOKEN_EXPIRED') code = 'TOKEN_EXPIRED';
            }
          } on FormatException {/* Never surface provider content. */}
          if (response.statusCode == 401 &&
              code == 'TOKEN_EXPIRED' &&
              attempt == 0) {
            _checkSessionGeneration(generation);
            checkSession();
            await cancel.bind(_refreshAfterExpiry(
                currentTokens, generation, () => session.isCurrent));
            tokens = await cancel
                .bind(_readCredentials(generation, () => session.isCurrent));
            _checkSessionGeneration(generation);
            checkSession();
            if (tokens == null ||
                !_isRotationSuccessor(
                    currentTokens.accessToken, tokens.accessToken)) {
              throw _sessionChanged;
            }
            continue;
          }
          throw ApiException(
              statusCode: response.statusCode,
              code: code,
              message:
                  'The archive could not be downloaded. Verify your session and password, then retry.');
        }
        if (response.headers['content-type']
                ?.split(';')
                .first
                .trim()
                .toLowerCase() !=
            'application/x-ndjson') {
          throw const ArchiveException();
        }
        await for (final chunk
            in response.stream.timeout(const Duration(seconds: 15))) {
          cancel.check();
          _checkSessionGeneration(generation);
          checkSession();
          // Bound codec/verifier input even if a transport yields a larger buffer.
          for (var start = 0; start < chunk.length; start += 32 * 1024) {
            cancel.check();
            checkSession();
            final end = start + 32 * 1024 < chunk.length
                ? start + 32 * 1024
                : chunk.length;
            yield chunk.sublist(start, end);
          }
        }
        cancel.check();
        checkSession();
        return;
      }
      throw const ArchiveException();
    } on ApiException {
      rethrow;
    } on Object {
      throw const ArchiveException();
    } finally {
      deadline.cancel();
      close();
    }
  }

  /// Authenticated Server-Sent Events POST. Yields each event's joined
  /// `data:` payload in arrival order. Refreshes the session exactly once
  /// for an explicit pre-body TOKEN_EXPIRED (the request is only replayed
  /// before any event has been delivered); a partially delivered stream is
  /// never replayed. Errors use the same [ApiException] contract as
  /// [request], with error bodies bounded to 64 KB.
  Stream<String> postEventStream(
    String path, {
    Object? body,
    Duration timeout = const Duration(seconds: 60),
    bool Function()? sessionIsCurrent,
  }) {
    return managedForward<String>(
        () => ManagedApiEventStream((operation) async {
              void checkSession() {
                operation.checkCancelled();
                if (sessionIsCurrent != null && !sessionIsCurrent()) {
                  throw _sessionChanged;
                }
              }

              checkSession();
              final client = _eventStreamClientFactory();
              operation.ownClient(client);
              final generation = _sessionGeneration;
              var tokens = await _readCredentials(generation, sessionIsCurrent);
              operation.checkCancelled();
              _checkSessionGeneration(generation);
              checkSession();
              for (var attempt = 0; attempt < 2; attempt++) {
                operation.checkCancelled();
                _checkSessionGeneration(generation);
                checkSession();
                final currentTokens = tokens;
                if (currentTokens == null) {
                  throw const ApiException(
                    statusCode: 401,
                    code: 'UNAUTHENTICATED',
                    message: 'Your session has expired. Please sign in again.',
                  );
                }
                final request = http.Request('POST', _uri(path, null))
                  ..followRedirects = false
                  ..maxRedirects = 0;
                request.headers.addAll({
                  'accept': 'text/event-stream',
                  'content-type': 'application/json; charset=utf-8',
                  'authorization': 'Bearer ${currentTokens.accessToken}',
                });
                if (body != null) request.body = jsonEncode(body);
                final streamed = await operation.send(client, request, timeout);
                operation.checkCancelled();
                _checkSessionGeneration(generation);
                checkSession();
                if (streamed.statusCode != 200) {
                  final bytes = BytesBuilder(copy: false);
                  await operation.consume<List<int>>(
                      streamed.stream.timeout(timeout), (chunk) {
                    if (bytes.length + chunk.length > 64 * 1024) return false;
                    bytes.add(chunk);
                    return true;
                  });
                  operation.checkCancelled();
                  final errorResponse = http.Response.bytes(
                    bytes.takeBytes(),
                    streamed.statusCode,
                    headers: streamed.headers,
                  );
                  final exception = _exceptionFor(errorResponse) ??
                      ApiException(
                        statusCode: streamed.statusCode,
                        code: 'HTTP_ERROR',
                        message:
                            'The request could not be completed (${streamed.statusCode}).',
                      );
                  if (exception.statusCode == 401 &&
                      exception.code == 'TOKEN_EXPIRED' &&
                      attempt == 0) {
                    _checkSessionGeneration(generation);
                    checkSession();
                    await _refreshAfterExpiry(currentTokens, generation,
                        sessionIsCurrent, operation.checkCancelled);
                    operation.checkCancelled();
                    tokens =
                        await _readCredentials(generation, sessionIsCurrent);
                    operation.checkCancelled();
                    _checkSessionGeneration(generation);
                    checkSession();
                    if (tokens == null ||
                        !_isRotationSuccessor(
                            currentTokens.accessToken, tokens.accessToken)) {
                      throw _sessionChanged;
                    }
                    continue;
                  }
                  throw exception;
                }
                final contentType =
                    streamed.headers['content-type']?.toLowerCase() ?? '';
                if (!contentType.startsWith('text/event-stream')) {
                  throw const ApiException(
                    statusCode: 502,
                    code: 'INVALID_API_RESPONSE',
                    message: 'The server returned an invalid response.',
                  );
                }
                final dataLines = <String>[];
                await operation.consume<String>(
                  streamed.stream
                      .timeout(timeout)
                      .transform(utf8.decoder)
                      .transform(const LineSplitter()),
                  (line) {
                    _checkSessionGeneration(generation);
                    checkSession();
                    if (line.isEmpty) {
                      if (dataLines.isNotEmpty) {
                        final payload = dataLines.join('\n');
                        dataLines.clear();
                        operation.emit(payload);
                      }
                    } else if (line.startsWith('data:')) {
                      var data = line.substring(5);
                      if (data.startsWith(' ')) data = data.substring(1);
                      dataLines.add(data);
                    }
                    return true;
                  },
                );
                if (dataLines.isNotEmpty) {
                  _checkSessionGeneration(generation);
                  checkSession();
                  operation.emit(dataLines.join('\n'));
                }
                return;
              }
              throw const ApiException(
                statusCode: 401,
                code: 'INVALID_REFRESH_TOKEN',
                message: 'Your session has expired. Please sign in again.',
              );
            }).stream);
  }

  /// Restores a stored session during app start. When the access token is
  /// still unexpired the stored pair is reused as-is and no rotation is
  /// performed (G3): rotating on every cold start needlessly consumes the
  /// single-use refresh token, so any transient failure during that
  /// rotation used to risk the whole session. Only an expired (or
  /// imminently expiring) access token rotates. A single request must
  /// consume each refresh token because the backend intentionally has no
  /// grace window and revokes a session on token reuse.
  Future<SessionTokens?> restoreSession() async {
    final generation = _sessionGeneration;
    final valid = _credentialGuard(generation, null);
    final current = await _readCredentials(generation, valid);
    _checkSessionGeneration(generation);
    if (current == null) return null;
    // Small leeway so a token expiring mid-restore is rotated now rather
    // than failing the first authenticated request.
    final usableUntil =
        DateTime.now().toUtc().add(const Duration(seconds: 30));
    if (current.accessTokenExpiresAt.toUtc().isAfter(usableUntil)) {
      return current;
    }
    await _ensureRefresh(current, generation, valid);
    final restored = await _readCredentials(generation, valid);
    _checkSessionGeneration(generation);
    return restored;
  }

  Future<void> _refreshAfterExpiry(SessionTokens tokensUsed, int generation,
      [bool Function()? sessionIsCurrent,
      void Function()? beforeNewRotation]) async {
    _checkBoundSession(sessionIsCurrent);
    _checkSessionGeneration(generation);
    final stored = await _readCredentials(generation, sessionIsCurrent);
    _checkSessionGeneration(generation);
    _checkBoundSession(sessionIsCurrent);
    if (stored == null) {
      throw const ApiException(
        statusCode: 401,
        code: 'INVALID_REFRESH_TOKEN',
        message: 'Your session has expired. Please sign in again.',
      );
    }
    // Another request may already have completed a rotation while this 401 was
    // in flight. Reuse its new access token; never submit its refresh token a
    // second time.
    if (stored.accessToken != tokensUsed.accessToken) {
      if (!_isRotationSuccessor(tokensUsed.accessToken, stored.accessToken)) {
        throw _sessionChanged;
      }
      return;
    }
    if (!_sameTokenPair(stored, tokensUsed)) throw _sessionChanged;
    beforeNewRotation?.call();
    await _ensureRefresh(
        stored, generation, sessionIsCurrent, beforeNewRotation);
  }

  Future<void> _ensureRefresh(SessionTokens current, int generation,
      [bool Function()? sessionIsCurrent,
      void Function()? beforeNewRotation]) async {
    // A refresh must never submit an opaque token unless persistence and
    // cleanup can be conditionally coordinated by the credential store.
    if (_tokenStore is! SessionBoundTokenStore) throw _sessionChanged;
    _checkBoundSession(sessionIsCurrent);
    _checkSessionGeneration(generation);
    final inFlight = _refreshFlight;
    if (inFlight != null) {
      _notifyRefreshFlightWaitForTest();
      await inFlight;
      _checkSessionGeneration(generation);
      _checkBoundSession(sessionIsCurrent);
      return;
    }

    final latest = await _readCredentials(generation, sessionIsCurrent);
    _checkSessionGeneration(generation);
    _checkBoundSession(sessionIsCurrent);
    if (latest == null) {
      throw const ApiException(
        statusCode: 401,
        code: 'INVALID_REFRESH_TOKEN',
        message: 'Your session has expired. Please sign in again.',
      );
    }
    if (latest.accessToken != current.accessToken) {
      if (!_isRotationSuccessor(current.accessToken, latest.accessToken)) {
        throw _sessionChanged;
      }
      return;
    }

    if (!_sameTokenPair(latest, current)) throw _sessionChanged;

    final existingFlight = _refreshFlight;
    if (existingFlight != null) {
      _notifyRefreshFlightWaitForTest();
      await existingFlight;
      _checkSessionGeneration(generation);
      _checkBoundSession(sessionIsCurrent);
      return;
    }

    beforeNewRotation?.call();
    final flight = _rotate(latest, generation, sessionIsCurrent);
    _refreshFlight = flight;
    try {
      await flight;
    } finally {
      if (identical(_refreshFlight, flight)) _refreshFlight = null;
    }
  }

  Future<void> _rotate(SessionTokens current, int generation,
      [bool Function()? sessionIsCurrent]) async {
    try {
      _checkBoundSession(sessionIsCurrent);
      _checkSessionGeneration(generation);
      final response = await _send(
          'POST',
          _uri('auth/refresh', null),
          {
            'refreshToken': current.refreshToken,
          },
          null);
      _checkBoundSession(sessionIsCurrent);
      _checkSessionGeneration(generation);
      final error = _exceptionFor(response);
      if (error != null) throw error;
      final decoded = _decodeSuccess(response);
      final data = _asMap(decoded, 'token response');
      final tokenData = data['tokens'] is Map<String, dynamic>
          ? data['tokens'] as Map<String, dynamic>
          : data;
      final rotated = SessionTokens.fromJson(tokenData);
      _checkSessionGeneration(generation);
      _checkBoundSession(sessionIsCurrent);
      final replaced = await _replaceCredentialsIfCurrent(
          current, rotated, generation, sessionIsCurrent);
      if (!replaced) throw _sessionChanged;
      // The write may already have completed when a transition begins. This
      // check avoids publishing a retry lineage, but is not atomic storage CAS.
      _checkSessionGeneration(generation);
      _checkBoundSession(sessionIsCurrent);
      _rotationSuccessors[current.accessToken] = rotated.accessToken;
      while (_rotationSuccessors.length > _maxRotationHistory) {
        _rotationSuccessors.remove(_rotationSuccessors.keys.first);
      }
    } catch (error) {
      // Clear the stored pair only on a definitive rejection: 401
      // INVALID_REFRESH_TOKEN proves the server will never accept this
      // refresh token again. Transient failures (429, 5xx) keep the pair
      // so a later attempt can retry the same rotation (G3).
      //
      // Ambiguous network failures also keep the pair, which is a
      // deliberate tradeoff: if the server committed the rotation but the
      // response was lost, retrying the old token trips strict reuse
      // detection and the session is revoked server-side — but that retry
      // then returns the definitive 401 above and clears locally. The
      // alternative (clearing on any ambiguity) logs the user out on
      // every flaky connection during rotation, which is far more common
      // than a lost-but-committed rotation response.
      if (generation == _sessionGeneration &&
          (sessionIsCurrent == null || sessionIsCurrent()) &&
          error is ApiException &&
          error.statusCode == 401 &&
          error.code == 'INVALID_REFRESH_TOKEN') {
        await _clearCredentialsIfCurrent(current, generation, sessionIsCurrent);
      }
      if (error is ApiException) rethrow;
      throw const ApiException(
        statusCode: 0,
        code: 'NETWORK_ERROR',
        message: 'Could not renew your session. Please sign in again.',
      );
    }
  }

  Future<http.Response> _send(
    String method,
    Uri uri,
    Object? body,
    String? accessToken, {
    Map<String, String>? headers,
  }) async {
    final request = http.Request(method, uri)
      ..followRedirects = false
      ..maxRedirects = 0;
    request.headers['accept'] = 'application/json';
    if (headers != null) {
      request.headers.addAll(headers);
    }
    if (body != null) {
      request.headers['content-type'] = 'application/json; charset=utf-8';
      request.body = jsonEncode(body);
    }
    if (accessToken != null) {
      request.headers['authorization'] = 'Bearer $accessToken';
    }

    try {
      final streamed =
          await _httpClient.send(request).timeout(const Duration(seconds: 30));
      // Bounded read (audit C-17): a compromised/MITM server must not OOM
      // the client with an unbounded JSON body. Archive download has its
      // own larger cap in archive_verifier.
      final bodyBytes = BytesBuilder(copy: false);
      await for (final chunk in streamed.stream) {
        bodyBytes.add(chunk);
        if (bodyBytes.length > maxJsonResponseBytes) {
          throw const ApiException(
            statusCode: 502,
            code: 'RESPONSE_TOO_LARGE',
            message: 'The API returned an unexpectedly large response.',
          );
        }
      }
      final response = http.Response.bytes(
        bodyBytes.takeBytes(),
        streamed.statusCode,
        headers: streamed.headers,
        request: streamed.request,
        reasonPhrase: streamed.reasonPhrase,
      );
      if (response.statusCode >= 300 && response.statusCode < 400) {
        throw const ApiException(
          statusCode: 502,
          code: 'UNEXPECTED_REDIRECT',
          message: 'The API returned an unexpected redirect.',
        );
      }
      return response;
    } on ApiException {
      rethrow;
    } on Exception {
      throw const ApiException(
        statusCode: 0,
        code: 'NETWORK_ERROR',
        message:
            'Could not connect to Livora. Check your connection and try again.',
      );
    }
  }

  Uri _uri(String path, Map<String, String>? query) {
    final normalizedPath = path.startsWith('/') ? path.substring(1) : path;
    final uri = _baseUri.resolve(normalizedPath);
    return query == null ? uri : uri.replace(queryParameters: query);
  }

  ApiException? _exceptionFor(http.Response response) {
    if (response.statusCode < 400) return null;
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) {
        final error = decoded['error'] is Map<String, dynamic>
            ? decoded['error'] as Map<String, dynamic>
            : decoded;
        return ApiException(
          statusCode: response.statusCode,
          code:
              error['code'] is String ? error['code'] as String : 'HTTP_ERROR',
          message: error['message'] is String
              ? error['message'] as String
              : 'The request could not be completed.',
          requestId: error['requestId'] is String
              ? error['requestId'] as String
              : null,
        );
      }
    } on FormatException {
      // Use a safe generic message if the server didn't return JSON.
    }
    return ApiException(
      statusCode: response.statusCode,
      code: 'HTTP_ERROR',
      message: 'The request could not be completed (${response.statusCode}).',
    );
  }

  Object? _decodeSuccess(http.Response response) {
    if (response.statusCode == 204 || response.body.isEmpty) return null;
    try {
      final decoded = jsonDecode(response.body);
      // The API v1 contract wraps ordinary success payloads. Keep support for
      // legacy raw responses during rolling upgrades; health/export streams are
      // handled separately and are not unwrapped here.
      if (decoded is Map<String, dynamic> &&
          decoded['success'] == true &&
          decoded.containsKey('data')) {
        // Preserve the existing paginated feature contract while removing the
        // transport-only success flag from the wrapped response.
        if (decoded['meta'] is Map<String, dynamic>) {
          return {'data': decoded['data'], 'meta': decoded['meta']};
        }
        return decoded['data'];
      }
      return decoded;
    } on FormatException {
      throw const ApiException(
        statusCode: 502,
        code: 'INVALID_API_RESPONSE',
        message: 'The server returned an invalid response.',
      );
    }
  }
}

Map<String, dynamic> _asMap(Object? value, String name) {
  if (value is Map<String, dynamic>) return value;
  throw ApiException(
    statusCode: 502,
    code: 'INVALID_API_RESPONSE',
    message: 'The server returned an invalid $name.',
  );
}
