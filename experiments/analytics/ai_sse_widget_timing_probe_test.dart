// Diagnostic only: synthetic HTTP and credentials. No screen, server or device.
import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:lifestyle_mobile/data/api_client.dart';
import 'package:lifestyle_mobile/data/session_tokens.dart';
import 'package:lifestyle_mobile/data/token_store.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_service.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_transport.dart';

class _ConsentTokens implements SessionBoundTokenStore {
  final SessionTokens value = SessionTokens(
    accessToken: 'synthetic-access', refreshToken: 'synthetic-refresh',
    accessTokenExpiresAt: DateTime.utc(2030),
    refreshTokenExpiresAt: DateTime.utc(2030),
  );
  @override
  Future<SessionTokens?> readForSession(bool Function() current) async {
    if (!current()) throw const StaleCredentialOperation();
    return value;
  }
  @override
  Future<SessionTokens?> read() async => value;
  @override
  Future<void> write(SessionTokens tokens) async => throw UnsupportedError('not used');
  @override
  Future<void> clear() async => throw UnsupportedError('not used');
  @override
  Future<void> writeForSession(SessionTokens tokens, bool Function() current) async => throw UnsupportedError('not used');
  @override
  Future<void> clearForSession(bool Function() current) async => throw UnsupportedError('not used');
  @override
  Future<bool> clearIfMatches(SessionTokens expected, bool Function() current) async => throw UnsupportedError('not used');
  @override
  Future<bool> replaceIfMatches(SessionTokens expected, SessionTokens replacement, bool Function() current) async => throw UnsupportedError('not used');
}

class _Client extends http.BaseClient {
  int sends = 0;
  bool completed = false;
  bool cancelled = false;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    sends++;
    if (request.method != 'POST' ||
        request.url.path != '/api/v1/ai/assistant/turn/stream' ||
        request.headers['authorization'] != 'Bearer synthetic-access') {
      throw StateError('Unexpected synthetic request');
    }
    print('PROBE HTTP request accepted');
    return http.StreamedResponse(_body(), 200,
        headers: {'content-type': 'text/event-stream'});
  }

  Stream<List<int>> _body() async* {
    print('PROBE body subscribed');
    try {
      yield utf8.encode('data: {"text":"probe reply"}\n\ndata: [DONE]\n\n');
      completed = true;
      print('PROBE body producer resumed after yield');
    } finally {
      cancelled = !completed;
      print('PROBE body finally producer_resumed=$completed');
    }
  }
}

// Same synthetic transport in widget-test scheduling, without the app screen.
void main() {
  testWidgets('widget fake-time pumps observe SSE progress', (tester) async {
    final client = _Client();
    final api = ApiClient(
      baseUri: Uri.parse('https://api.example.test/api/v1/'),
      tokenStore: _ConsentTokens(), eventStreamClientFactory: () => client,
    );
    addTearDown(api.close);
    final service = AiService.forTesting(
        transport: BackendAiTransport(ApiClientAiGateway(api)));
    final events = <String>[];
    var done = false;
    Object? failure;
    final subscription = service.streamAssistantTurn(
      conversationHistory: [], newMessage: 'synthetic', clientLocale: 'en',
      languageName: 'English', sessionIsCurrent: () => true,
    ).listen((item) { events.add(item); },
        onError: (Object error) { failure = error; },
        onDone: () { done = true; });
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    print('PROBE fake_pumps sends=${client.sends} events=${events.length} done=$done error=${failure != null} producer_resumed=${client.completed}');
    await subscription.cancel();
    expect(failure, isNull);
    expect(client.sends, 1);
    // Observation, not an assertion that fake-time pumping must complete I/O.
  });

  testWidgets('widget real async wait observes SSE progress', (tester) async {
    final client = _Client();
    final api = ApiClient(
      baseUri: Uri.parse('https://api.example.test/api/v1/'),
      tokenStore: _ConsentTokens(), eventStreamClientFactory: () => client,
    );
    addTearDown(api.close);
    final service = AiService.forTesting(
        transport: BackendAiTransport(ApiClientAiGateway(api)));
    final events = await tester.runAsync(() async {
      final received = <String>[];
      try {
        await for (final item in service.streamAssistantTurn(
          conversationHistory: [], newMessage: 'synthetic', clientLocale: 'en',
          languageName: 'English', sessionIsCurrent: () => true,
        ).timeout(const Duration(seconds: 5))) {
          received.add(item);
          print('PROBE real_async event_count=${received.length}');
        }
        print('PROBE real_async done=true sends=${client.sends} events=${received.length} producer_resumed=${client.completed}');
        return received;
      } on TimeoutException {
        print('PROBE real_async timeout sends=${client.sends} events=${received.length}');
        rethrow;
      }
    });
    expect(events, ['probe reply']);
    expect(client.sends, 1);
  });
}
