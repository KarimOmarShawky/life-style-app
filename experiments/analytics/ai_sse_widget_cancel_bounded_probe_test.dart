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

// Diagnostic: bound the cancel wait by real time, including a test-level cap.
void main() {
  testWidgets('cancel after fake-time SSE checkpoint', (tester) async {
    final client = _Client();
    final api = ApiClient(
      baseUri: Uri.parse('https://api.example.test/api/v1/'),
      tokenStore: _ConsentTokens(), eventStreamClientFactory: () => client,
    );
    addTearDown(api.close);
    final service = AiService.forTesting(
        transport: BackendAiTransport(ApiClientAiGateway(api)));
    var events = 0;
    var done = false;
    var error = false;
    final sub = service.streamAssistantTurn(
      conversationHistory: [], newMessage: 'synthetic', clientLocale: 'en',
      languageName: 'English', sessionIsCurrent: () => true,
    ).listen((_) { events++; }, onError: (Object _) { error = true; },
        onDone: () { done = true; });
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    print('PROBE checkpoint sends=${client.sends} events=$events done=$done error=$error producer_resumed=${client.completed}');
    expect(client.sends, 1);
    expect(error, isFalse);
    final cancelling = sub.cancel();
    var cancelFinished = false;
    cancelling.then((_) { cancelFinished = true; }, onError: (Object _) {});
    print('PROBE cancel initiated');
    // Give fake-zone callbacks a bounded opportunity to run before switching
    // to a real-time bound. No wait on the unresolved cancellation here.
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    print('PROBE after_pumps cancel_finished=$cancelFinished done=$done');
    final completed = await tester.runAsync(() async {
      try {
        await cancelling.timeout(const Duration(seconds: 5));
        print('PROBE cancellation completed within real-time bound');
        return true;
      } on TimeoutException {
        print('PROBE cancellation still pending at real-time bound');
        return false;
      }
    });
    expect(completed, isNotNull);
    print('PROBE result cancel_completed=$completed');
    expect(completed, isTrue, reason: 'Cancellation should complete without hanging.');
  }, timeout: const Timeout(Duration(seconds: 30)));
}
