import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/data/managed_stream_forwarder.dart';

// Standalone characterization: source close and a gated successful onCancel.
// It does not replace the transport terminal-before-cleanup contract test.
const _limit = Duration(seconds: 5);

void main() {
  test('characterize forwarder source close and pending cleanup', () async {
    final listening = Completer<void>();
    final cleanupStarted = Completer<void>();
    final release = Completer<void>();
    final cleanupFinished = Completer<void>();
    final done = Completer<void>();
    final events = <String>[];
    final values = <int>[];
    final errors = <Object>[];
    var cancels = 0;
    final source = StreamController<int>(
      onListen: () { events.add('source listening'); listening.complete(); },
      onCancel: () async {
        cancels++;
        events.add('source cleanup started');
        cleanupStarted.complete();
        await release.future;
        events.add('source cleanup finished');
        cleanupFinished.complete();
      },
    );
    final subscription = managedForward<int>(() => source.stream).listen(
      (value) { values.add(value); events.add('listener value'); },
      onError: (Object error) { errors.add(error); events.add('listener error'); },
      onDone: () { events.add('listener done'); done.complete(); },
    );
    addTearDown(() async {
      if (!release.isCompleted) release.complete();
      await subscription.cancel().timeout(_limit);
      if (!source.isClosed) await source.close().timeout(_limit);
    });

    await listening.future.timeout(_limit,
        onTimeout: () => throw TimeoutException('source listening checkpoint'));
    source.add(42);
    final closeFuture = source.close();
    try {
      await cleanupStarted.future.timeout(_limit,
          onTimeout: () => throw TimeoutException('cleanup started checkpoint'));
      expect(release.isCompleted, isFalse);
      expect(cleanupFinished.isCompleted, isFalse);
      var doneBeforeRelease = done.isCompleted;
      if (!doneBeforeRelease) {
        try {
          await done.future.timeout(_limit);
          doneBeforeRelease = true;
        } on TimeoutException {
          events.add('listener done not observed before release');
        }
      }
      expect(release.isCompleted, isFalse);
      expect(cleanupFinished.isCompleted, isFalse);
      events.add('release cleanup');
      release.complete();
      await cleanupFinished.future.timeout(_limit,
          onTimeout: () => throw TimeoutException('cleanup finished checkpoint'));
      await closeFuture.timeout(_limit,
          onTimeout: () => throw TimeoutException('source close checkpoint'));
      await done.future.timeout(_limit,
          onTimeout: () => throw TimeoutException('listener done after release checkpoint'));
      expect(values, [42]);
      expect(errors, isEmpty);
      expect(cancels, 1);
      print('CHECKPOINT done before release: $doneBeforeRelease');
    } finally {
      print('CHECKPOINT events: ${events.join(' -> ')}');
    }
  });
}
