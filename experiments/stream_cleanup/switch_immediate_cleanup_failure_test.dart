import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/data/api_client.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_transport.dart';

// Synthetic characterization of a Future that is already failed when returned
// from onCancel. This does not test a direct synchronous throw from onCancel.
const _limit = Duration(seconds: 5);
const _candidate = bool.fromEnvironment('EXPECT_CANDIDATE');
const _marker = 'synthetic immediate cleanup stack';

class _Gateway implements AiBackendGateway {
  final listening = Completer<void>();
  final failure = StateError('synthetic immediate cleanup failure');
  final failureStack = StackTrace.fromString(_marker);
  final paths = <String>[];
  int cancels = 0;

  late final StreamController<String> primary = StreamController<String>(
    onListen: () => listening.complete(),
    onCancel: () {
      cancels++;
      return Future<void>.error(failure, failureStack);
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
    return Stream<String>.fromIterable(['{"text":"unexpected"}', '[DONE]']);
  }
}

void main() {
  test('404 switch with immediately failed primary cleanup future', () async {
    final gateway = _Gateway();
    final errors = <Object>[];
    final stacks = <StackTrace>[];
    final values = <String>[];
    final done = Completer<void>();
    final subscription = BackendAiTransport(gateway).assistantTurnStream(
      history: const [],
      message: 'synthetic',
      clientLocale: 'en',
      languageName: 'English',
    ).listen(values.add, onError: (Object error, StackTrace stack) {
      errors.add(error);
      stacks.add(stack);
    }, onDone: done.complete);
    addTearDown(() async {
      await subscription.cancel().timeout(_limit);
      if (!gateway.primary.isClosed) await gateway.primary.close().timeout(_limit);
    });

    await gateway.listening.future.timeout(_limit);
    gateway.primary.addError(const ApiException(
        statusCode: 404, code: 'NOT_FOUND', message: 'synthetic'));
    await done.future.timeout(_limit);
    expect(gateway.cancels, 1);
    expect(gateway.paths, ['ai/assistant/turn/stream']);
    expect(values, isEmpty);
    expect(errors, hasLength(1));
    expect(stacks, hasLength(1));
    if (_candidate) {
      expect(errors.single, isA<AiTransportException>()
          .having((error) => error.code, 'code', 'stream_failed'));
      expect(identical(errors.single, gateway.failure), isFalse);
      expect(stacks.single.toString(), isNot(contains(_marker)));
    } else {
      expect(errors.single, same(gateway.failure));
      expect(stacks.single.toString(), gateway.failureStack.toString());
    }
  });
}
