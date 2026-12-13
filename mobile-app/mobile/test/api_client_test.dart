import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lifestyle_mobile/data/api_client.dart';
import 'package:lifestyle_mobile/data/session_tokens.dart';
import 'package:lifestyle_mobile/data/token_store.dart';
import 'package:lifestyle_mobile/features/auth/data/auth_repository.dart';

void main() {
  group('ApiClient refresh handling', () {
    test(
      'coalesces concurrent expired-token responses into one strict rotation',
      () async {
        final store = MemoryTokenStore(_tokens('access-old', 'refresh-old'));
        var refreshRequests = 0;
        var taskRequests = 0;
        final client = ApiClient(
          baseUri: Uri.parse('https://api.example.test/api/v1/'),
          tokenStore: store,
          httpClient: MockClient((request) async {
            if (request.url.path.endsWith('/auth/refresh')) {
              refreshRequests++;
              await Future<void>.delayed(const Duration(milliseconds: 20));
              return http.Response(
                jsonEncode(_tokens('access-new', 'refresh-new').toJson()),
                200,
                headers: {'content-type': 'application/json'},
              );
            }
            if (request.url.path.endsWith('/tasks')) {
              taskRequests++;
              if (request.headers['authorization'] == 'Bearer access-old') {
                await Future<void>.delayed(const Duration(milliseconds: 5));
                return http.Response(
                  jsonEncode(<String, dynamic>{
                    'success': false,
                    'error': <String, dynamic>{
                      'code': 'TOKEN_EXPIRED',
                      'message': 'Expired',
                    },
                  }),
                  401,
                );
              }
              return http.Response(
                jsonEncode(<String, dynamic>{
                  'data': <Map<String, dynamic>>[],
                  'meta': <String, dynamic>{},
                }),
                200,
              );
            }
            return http.Response('', 404);
          }),
        );
        addTearDown(client.close);

        await Future.wait([client.get('tasks'), client.get('tasks')]);

        expect(refreshRequests, 1);
        expect(taskRequests, 4);
        expect((await store.read())?.refreshToken, 'refresh-new');
      },
    );

    test('restore fails closed for an unsupported token store', () async {
      final store = _UnsupportedStore();
      var sends = 0;
      final client = ApiClient(
          baseUri: Uri.parse('https://api.example.test/api/v1/'),
          tokenStore: store,
          httpClient: MockClient((_) async {
            sends++;
            return http.Response('', 500);
          }));
      addTearDown(client.close);
      await expectLater(
          client.restoreSession(),
          throwsA(isA<ApiException>()
              .having((error) => error.code, 'code', 'SESSION_CHANGED')));
      expect(store.reads, 0);
      expect(sends, 0);
    });

    test('bound refresh stops after session changes during credential read',
        () async {
      final store = _BlockedRefreshReadStore(_tokens('account-a', 'refresh-a'));
      var valid = true;
      var refreshRequests = 0;
      final client = ApiClient(
        baseUri: Uri.parse('https://api.example.test/api/v1/'),
        tokenStore: store,
        httpClient: MockClient((request) async {
          if (request.url.path.endsWith('/auth/refresh')) refreshRequests++;
          return http.Response(
              jsonEncode({
                'error': {'code': 'TOKEN_EXPIRED', 'message': 'Expired'}
              }),
              401,
              headers: {'content-type': 'application/json'});
        }),
      );
      addTearDown(client.close);
      final request = client.request('POST', 'tasks',
          body: {'title': 'private'}, sessionIsCurrent: () => valid);
      final rejection = expectLater(
          request,
          throwsA(isA<ApiException>()
              .having((e) => e.code, 'code', 'SESSION_CHANGED')));
      await store.started.future;
      valid = false;
      store.release.complete();
      await rejection;
      expect(refreshRequests, 0);
      expect(store.tokens?.accessToken, 'account-a');
    });

    test('failed refresh cannot clear a newer stored credential pair',
        () async {
      final store = MemoryTokenStore(_tokens('account-a', 'refresh-a'));
      final started = Completer<void>();
      final release = Completer<void>();
      final client = ApiClient(
        baseUri: Uri.parse('https://api.example.test/api/v1/'),
        tokenStore: store,
        httpClient: MockClient((request) async {
          if (request.url.path.endsWith('/auth/refresh')) {
            started.complete();
            await release.future;
            return http.Response('', 503);
          }
          return http.Response(
              jsonEncode({
                'error': {'code': 'TOKEN_EXPIRED'}
              }),
              401,
              headers: {'content-type': 'application/json'});
        }),
      );
      addTearDown(client.close);
      final pending = client.request('POST', 'tasks',
          body: {'title': 'x'}, sessionIsCurrent: () => true);
      final rejected = expectLater(pending, throwsA(isA<ApiException>()));
      await started.future;
      await store.write(_tokens('account-b', 'refresh-b'));
      release.complete();
      await rejected;
      expect((await store.read())?.accessToken, 'account-b');
      expect((await store.read())?.refreshToken, 'refresh-b');
    });

    test('an expired request is not replayed with a different account token',
        () async {
      final store = MemoryTokenStore(_tokens('account-a', 'refresh-a'));
      final started = Completer<void>();
      final firstResponse = Completer<http.Response>();
      final authorizations = <String?>[];
      var refreshRequests = 0;
      final client = ApiClient(
        baseUri: Uri.parse('https://api.example.test/api/v1/'),
        tokenStore: store,
        httpClient: MockClient((request) {
          if (request.url.path.endsWith('/auth/refresh')) refreshRequests++;
          authorizations.add(request.headers['authorization']);
          started.complete();
          return firstResponse.future;
        }),
      );
      addTearDown(client.close);
      final request = client.post('ingest/sms/analyze', body: {'text': 'test'});
      final rejection = expectLater(
        request,
        throwsA(isA<ApiException>()
            .having((error) => error.code, 'code', 'SESSION_CHANGED')),
      );
      await started.future;
      await store.write(_tokens('account-b', 'refresh-b'));
      firstResponse.complete(http.Response(
        jsonEncode({
          'error': {'code': 'TOKEN_EXPIRED', 'message': 'Expired'}
        }),
        401,
        headers: {'content-type': 'application/json'},
      ));
      await rejection;
      expect(authorizations, ['Bearer account-a']);
      expect(refreshRequests, 0);
      expect((await store.read())?.accessToken, 'account-b');
    });

    test('a changed refresh token with the same access token is not used',
        () async {
      final store = MemoryTokenStore(_tokens('access-a', 'refresh-a'));
      final started = Completer<void>();
      final response = Completer<http.Response>();
      var calls = 0;
      final client = ApiClient(
        baseUri: Uri.parse('https://api.example.test/api/v1/'),
        tokenStore: store,
        httpClient: MockClient((_) {
          calls++;
          started.complete();
          return response.future;
        }),
      );
      addTearDown(client.close);
      final request = client.get('tasks');
      final rejection = expectLater(
        request,
        throwsA(isA<ApiException>()
            .having((error) => error.code, 'code', 'SESSION_CHANGED')),
      );
      await started.future;
      await store.write(_tokens('access-a', 'refresh-changed'));
      response.complete(http.Response(
        jsonEncode({
          'error': {'code': 'TOKEN_EXPIRED', 'message': 'Expired'}
        }),
        401,
      ));
      await rejection;
      expect(calls, 1);
      expect((await store.read())?.refreshToken, 'refresh-changed');
    });

    test(
        'a successful old response is not delivered after identity invalidation',
        () async {
      final store = MemoryTokenStore(_tokens('account-a', 'refresh-a'));
      final started = Completer<void>();
      final response = Completer<http.Response>();
      final client = ApiClient(
        baseUri: Uri.parse('https://api.example.test/api/v1/'),
        tokenStore: store,
        httpClient: MockClient((_) {
          started.complete();
          return response.future;
        }),
      );
      addTearDown(client.close);
      final request = client.get('money/transactions');
      final rejection = expectLater(
        request,
        throwsA(isA<ApiException>()
            .having((error) => error.code, 'code', 'SESSION_CHANGED')),
      );
      await started.future;
      client.invalidateSessionRetries();
      await store.write(_tokens('account-b', 'refresh-b'));
      response.complete(http.Response(
        jsonEncode({'data': 'account-a-private-response'}),
        200,
        headers: {'content-type': 'application/json'},
      ));
      await rejection;
      expect((await store.read())?.accessToken, 'account-b');
    });

    test('a fenced stale profile response does not clear a new account',
        () async {
      final store = MemoryTokenStore(_tokens('account-a', 'refresh-a'));
      final profileStarted = Completer<void>();
      final profile = Completer<http.Response>();
      final client = ApiClient(
        baseUri: Uri.parse('https://api.example.test/api/v1/'),
        tokenStore: store,
        httpClient: MockClient((request) {
          if (request.url.path.endsWith('/auth/refresh')) {
            return Future.value(http.Response(
              jsonEncode(_tokens('rotated-a', 'refresh-rotated-a').toJson()),
              200,
            ));
          }
          profileStarted.complete();
          return profile.future;
        }),
      );
      addTearDown(client.close);
      final repo = AuthRepository(api: client, tokens: store);
      final restore = repo.restoreSession();
      final rejection = expectLater(
        restore,
        throwsA(isA<ApiException>()
            .having((error) => error.code, 'code', 'SESSION_CHANGED')),
      );
      await profileStarted.future;
      client.invalidateSessionRetries();
      await store.write(_tokens('account-b', 'refresh-b'));
      profile.complete(http.Response(
        jsonEncode({
          'error': {'code': 'UNAUTHENTICATED', 'message': 'Expired'}
        }),
        401,
      ));
      await rejection;
      expect((await store.read())?.accessToken, 'account-b');
    });

    test('a stale refresh response cannot write after invalidation', () async {
      final store = MemoryTokenStore(_tokens('account-a', 'refresh-a'));
      final started = Completer<void>();
      final refresh = Completer<http.Response>();
      var requests = 0;
      final client = ApiClient(
        baseUri: Uri.parse('https://api.example.test/api/v1/'),
        tokenStore: store,
        httpClient: MockClient((request) {
          requests++;
          if (request.url.path.endsWith('/auth/refresh')) {
            started.complete();
            return refresh.future;
          }
          return Future.value(http.Response(
            jsonEncode({
              'error': {'code': 'TOKEN_EXPIRED', 'message': 'Expired'}
            }),
            401,
            headers: {'content-type': 'application/json'},
          ));
        }),
      );
      addTearDown(client.close);
      final request = client.get('tasks');
      final rejection = expectLater(
        request,
        throwsA(isA<ApiException>()
            .having((error) => error.code, 'code', 'SESSION_CHANGED')),
      );
      await started.future;
      client.invalidateSessionRetries();
      await store.write(_tokens('account-b', 'refresh-b'));
      refresh.complete(http.Response(
        jsonEncode(_tokens('rotated-a', 'rotated-refresh-a').toJson()),
        200,
        headers: {'content-type': 'application/json'},
      ));
      await rejection;
      expect(requests, 2); // original request and one refresh, no replay
      expect((await store.read())?.accessToken, 'account-b');
    });

    test('a changed stored pair blocks a stale refresh even without a signal',
        () async {
      final store = MemoryTokenStore(_tokens('account-a', 'refresh-a'));
      final started = Completer<void>();
      final refresh = Completer<http.Response>();
      final client = ApiClient(
        baseUri: Uri.parse('https://api.example.test/api/v1/'),
        tokenStore: store,
        httpClient: MockClient((request) {
          if (request.url.path.endsWith('/auth/refresh')) {
            started.complete();
            return refresh.future;
          }
          return Future.value(http.Response(
            jsonEncode({
              'error': {'code': 'TOKEN_EXPIRED', 'message': 'Expired'}
            }),
            401,
          ));
        }),
      );
      addTearDown(client.close);
      final request = client.get('tasks');
      final rejection = expectLater(
        request,
        throwsA(isA<ApiException>()
            .having((error) => error.code, 'code', 'SESSION_CHANGED')),
      );
      await started.future;
      // Models another writer that did not notify this ApiClient.
      await store.write(_tokens('account-b', 'refresh-b'));
      refresh.complete(http.Response(
        jsonEncode(_tokens('rotated-a', 'rotated-refresh-a').toJson()),
        200,
      ));
      await rejection;
      expect((await store.read())?.accessToken, 'account-b');
    });

    test('a stale failed refresh does not clear the replacement account',
        () async {
      final store = MemoryTokenStore(_tokens('account-a', 'refresh-a'));
      final started = Completer<void>();
      final refresh = Completer<http.Response>();
      final client = ApiClient(
        baseUri: Uri.parse('https://api.example.test/api/v1/'),
        tokenStore: store,
        httpClient: MockClient((request) {
          if (request.url.path.endsWith('/auth/refresh')) {
            started.complete();
            return refresh.future;
          }
          return Future.value(http.Response(
            jsonEncode({
              'error': {'code': 'TOKEN_EXPIRED', 'message': 'Expired'}
            }),
            401,
            headers: {'content-type': 'application/json'},
          ));
        }),
      );
      addTearDown(client.close);
      final request = client.get('tasks');
      final rejection = expectLater(request, throwsA(isA<ApiException>()));
      await started.future;
      client.invalidateSessionRetries();
      await store.write(_tokens('account-b', 'refresh-b'));
      refresh.complete(http.Response(
        jsonEncode({
          'error': {'code': 'INVALID_REFRESH_TOKEN', 'message': 'Invalid'}
        }),
        401,
        headers: {'content-type': 'application/json'},
      ));
      await rejection;
      expect((await store.read())?.accessToken, 'account-b');
    });

    test('does not forward bearer authorization across redirects', () async {
      final store = MemoryTokenStore(_tokens('access', 'refresh'));
      final client = ApiClient(
        baseUri: Uri.parse('https://api.example.test/api/v1/'),
        tokenStore: store,
        httpClient: MockClient((request) async {
          expect(request.followRedirects, isFalse);
          return http.Response(
            '',
            302,
            headers: {'location': 'https://other.example.test'},
          );
        }),
      );
      addTearDown(client.close);

      await expectLater(
        client.get('tasks'),
        throwsA(
          isA<ApiException>().having(
            (error) => error.code,
            'code',
            'UNEXPECTED_REDIRECT',
          ),
        ),
      );
    });

    test('does not refresh for other unauthorized errors', () async {
      final store = MemoryTokenStore(_tokens('access', 'refresh'));
      var refreshRequests = 0;
      final client = ApiClient(
        baseUri: Uri.parse('https://api.example.test/api/v1/'),
        tokenStore: store,
        httpClient: MockClient((request) async {
          if (request.url.path.endsWith('/auth/refresh')) refreshRequests++;
          return http.Response(
            jsonEncode({
              'success': false,
              'error': {'code': 'UNAUTHENTICATED', 'message': 'Not signed in'},
            }),
            401,
          );
        }),
      );
      addTearDown(client.close);

      await expectLater(client.get('tasks'), throwsA(isA<ApiException>()));
      expect(refreshRequests, 0);
    });

    test(
      'clears credentials on definitive INVALID_REFRESH_TOKEN rotation',
      () async {
        final store = MemoryTokenStore(SessionTokens(
          accessToken: 'access',
          refreshToken: 'refresh',
          accessTokenExpiresAt:
              DateTime.now().toUtc().subtract(const Duration(hours: 1)),
          refreshTokenExpiresAt: DateTime.utc(2030),
        ));
        final client = ApiClient(
          baseUri: Uri.parse('https://api.example.test/api/v1/'),
          tokenStore: store,
          httpClient: MockClient(
            (request) async => http.Response(
              jsonEncode({
                'success': false,
                'error': {
                  'code': 'INVALID_REFRESH_TOKEN',
                  'message': 'Invalid',
                },
              }),
              401,
            ),
          ),
        );
        addTearDown(client.close);

        await expectLater(
          client.restoreSession(),
          throwsA(isA<ApiException>()),
        );
        expect(await store.read(), isNull);
      },
    );
  });

  group('ApiClient postEventStream', () {
    test('yields SSE data payloads in order with the session bearer', () async {
      final store = MemoryTokenStore(_tokens('access-a', 'refresh-a'));
      String? authorization;
      final sse = _SseClient((request) async {
        authorization = request.headers['authorization'];
        return http.StreamedResponse(
          Stream.value(utf8.encode(
            'data: {"text":"One "}\n\ndata: {"text":"two"}\n\ndata: [DONE]\n\n',
          )),
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      });
      final client = ApiClient(
        baseUri: Uri.parse('https://api.example.test/api/v1/'),
        tokenStore: store,
        eventStreamClientFactory: () => sse,
      );
      addTearDown(client.close);

      final payloads = await client
          .postEventStream('ai/chat/stream', body: {'x': 1}).toList();
      expect(payloads, ['{"text":"One "}', '{"text":"two"}', '[DONE]']);
      expect(authorization, 'Bearer access-a');
    });

    test('refreshes once on a pre-body TOKEN_EXPIRED and retries', () async {
      final store = MemoryTokenStore(_tokens('access-old', 'refresh-old'));
      final refreshClient = MockClient((request) async {
        return http.Response(
          jsonEncode(_tokens('access-new', 'refresh-new').toJson()),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      addTearDown(refreshClient.close);
      final sse = _SseClient((request) async {
        if (request.headers['authorization'] == 'Bearer access-old') {
          return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({
              'success': false,
              'error': {'code': 'TOKEN_EXPIRED', 'message': 'Expired'},
            }))),
            401,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.StreamedResponse(
          Stream.value(utf8.encode('data: {"text":"ok"}\n\n')),
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      });
      final client = ApiClient(
        baseUri: Uri.parse('https://api.example.test/api/v1/'),
        tokenStore: store,
        httpClient: refreshClient,
        eventStreamClientFactory: () => sse,
      );
      addTearDown(client.close);

      final payloads = await client.postEventStream('ai/chat/stream').toList();
      expect(payloads, ['{"text":"ok"}']);
      expect(sse.sends, 2);
    });

    test('surfaces quota errors without yielding events', () async {
      final store = MemoryTokenStore(_tokens('access-a', 'refresh-a'));
      final sse = _SseClient((request) async {
        return http.StreamedResponse(
          Stream.value(utf8.encode(jsonEncode({
            'success': false,
            'error': {'code': 'RATE_LIMITED', 'message': 'Quota exceeded'},
          }))),
          429,
          headers: {'content-type': 'application/json'},
        );
      });
      final client = ApiClient(
        baseUri: Uri.parse('https://api.example.test/api/v1/'),
        tokenStore: store,
        eventStreamClientFactory: () => sse,
      );
      addTearDown(client.close);

      await expectLater(
        client.postEventStream('ai/chat/stream').toList(),
        throwsA(predicate((Object e) =>
            e is ApiException &&
            e.statusCode == 429 &&
            e.code == 'RATE_LIMITED')),
      );
    });

    test('requires a signed-in session', () async {
      final store = MemoryTokenStore(null);
      final client = ApiClient(
        baseUri: Uri.parse('https://api.example.test/api/v1/'),
        tokenStore: store,
        eventStreamClientFactory: () =>
            _SseClient((_) async => throw StateError('must not be called')),
      );
      addTearDown(client.close);

      await expectLater(
        client.postEventStream('ai/chat/stream').toList(),
        throwsA(predicate(
            (Object e) => e is ApiException && e.code == 'UNAUTHENTICATED')),
      );
    });
  });
}

/// Streaming endpoint double: serves canned SSE bytes per request.
class _SseClient extends http.BaseClient {
  _SseClient(this.handler);

  final Future<http.StreamedResponse> Function(http.BaseRequest request)
      handler;
  int sends = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    sends++;
    return handler(request);
  }
}

class _UnsupportedStore implements TokenStore {
  var reads = 0;
  @override
  Future<SessionTokens?> read() async {
    reads++;
    return null;
  }

  @override
  Future<void> write(SessionTokens value) async {}
  @override
  Future<void> clear() async {}
}

class _BlockedRefreshReadStore extends MemoryTokenStore {
  _BlockedRefreshReadStore(super.tokens);
  final started = Completer<void>();
  final release = Completer<void>();
  int reads = 0;

  @override
  Future<SessionTokens?> readRaw() async {
    reads++;
    if (reads == 2) {
      started.complete();
      await release.future;
    }
    return tokens;
  }
}

class MemoryTokenStore implements SessionBoundTokenStore {
  MemoryTokenStore(this.tokens);

  SessionTokens? tokens;
  Future<void> _tail = Future<void>.value();
  Future<T> _run<T>(bool Function()? valid, Future<T> Function() action) {
    final operation = _tail.then((_) async {
      if (valid != null && !valid()) throw const StaleCredentialOperation();
      final result = await action();
      if (valid != null && !valid()) throw const StaleCredentialOperation();
      return result;
    });
    _tail = operation.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return operation;
  }

  Future<SessionTokens?> readRaw() async => tokens;
  @override
  Future<SessionTokens?> readForSession(bool Function() valid) =>
      _run(valid, readRaw);
  @override
  Future<void> writeForSession(SessionTokens value, bool Function() valid) =>
      _run(valid, () async {
        tokens = value;
      });
  @override
  Future<bool> clearIfMatches(SessionTokens expected, bool Function() valid) =>
      _run(valid, () async {
        final current = tokens;
        if (current == null ||
            current.accessToken != expected.accessToken ||
            current.refreshToken != expected.refreshToken) {
          return false;
        }
        tokens = null;
        return true;
      });
  @override
  Future<bool> replaceIfMatches(SessionTokens expected,
          SessionTokens replacement, bool Function() valid) =>
      _run(valid, () async {
        final current = tokens;
        if (current == null ||
            current.accessToken != expected.accessToken ||
            current.refreshToken != expected.refreshToken) {
          return false;
        }
        tokens = replacement;
        return true;
      });
  @override
  Future<void> clearForSession(bool Function() valid) => _run(valid, () async {
        tokens = null;
      });
  @override
  Future<SessionTokens?> read() => _run(null, readRaw);
  @override
  Future<void> write(SessionTokens value) => _run(null, () async {
        tokens = value;
      });
  @override
  Future<void> clear() => _run(null, () async {
        tokens = null;
      });
}

SessionTokens _tokens(String accessToken, String refreshToken) => SessionTokens(
      accessToken: accessToken,
      refreshToken: refreshToken,
      accessTokenExpiresAt: DateTime.utc(2030),
      refreshTokenExpiresAt: DateTime.utc(2030),
    );
