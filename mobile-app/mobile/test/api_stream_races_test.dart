import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lifestyle_mobile/data/api_client.dart';
import 'package:lifestyle_mobile/data/session_tokens.dart';

import 'api_client_test.dart' show MemoryTokenStore;
import 'ai_history_account_isolation_test.dart' show DelayedTokens;

const _limit = Duration(seconds: 5);

SessionTokens _tokens() => SessionTokens(
      accessToken: 'synthetic-access',
      refreshToken: 'synthetic-refresh',
      accessTokenExpiresAt: DateTime.utc(2030),
      refreshTokenExpiresAt: DateTime.utc(2030),
    );

class _Client extends http.BaseClient {
  final started = Completer<void>();
  final response = Completer<http.StreamedResponse>();
  int sends = 0;
  int closes = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    sends++;
    if (!started.isCompleted) started.complete();
    return response.future;
  }

  @override
  void close() {
    closes++;
  }
}

ApiClient _api(_Client request, _Client shared) => ApiClient(
      baseUri: Uri.parse('https://example.test/'),
      tokenStore: MemoryTokenStore(_tokens()),
      httpClient: shared,
      eventStreamClientFactory: () => request,
    );

class _GateStore extends MemoryTokenStore {
  _GateStore(super.tokens);
  int reads = 0;
  final secondStarted = Completer<void>();
  final release = Completer<void>();
  final secondReturned = Completer<void>();

  @override
  Future<SessionTokens?> readForSession(bool Function() current) async {
    reads++;
    if (reads == 2) {
      secondStarted.complete();
      await release.future;
      final value = await super.readForSession(current);
      secondReturned.complete();
      return value;
    }
    return super.readForSession(current);
  }
}

class _RefreshEventClient extends http.BaseClient {
  int sends = 0;
  int closes = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    sends++;
    final old = request.headers['authorization'] == 'Bearer synthetic-access';
    final payload = old
        ? jsonEncode({
            'error': {'code': 'TOKEN_EXPIRED'}
          })
        : 'data: fresh\n\n';
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode(payload)),
      old ? 401 : 200,
      headers: {'content-type': old ? 'application/json' : 'text/event-stream'},
    );
  }

  @override
  void close() => closes++;
}

void main() {
  test('immediate API cancellation does not create request client', () async {
    final store = DelayedTokens();
    final shared = _Client();
    var factories = 0;
    final api = ApiClient(
      baseUri: Uri.parse('https://example.test/'),
      tokenStore: store,
      httpClient: shared,
      eventStreamClientFactory: () {
        factories++;
        return _Client();
      },
    );
    addTearDown(api.close);
    final output = api.postEventStream('ai/chat/stream').listen((_) {});
    await output.cancel().timeout(_limit);
    expect(factories, 0);
    expect(store.started.isCompleted, isFalse);
    expect(shared.closes, 0);
  });

  test('API cancellation during credentials prevents a request', () async {
    final store = DelayedTokens();
    final request = _Client();
    final shared = _Client();
    final api = ApiClient(
      baseUri: Uri.parse('https://example.test/'),
      tokenStore: store,
      httpClient: shared,
      eventStreamClientFactory: () => request,
    );
    addTearDown(api.close);
    final events = <String>[];
    final errors = <Object>[];
    final output = api.postEventStream('ai/chat/stream').listen(
          events.add,
          onError: (Object error) => errors.add(error),
        );
    await store.started.future.timeout(_limit);
    await output.cancel().timeout(_limit);
    store.result.complete(_tokens());
    // Flush continuations after releasing the synthetic credential read.
    await Future<void>.delayed(Duration.zero);
    expect(request.sends, 0);
    expect(request.closes, 1);
    expect(shared.closes, 0);
    expect(events, isEmpty);
    expect(errors, isEmpty);
  });

  for (final status in [200, 404]) {
    test('cancel does not wait for send and cleans late $status body',
        () async {
      final request = _Client();
      final shared = _Client();
      final api = _api(request, shared);
      addTearDown(api.close);
      final cancelled = Completer<void>();
      final body = StreamController<List<int>>(
        onCancel: cancelled.complete,
      );
      addTearDown(() async {
        if (!body.isClosed) await body.close().timeout(_limit);
      });
      final events = <String>[];
      final errors = <Object>[];
      final output = api.postEventStream('ai/chat/stream').listen(
            events.add,
            onError: (Object error) => errors.add(error),
          );
      await request.started.future.timeout(_limit);
      await output.cancel().timeout(_limit);
      expect(request.closes, 1);
      expect(shared.closes, 0);
      request.response.complete(http.StreamedResponse(
          body.stream, status, headers: {
        'content-type': status == 200 ? 'text/event-stream' : 'application/json'
      }));
      await cancelled.future.timeout(_limit);
      expect(body.hasListener, isFalse);
      expect(request.sends, 1);
      expect(events, isEmpty);
      expect(errors, isEmpty);
    });
  }

  for (final status in [200, 404]) {
    test('cancel while $status body is open cancels that body', () async {
      final request = _Client();
      final shared = _Client();
      final api = _api(request, shared);
      addTearDown(api.close);
      final listened = Completer<void>();
      final cancelled = Completer<void>();
      final body = StreamController<List<int>>(
        onListen: listened.complete,
        onCancel: cancelled.complete,
      );
      addTearDown(() async {
        if (!body.isClosed) await body.close().timeout(_limit);
      });
      final events = <String>[];
      final errors = <Object>[];
      final output = api.postEventStream('ai/chat/stream').listen(
            events.add,
            onError: (Object error) => errors.add(error),
          );
      await request.started.future.timeout(_limit);
      request.response.complete(http.StreamedResponse(
          body.stream, status, headers: {
        'content-type': status == 200 ? 'text/event-stream' : 'application/json'
      }));
      await listened.future.timeout(_limit);
      await output.cancel().timeout(_limit);
      expect(cancelled.isCompleted, isTrue);
      expect(body.isClosed, isFalse);
      expect(request.sends, 1);
      expect(request.closes, 1);
      expect(shared.closes, 0);
      expect(events, isEmpty);
      expect(errors, isEmpty);
    });
  }

  test('pause before body attachment and resume reach the body', () async {
    final request = _Client();
    final shared = _Client();
    final api = _api(request, shared);
    addTearDown(api.close);
    final paused = Completer<void>();
    final resumed = Completer<void>();
    final cancelled = Completer<void>();
    final body = StreamController<List<int>>(
      onPause: paused.complete,
      onResume: resumed.complete,
      onCancel: cancelled.complete,
    );
    addTearDown(() async {
      if (!body.isClosed) await body.close().timeout(_limit);
    });
    final output = api.postEventStream('ai/chat/stream').listen((_) {});
    await request.started.future.timeout(_limit);
    output.pause();
    request.response.complete(http.StreamedResponse(body.stream, 200,
        headers: {'content-type': 'text/event-stream'}));
    await paused.future.timeout(_limit);
    output.resume();
    await resumed.future.timeout(_limit);
    await output.cancel().timeout(_limit);
    expect(cancelled.isCompleted, isTrue);
    expect(body.isClosed, isFalse);
    expect(request.closes, 1);
    expect(shared.closes, 0);
  });

  test('stale session rejects body data without delivering an old event',
      () async {
    final request = _Client();
    final shared = _Client();
    final api = _api(request, shared);
    addTearDown(api.close);
    final listened = Completer<void>();
    final body = StreamController<List<int>>(onListen: listened.complete);
    addTearDown(() async {
      if (!body.isClosed) await body.close().timeout(_limit);
    });
    var current = true;
    final events = <String>[];
    final errors = <Object>[];
    final done = Completer<void>();
    api
        .postEventStream('ai/chat/stream', sessionIsCurrent: () => current)
        .listen(
          events.add,
          onError: (Object error) => errors.add(error),
          onDone: done.complete,
        );
    await request.started.future.timeout(_limit);
    request.response.complete(http.StreamedResponse(body.stream, 200,
        headers: {'content-type': 'text/event-stream'}));
    await listened.future.timeout(_limit);
    current = false;
    body.add(utf8.encode('data: synthetic\n\n'));
    await done.future.timeout(_limit);
    expect(events, isEmpty);
    expect(errors, hasLength(1));
    expect(
        errors.single,
        isA<ApiException>()
            .having((error) => error.code, 'code', 'SESSION_CHANGED'));
    expect(request.sends, 1);
    expect(request.closes, 1);
    expect(shared.closes, 0);
  });

  test('cancel during refresh read prevents a new rotation', () async {
    final store = _GateStore(_tokens());
    final request = _RefreshEventClient();
    var refreshes = 0;
    final shared = MockClient((_) async {
      refreshes++;
      return http.Response('', 500);
    });
    final api = ApiClient(
      baseUri: Uri.parse('https://example.test/'),
      tokenStore: store,
      httpClient: shared,
      eventStreamClientFactory: () => request,
    );
    addTearDown(api.close);
    final events = <String>[];
    final errors = <Object>[];
    final output = api.postEventStream('ai/chat/stream').listen(
          events.add,
          onError: (Object error) => errors.add(error),
        );
    await store.secondStarted.future.timeout(_limit);
    await output.cancel().timeout(_limit);
    store.release.complete();
    await store.secondReturned.future.timeout(_limit);
    // Let continuations from the released read run; this is not a production
    // timeout and does not establish anything about real HTTP timing.
    await Future<void>.delayed(Duration.zero);
    expect(refreshes, 0);
    expect(request.sends, 1);
    expect(request.closes, 1);
    expect(events, isEmpty);
    expect(errors, isEmpty);
  });

  test('ADR-041: cancelling first waiter keeps one shared rotation', () async {
    final store = MemoryTokenStore(SessionTokens(
      accessToken: 'synthetic-access',
      refreshToken: 'synthetic-refresh',
      accessTokenExpiresAt: DateTime.utc(2000),
      refreshTokenExpiresAt: DateTime.utc(2030),
    ));
    final secondJoinedRefresh = Completer<void>();
    final refreshStarted = Completer<void>();
    final refreshResponse = Completer<http.Response>();
    var refreshes = 0;
    final shared = MockClient((request) {
      expect(request.url.path, endsWith('/auth/refresh'));
      refreshes++;
      if (!refreshStarted.isCompleted) refreshStarted.complete();
      return refreshResponse.future;
    });
    final firstClient = _RefreshEventClient();
    final secondClient = _RefreshEventClient();
    final clients = <_RefreshEventClient>[firstClient, secondClient];
    final api = ApiClient(
      baseUri: Uri.parse('https://example.test/'),
      tokenStore: store,
      httpClient: shared,
      eventStreamClientFactory: () => clients.removeAt(0),
    );
    addTearDown(api.close);
    final firstEvents = <String>[];
    final firstErrors = <Object>[];
    final first = api.postEventStream('ai/chat/stream').listen(
          firstEvents.add,
          onError: (Object error) => firstErrors.add(error),
        );
    await refreshStarted.future.timeout(_limit);
    final second = runZoned(
      () => api.postEventStream('ai/chat/stream').toList(),
      zoneValues: {
        'livora.test.refreshFlightWait': () {
          if (!secondJoinedRefresh.isCompleted) secondJoinedRefresh.complete();
        },
      },
    );
    await secondJoinedRefresh.future.timeout(_limit);
    expect(refreshes, 1);
    await first.cancel().timeout(_limit);
    expect(refreshes, 1);
    expect(refreshResponse.isCompleted, isFalse);
    expect(firstEvents, isEmpty);
    expect(firstErrors, isEmpty);
    final rotated = SessionTokens(
      accessToken: 'synthetic-new',
      refreshToken: 'synthetic-refresh-new',
      accessTokenExpiresAt: DateTime.utc(2030),
      refreshTokenExpiresAt: DateTime.utc(2030),
    );
    refreshResponse.complete(http.Response(jsonEncode(rotated.toJson()), 200,
        headers: {'content-type': 'application/json'}));
    expect(await second.timeout(_limit), ['fresh']);
    expect(firstEvents, isEmpty);
    expect(firstErrors, isEmpty);
    expect(firstClient.sends, 1);
    expect(secondClient.sends, 2);
    expect(firstClient.closes, 1);
    expect(secondClient.closes, 1);
    expect(refreshes, 1);
    expect((await store.read())?.accessToken, 'synthetic-new');
  });
}
