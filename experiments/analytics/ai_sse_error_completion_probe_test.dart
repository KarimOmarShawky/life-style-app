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

void main() {
  for (final scenario in ['denial', 'partial_error']) {
    for (final layer in ['transport', 'service']) {
      test('SSE $scenario error and done at $layer', () async {
        final client = _Client(scenario);
        final api = ApiClient(
          baseUri: Uri.parse('https://api.example.test/api/v1/'),
          tokenStore: _ConsentTokens(), eventStreamClientFactory: () => client,
        );
        addTearDown(api.close);
        final transport = BackendAiTransport(ApiClientAiGateway(api));
        final service = AiService.forTesting(transport: transport);
        final current = () => true;
        final stream = layer == 'transport'
            ? transport.assistantTurnStream(history: [], message: 'synthetic',
                clientLocale: 'en', languageName: 'English', sessionIsCurrent: current)
            : service.streamAssistantTurn(conversationHistory: [],
                newMessage: 'synthetic', clientLocale: 'en',
                languageName: 'English', sessionIsCurrent: current);
        final values = <String>[];
        final codes = <String>[];
        final done = Completer<void>();
        final sub = stream.listen((value) {
          values.add(value);
          print('PROBE $scenario $layer event_count=${values.length}');
        }, onError: (Object error) {
          final code = error is AiTransportException ? error.code
              : error is AiStreamingException ? error.code : 'unexpected_type';
          codes.add(code);
          print('PROBE $scenario $layer error_code=$code');
        }, onDone: () {
          print('PROBE $scenario $layer done');
          done.complete();
        }, cancelOnError: false);
        try {
          await done.future.timeout(const Duration(seconds: 5));
        } on TimeoutException {
          print('PROBE $scenario $layer done_pending after bound');
          rethrow;
        } finally {
          try {
            await sub.cancel().timeout(const Duration(seconds: 3));
            print('PROBE $scenario $layer cancel_done');
          } on TimeoutException {
            print('PROBE $scenario $layer cancel_pending after bound');
          }
        }
        expect(client.sends, 1);
        expect(codes, [scenario == 'denial' ? 'unsupported' : 'stream_failed']);
        expect(values, scenario == 'denial' ? <String>[] : ['synthetic partial']);
      }, timeout: const Timeout(Duration(seconds: 20)));
    }
  }
}
