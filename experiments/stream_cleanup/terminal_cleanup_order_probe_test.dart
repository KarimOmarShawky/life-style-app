import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_transport.dart';

// Characterization only: retain the separate contract test's expectations.
// Timeouts identify a blocked checkpoint, not a proof of behavior forever.
const _limit = Duration(seconds: 5);

class _Gateway implements AiBackendGateway {
  final listening = Completer<void>();
  final cancelStarted = Completer<void>();
  final release = Completer<void>();
  final cleanupFinished = Completer<void>();
  final events = <String>[];
  final paths = <String>[];
  int cancels = 0;

  late final StreamController<String> primary = StreamController<String>(
    onListen: () { events.add('primary listening'); listening.complete(); },
    onCancel: () async {
      cancels++;
      events.add('primary cleanup started');
      cancelStarted.complete();
      await release.future;
      events.add('primary cleanup finished');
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
  test('characterize terminal and pending cleanup checkpoints', () async {
    final gateway = _Gateway();
    final values = <String>[];
    final errors = <Object>[];
    final done = Completer<void>();
    final subscription = BackendAiTransport(gateway).assistantTurnStream(
      history: const [], message: 'synthetic', clientLocale: 'en',
      languageName: 'English',
    ).listen((value) {
      values.add(value);
      gateway.events.add('listener value');
    }, onError: (Object error) {
      errors.add(error);
      gateway.events.add('listener error');
    }, onDone: () {
      gateway.events.add('listener done');
      done.complete();
    });
    addTearDown(() async {
      if (!gateway.release.isCompleted) gateway.release.complete();
      await subscription.cancel().timeout(_limit);
      if (!gateway.primary.isClosed) await gateway.primary.close().timeout(_limit);
    });

    await gateway.listening.future.timeout(_limit,
        onTimeout: () => throw TimeoutException('primary listening checkpoint'));
    gateway.primary.add('{"text":"synthetic reply"}');
    gateway.primary.add('[DONE]');
    try {
      await gateway.cancelStarted.future.timeout(_limit,
          onTimeout: () => throw TimeoutException('cleanup started checkpoint'));
      expect(gateway.cleanupFinished.isCompleted, isFalse);
      expect(gateway.release.isCompleted, isFalse);
      var doneBeforeRelease = done.isCompleted;
      if (!doneBeforeRelease) {
        try {
          await done.future.timeout(_limit);
          doneBeforeRelease = true;
        } on TimeoutException {
          // Observation only; the independent contract probe remains failed.
          gateway.events.add('listener done not observed before release');
        }
      }
      expect(gateway.release.isCompleted, isFalse);
      expect(gateway.cleanupFinished.isCompleted, isFalse);
      gateway.events.add('release cleanup');
      gateway.release.complete();
      await gateway.cleanupFinished.future.timeout(_limit,
          onTimeout: () => throw TimeoutException('cleanup finished checkpoint'));
      await done.future.timeout(_limit,
          onTimeout: () => throw TimeoutException('listener done after release checkpoint'));
      expect(values, ['synthetic reply']);
      expect(errors, isEmpty);
      expect(gateway.paths, ['ai/assistant/turn/stream']);
      expect(gateway.cancels, 1);
      print('CHECKPOINT done before release: $doneBeforeRelease');
    } finally {
      print('CHECKPOINT events: ${gateway.events.join(' -> ')}');
    }
  });
}
