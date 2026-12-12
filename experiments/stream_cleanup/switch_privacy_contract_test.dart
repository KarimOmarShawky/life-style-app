import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/data/api_client.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_transport.dart';

// Review-only acceptance probe. On the known baseline the failure case is
// expected to fail: it observes raw forwarding. No production changes included.
const _limit = Duration(seconds: 5);

class _Gateway implements AiBackendGateway {
  final paths = <String>[];
  final listening = Completer<void>();
  final cancelStarted = Completer<void>();
  final releaseCancel = Completer<void>();
  final failure = StateError('synthetic cleanup failure');
  final failureStack = StackTrace.fromString('synthetic cleanup stack');
  final bool failCancel;
  int cancelCount = 0;

  _Gateway({required this.failCancel});

  late final StreamController<String> primary = StreamController<String>(
    onListen: () => listening.complete(),
    onCancel: () async {
      cancelCount++;
      cancelStarted.complete();
      await releaseCancel.future;
      if (failCancel) Error.throwWithStackTrace(failure, failureStack);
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

Stream<String> _turn(_Gateway gateway) =>
    BackendAiTransport(gateway).assistantTurnStream(
      history: const [],
      message: 'synthetic',
      clientLocale: 'en',
      languageName: 'English',
    );

void main() {
  for (final failCancel in [false, true]) {
    test('404 switch: gated primary cancellation '
        '${failCancel ? 'fails' : 'succeeds'}', () async {
      final gateway = _Gateway(failCancel: failCancel);
      final values = <String>[];
      final errors = <Object>[];
      final stacks = <StackTrace>[];
      final done = Completer<void>();
      final subscription = _turn(gateway).listen(values.add,
          onError: (Object error, StackTrace stack) {
        errors.add(error);
        stacks.add(stack);
      }, onDone: done.complete);

      addTearDown(() async {
        if (!gateway.releaseCancel.isCompleted) gateway.releaseCancel.complete();
        await subscription.cancel().timeout(_limit);
        if (!gateway.primary.isClosed) {
          await gateway.primary.close().timeout(_limit);
        }
      });

      await gateway.listening.future.timeout(_limit);
      gateway.primary.addError(const ApiException(
          statusCode: 404, code: 'NOT_FOUND', message: 'synthetic'));
      await gateway.cancelStarted.future.timeout(_limit);

      // A gate, not a sleep, establishes that cleanup is still pending here.
      expect(gateway.paths, ['ai/assistant/turn/stream']);
      expect(gateway.cancelCount, 1);
      expect(done.isCompleted, isFalse);
      gateway.releaseCancel.complete();
      await done.future.timeout(_limit);

      if (failCancel) {
        // Proposed switch policy: never forward raw cleanup failure or stack.
        expect(gateway.paths, ['ai/assistant/turn/stream']);
        expect(values, isEmpty);
        expect(errors, hasLength(1));
        expect(errors.single, isA<AiTransportException>()
            .having((error) => error.code, 'code', 'stream_failed'));
        expect(identical(errors.single, gateway.failure), isFalse);
        expect(stacks.single.toString(), isNot(contains('synthetic cleanup stack')));
      } else {
        expect(gateway.paths, ['ai/assistant/turn/stream', 'ai/chat/stream']);
        expect(values, ['fallback']);
        expect(errors, isEmpty);
      }
      expect(gateway.cancelCount, 1);
    });
  }
}
