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
  test('user cancel while switch cleanup is gated returns first error', () async {
    final gateway = _Gateway(failCancel: true);
    final errors = <Object>[];
    final values = <String>[];
    final done = Completer<void>();
    final subscription = _turn(gateway).listen(values.add,
        onError: (Object error) => errors.add(error), onDone: done.complete);
    addTearDown(() async {
      if (!gateway.releaseCancel.isCompleted) gateway.releaseCancel.complete();
      await subscription.cancel().timeout(_limit).catchError((Object _) {});
      if (!gateway.primary.isClosed) {
        await gateway.primary.close().timeout(_limit);
      }
    });

    await gateway.listening.future.timeout(_limit);
    gateway.primary.addError(const ApiException(
        statusCode: 404, code: 'NOT_FOUND', message: 'synthetic'));
    await gateway.cancelStarted.future.timeout(_limit);

    // Invoke user cancellation before allowing the cleanup to fail. Whether
    // that reaches the transport before failure is itself under test.
    final observed = Completer<Object>();
    final observedStack = Completer<StackTrace>();
    subscription.cancel().then((_) {
      observed.complete(StateError('cancel unexpectedly succeeded'));
      observedStack.complete(StackTrace.current);
    }, onError: (Object error, StackTrace stack) {
      observed.complete(error);
      observedStack.complete(stack);
    });
    gateway.releaseCancel.complete();

    expect(await observed.future.timeout(_limit), same(gateway.failure));
    expect((await observedStack.future.timeout(_limit)).toString(),
        gateway.failureStack.toString());
    expect(gateway.cancelCount, 1);
    expect(gateway.paths, ['ai/assistant/turn/stream']);
    expect(values, isEmpty);
    expect(errors, isEmpty);
    expect(done.isCompleted, isFalse);
  });
}
