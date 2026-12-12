import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/data/api_client.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_transport.dart';

// Synthetic review-only probe: user requests cancellation before releasing
// a successful, gated primary cleanup. It does not directly observe when the
// cancellation reaches the transport's internal onCancel callback.
const _limit = Duration(seconds: 5);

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
  test('cancel requested during gated successful switch cleanup', () async {
    final gateway = _Gateway();
    final values = <String>[];
    final errors = <Object>[];
    var done = false;
    final subscription = BackendAiTransport(gateway).assistantTurnStream(
      history: const [],
      message: 'synthetic',
      clientLocale: 'en',
      languageName: 'English',
    ).listen(values.add, onError: (Object error) => errors.add(error),
        onDone: () => done = true);
    addTearDown(() async {
      if (!gateway.release.isCompleted) gateway.release.complete();
      await subscription.cancel().timeout(_limit);
      if (!gateway.primary.isClosed) await gateway.primary.close().timeout(_limit);
    });

    await gateway.listening.future.timeout(_limit);
    gateway.primary.addError(const ApiException(
        statusCode: 404, code: 'NOT_FOUND', message: 'synthetic'));
    await gateway.cancelStarted.future.timeout(_limit);
    expect(gateway.cancels, 1);
    expect(gateway.paths, ['ai/assistant/turn/stream']);

    final cancellation = subscription.cancel();
    gateway.release.complete();
    await cancellation.timeout(_limit);
    expect(gateway.cancels, 1);
    expect(gateway.paths, ['ai/assistant/turn/stream']);
    expect(values, isEmpty);
    expect(errors, isEmpty);
    expect(done, isFalse);
  });
}
