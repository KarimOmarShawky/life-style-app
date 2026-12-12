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
  _Client(this.scenario);
  final String scenario;
  int sends = 0;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    sends++;
    if (request.method != 'POST' ||
        request.url.path != '/api/v1/ai/assistant/turn/stream' ||
        request.headers['authorization'] != 'Bearer synthetic-access') {
      throw StateError('Unexpected synthetic request');
    }
    final data = scenario == 'denial'
        ? 'data: {"type":"unsupported_or_denied","reason":"unsupported"}\n\ndata: [DONE]\n\n'
        : 'data: {"text":"synthetic partial"}\n\ndata: {"error":"stream_failed"}\n\ndata: [DONE]\n\n';
    print('PROBE synthetic response sent');
    return http.StreamedResponse(Stream.value(utf8.encode(data)), 200,
        headers: {'content-type': 'text/event-stream'});
  }
}

// Observe bounded cancellation before and after returning to fake time.
// Pending after the bound is inconclusive, not a successful cancellation.
void main() {
  for (final layer in ['transport', 'service']) {
    testWidgets('widget denial cancelOnError=true layer=$layer', (tester) async {
      final client = _Client('denial');
      final api = ApiClient(
        baseUri: Uri.parse('https://api.example.test/api/v1/'),
        tokenStore: _ConsentTokens(), eventStreamClientFactory: () => client,
      );
      addTearDown(api.close);
      final service = AiService.forTesting(
          transport: BackendAiTransport(ApiClientAiGateway(api)));
      var errors = 0;
      String? code;
      var done = false;
      final transport = BackendAiTransport(ApiClientAiGateway(api));
      final stream = layer == 'transport'
          ? transport.assistantTurnStream(history: [], message: 'synthetic',
              clientLocale: 'en', languageName: 'English', sessionIsCurrent: () => true)
          : service.streamAssistantTurn(conversationHistory: [], newMessage: 'synthetic',
              clientLocale: 'en', languageName: 'English', sessionIsCurrent: () => true);
      final sub = stream.listen((_) { print('PROBE unexpected data'); }, onError: (Object e) {
        errors++;
        code = e is AiStreamingException ? e.code : e is AiTransportException ? e.code : 'unexpected_type';
        print('PROBE layer=$layer onError code=$code');
      }, onDone: () {
        done = true;
        print('PROBE layer=$layer onDone');
      }, cancelOnError: true);
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      print('PROBE layer=$layer checkpoint sends=${client.sends} errors=$errors code=$code done=$done');
      var cancelComplete = false;
      Object? cancelFailure;
      final cancelling = sub.cancel();
      cancelling.then((_) { cancelComplete = true; },
          onError: (Object error, StackTrace stack) { cancelFailure = error; });
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      final completedInRealWait = await tester.runAsync(() async {
        try {
          await cancelling.timeout(const Duration(seconds: 2));
          return true;
        } on TimeoutException {
          return false;
        }
      });
      print('PROBE layer=$layer real_wait_completed=$completedInRealWait');
      for (var i = 0; i < 30; i++) {
        await tester.pump(Duration.zero);
      }
      print('PROBE layer=$layer after_fake_pumps cancel_complete=$cancelComplete '
          'cancel_error=${cancelFailure != null} errors=$errors done=$done');
      print('PROBE layer=$layer interpretation=${cancelComplete ? 'completed_after_or_during_wait' : 'inconclusive_within_bound'}');
      expect(client.sends, 1, reason: 'Confirm synthetic request ran');
      expect(cancelFailure, isNull, reason: 'Cancellation error is not success');
    }, timeout: const Timeout(Duration(seconds: 30)));
  }
}
