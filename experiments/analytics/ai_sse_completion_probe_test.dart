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

void main() {
  for (final layer in ['api', 'transport', 'service']) {
    test('synthetic SSE delivery and completion: $layer', () async {
      final client = _Client();
      final api = ApiClient(
        baseUri: Uri.parse('https://api.example.test/api/v1/'),
        tokenStore: _ConsentTokens(),
        eventStreamClientFactory: () => client,
      );
      addTearDown(api.close);
      final gateway = ApiClientAiGateway(api);
      final transport = BackendAiTransport(gateway);
      final service = AiService.forTesting(transport: transport);
      final current = () => true;
      late Stream<String> stream;
      if (layer == 'api') {
        stream = api.postEventStream('ai/assistant/turn/stream',
            body: {'message': 'synthetic'}, sessionIsCurrent: current);
      } else if (layer == 'transport') {
        stream = transport.assistantTurnStream(
            history: [], message: 'synthetic', clientLocale: 'en',
            languageName: 'English', sessionIsCurrent: current);
      } else {
        stream = service.streamAssistantTurn(
            conversationHistory: [], newMessage: 'synthetic',
            clientLocale: 'en', languageName: 'English',
            sessionIsCurrent: current);
      }
      final received = <String>[];
      print('PROBE layer=$layer subscribed');
      try {
        await for (final item in stream.timeout(const Duration(seconds: 5))) {
          received.add(item);
          print('PROBE layer=$layer event_count=${received.length}');
        }
        print('PROBE layer=$layer done count=${received.length}');
      } on TimeoutException {
        print('PROBE layer=$layer timeout count=${received.length}');
        rethrow;
      } finally {
        print('PROBE layer=$layer sends=${client.sends} body_resumed=${client.completed} body_cancelled=${client.cancelled}');
      }
      expect(client.sends, 1);
      if (layer == 'api') {
        expect(received, ['{"text":"probe reply"}', '[DONE]']);
      } else {
        expect(received, ['probe reply']);
      }
    });
  }
}
