import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/data/api_client.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_service.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_transport.dart';

const _limit = Duration(seconds: 5);
const _expectSafe = bool.fromEnvironment('EXPECT_SAFE');
const _marker = 'synthetic switch cleanup stack marker';

class _Gateway implements AiBackendGateway {
  final listening = Completer<void>();
  final cancelStarted = Completer<void>();
  final release = Completer<void>();
  final paths = <String>[];
  int cancels = 0;
  late final StreamController<String> primary = StreamController<String>(
    onListen: () => listening.complete(),
    onCancel: () async {
      cancels++;
      cancelStarted.complete();
      await release.future;
      Error.throwWithStackTrace(
          StateError('synthetic cleanup'), StackTrace.fromString(_marker));
    },
  );

  @override
  Future<Object?> post(String path, {Object? body}) =>
      Future<Object?>.error(StateError('unexpected post'));

  @override
  Stream<String> postEventStream(String path,
      {Object? body, required Duration timeout}) {
    paths.add(path);
    if (paths.length == 1) return primary.stream;
    return Stream<String>.fromIterable(['{"text":"fallback"}', '[DONE]']);
  }
}

void main() {
  test('service listener stack during failed gated switch', () async {
    final gateway = _Gateway();
    final service = AiService.forTesting(transport: BackendAiTransport(gateway));
    final errors = <Object>[];
    final stacks = <StackTrace>[];
    final values = <String>[];
    final done = Completer<void>();
    final subscription = service.streamAssistantTurn(
      conversationHistory: const [],
      newMessage: 'synthetic',
      clientLocale: 'en',
      languageName: 'English',
    ).listen(values.add, onError: (Object error, StackTrace stack) {
      errors.add(error);
      stacks.add(stack);
    }, onDone: done.complete);
    addTearDown(() async {
      if (!gateway.release.isCompleted) gateway.release.complete();
      await subscription.cancel().timeout(_limit);
      if (!gateway.primary.isClosed) await gateway.primary.close().timeout(_limit);
    });
    await gateway.listening.future.timeout(_limit);
    gateway.primary.addError(const ApiException(
        statusCode: 404, code: 'NOT_FOUND', message: 'synthetic'));
    await gateway.cancelStarted.future.timeout(_limit);
    expect(done.isCompleted, isFalse);
    gateway.release.complete();
    await done.future.timeout(_limit);
    expect(values, isEmpty);
    expect(errors, hasLength(1));
    expect(errors.single, isA<AiStreamingException>()
        .having((error) => error.code, 'code', 'stream_failed'));
    expect(stacks, hasLength(1));
    if (_expectSafe) {
      expect(stacks.single.toString(), isNot(contains(_marker)));
    } else {
      expect(stacks.single.toString(), contains(_marker));
    }
    expect(gateway.paths, ['ai/assistant/turn/stream']);
    expect(gateway.cancels, 1);
  });
}
