import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_transport.dart';

// Review-only contract probe. Cleanup is deliberately held until after the
// listener's terminal event. This covers successful cleanup only.
const _limit = Duration(seconds: 5);

class _Gateway implements AiBackendGateway {
  final listening = Completer<void>();
  final cancelStarted = Completer<void>();
  final release = Completer<void>();
  final cleanupFinished = Completer<void>();
  final paths = <String>[];
  int cancels = 0;

  late final StreamController<String> primary = StreamController<String>(
    onListen: () => listening.complete(),
    onCancel: () async {
      cancels++;
      cancelStarted.complete();
      await release.future;
      cleanupFinished.complete();
    },
  );

  @override
  Future<Object?> post(String path, {Object? body}) =>
      Future<Object?>.error(StateError('unexpected post'));

  @override
  Stream<String> postEventStream(String path,
      {Object? body, required Duration timeout}) {
    paths.add(path);
    if (paths.length != 1) throw StateError('unexpected fallback');
    return primary.stream;
  }
}

void main() {
  test('terminal event is delivered while source cleanup is pending', () async {
    final gateway = _Gateway();
    final values = <String>[];
    final errors = <Object>[];
    final done = Completer<void>();
    final subscription = BackendAiTransport(gateway).assistantTurnStream(
      history: const [], message: 'synthetic', clientLocale: 'en',
      languageName: 'English',
    ).listen(values.add, onError: (Object error) => errors.add(error),
        onDone: done.complete);
    addTearDown(() async {
      if (!gateway.release.isCompleted) gateway.release.complete();
      await subscription.cancel().timeout(_limit);
      if (!gateway.primary.isClosed) await gateway.primary.close().timeout(_limit);
    });

    await gateway.listening.future.timeout(_limit);
    gateway.primary.add('{"text":"synthetic reply"}');
    gateway.primary.add('[DONE]');
    await gateway.cancelStarted.future.timeout(_limit);
    expect(gateway.cleanupFinished.isCompleted, isFalse);
    expect(gateway.release.isCompleted, isFalse);
    await done.future.timeout(_limit);
    expect(gateway.release.isCompleted, isFalse);
    expect(gateway.cleanupFinished.isCompleted, isFalse);
    expect(values, ['synthetic reply']);
    expect(errors, isEmpty);
    expect(gateway.paths, ['ai/assistant/turn/stream']);
    expect(gateway.cancels, 1);

    gateway.release.complete();
    await gateway.cleanupFinished.future.timeout(_limit);
    expect(gateway.cancels, 1);
  });
}
