import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/data/api_client.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_transport.dart';

const _limit = Duration(seconds: 5);

class _Synchronous404 implements AiBackendGateway {
  final paths = <String>[];

  @override
  Future<Object?> post(String path, {Object? body}) =>
      Future<Object?>.error(StateError('unexpected post'));

  @override
  Stream<String> postEventStream(String path,
      {Object? body, required Duration timeout}) {
    paths.add(path);
    if (paths.length == 1) {
      throw const ApiException(
          statusCode: 404, code: 'NOT_FOUND', message: 'synthetic');
    }
    return Stream<String>.fromIterable(['{"text":"fallback"}', '[DONE]']);
  }
}

class _OpenGateway implements AiBackendGateway {
  final paths = <String>[];
  final listened = Completer<void>();
  final cancelled = Completer<void>();
  late final StreamController<String> source = StreamController<String>(
    onListen: () => listened.complete(),
    onCancel: () => cancelled.complete(),
  );

  @override
  Future<Object?> post(String path, {Object? body}) =>
      Future<Object?>.error(StateError('unexpected post'));

  @override
  Stream<String> postEventStream(String path,
      {Object? body, required Duration timeout}) {
    paths.add(path);
    return source.stream;
  }
}

Stream<String> _turn(BackendAiTransport transport) =>
    transport.assistantTurnStream(
        history: const [],
        message: 'synthetic',
        clientLocale: 'en',
        languageName: 'English');

void main() {
  test('synchronous 404 preserves fallback behavior', () async {
    final gateway = _Synchronous404();
    expect(await _turn(BackendAiTransport(gateway)).toList().timeout(_limit),
        ['fallback']);
    expect(gateway.paths, ['ai/assistant/turn/stream', 'ai/chat/stream']);
  });

  test('cancelled open turn emits neither error nor fallback', () async {
    final gateway = _OpenGateway();
    addTearDown(() async {
      if (!gateway.source.isClosed) {
        await gateway.source.close().timeout(_limit);
      }
    });
    final errors = <Object>[];
    final events = <String>[];
    final subscription = _turn(BackendAiTransport(gateway))
        .listen(events.add, onError: (Object error) => errors.add(error));
    await gateway.listened.future.timeout(_limit);
    await subscription.cancel().timeout(_limit);
    expect(gateway.cancelled.isCompleted, isTrue);
    expect(gateway.source.isClosed, isFalse);
    expect(errors, isEmpty);
    expect(events, isEmpty);
    expect(gateway.paths, ['ai/assistant/turn/stream']);
  });

  test('normal empty stream still reports empty_response', () async {
    final gateway = _OpenGateway();
    final result = expectLater(
        _turn(BackendAiTransport(gateway)).toList().timeout(_limit),
        throwsA(isA<AiTransportException>()
            .having((e) => e.code, 'code', 'empty_response')));
    await gateway.listened.future.timeout(_limit);
    await gateway.source.close().timeout(_limit);
    await result;
  });
}
