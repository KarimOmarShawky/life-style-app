import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/data/api_client.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_transport.dart';

const _limit = Duration(seconds: 5);

class _Gateway implements AiBackendGateway {
  final primaryListening = Completer<void>();
  final fallbackListening = Completer<void>();
  final fallbackCancelStarted = Completer<void>();
  final releaseFallbackCancel = Completer<void>();
  final failure = StateError('synthetic fallback cleanup failure');
  final failureStack = StackTrace.fromString('synthetic fallback stack');
  final paths = <String>[];
  int primaryCancels = 0;
  int fallbackCancels = 0;

  late final StreamController<String> primary = StreamController<String>(
    onListen: () => primaryListening.complete(),
    onCancel: () { primaryCancels++; },
  );
  late final StreamController<String> fallback = StreamController<String>(
    onListen: () => fallbackListening.complete(),
    onCancel: () async {
      fallbackCancels++;
      fallbackCancelStarted.complete();
      await releaseFallbackCancel.future;
      Error.throwWithStackTrace(failure, failureStack);
    },
  );

  @override
  Future<Object?> post(String path, {Object? body}) =>
      Future<Object?>.error(StateError('unexpected post'));

  @override
  Stream<String> postEventStream(String path,
      {Object? body, required Duration timeout}) {
    paths.add(path);
    return paths.length == 1 ? primary.stream : fallback.stream;
  }
}

void main() {
  test('attached fallback: user cancel returns its gated cleanup failure once',
      () async {
    final gateway = _Gateway();
    final values = <String>[];
    final errors = <Object>[];
    final subscription = BackendAiTransport(gateway).assistantTurnStream(
      history: const [], message: 'synthetic', clientLocale: 'en',
      languageName: 'English',
    ).listen(values.add, onError: (Object error) => errors.add(error));
    addTearDown(() async {
      if (!gateway.releaseFallbackCancel.isCompleted) {
        gateway.releaseFallbackCancel.complete();
      }
      await subscription.cancel().timeout(_limit).catchError((Object _) {});
      if (!gateway.primary.isClosed) await gateway.primary.close().timeout(_limit);
      if (!gateway.fallback.isClosed) await gateway.fallback.close().timeout(_limit);
    });

    await gateway.primaryListening.future.timeout(_limit);
    gateway.primary.addError(const ApiException(
        statusCode: 404, code: 'NOT_FOUND', message: 'synthetic'));
    await gateway.fallbackListening.future.timeout(_limit);
    final observed = Completer<Object>();
    final stack = Completer<StackTrace>();
    subscription.cancel().then((_) {
      observed.complete(StateError('cancel unexpectedly succeeded'));
      stack.complete(StackTrace.current);
    }, onError: (Object error, StackTrace trace) {
      observed.complete(error);
      stack.complete(trace);
    });
    await gateway.fallbackCancelStarted.future.timeout(_limit);
    expect(gateway.primaryCancels, 1);
    expect(gateway.fallbackCancels, 1);
    gateway.releaseFallbackCancel.complete();
    expect(await observed.future.timeout(_limit), same(gateway.failure));
    expect((await stack.future.timeout(_limit)).toString(),
        gateway.failureStack.toString());
    expect(gateway.paths, ['ai/assistant/turn/stream', 'ai/chat/stream']);
    expect(values, isEmpty);
    expect(errors, isEmpty);
    expect(gateway.fallbackCancels, 1);
  });
}
