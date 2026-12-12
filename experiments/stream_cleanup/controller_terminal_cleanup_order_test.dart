import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

// Characterization only: direct single-subscription controller, no app layers.
const limit = Duration(seconds: 5);

void main() {
  test('characterize direct controller close with pending cleanup', () async {
    final events = <String>[];
    final values = <int>[];
    final errors = <Object>[];
    final started = Completer<void>();
    final release = Completer<void>();
    final finished = Completer<void>();
    final done = Completer<void>();
    var cancels = 0;
    final source = StreamController<int>(onCancel: () async {
      cancels++;
      events.add('cleanup started');
      started.complete();
      await release.future;
      events.add('cleanup finished');
      finished.complete();
    });
    final subscription = source.stream.listen(
      (value) { values.add(value); events.add('listener value'); },
      onError: (Object error) { errors.add(error); events.add('listener error'); },
      onDone: () { events.add('listener done'); done.complete(); },
    );
    addTearDown(() async {
      if (!release.isCompleted) release.complete();
      await subscription.cancel().timeout(limit);
      if (!source.isClosed) await source.close().timeout(limit);
    });
    try {
      source.add(42);
      final closed = source.close();
      await started.future.timeout(limit,
          onTimeout: () => throw TimeoutException('cleanup started checkpoint'));
      expect(release.isCompleted, isFalse);
      expect(finished.isCompleted, isFalse);
      var doneBeforeRelease = done.isCompleted;
      if (!doneBeforeRelease) {
        try {
          await done.future.timeout(limit);
          doneBeforeRelease = true;
        } on TimeoutException {
          events.add('listener done not observed before release');
        }
      }
      expect(release.isCompleted, isFalse);
      expect(finished.isCompleted, isFalse);
      events.add('release cleanup');
      release.complete();
      await finished.future.timeout(limit,
          onTimeout: () => throw TimeoutException('cleanup finished checkpoint'));
      await closed.timeout(limit,
          onTimeout: () => throw TimeoutException('controller close checkpoint'));
      await done.future.timeout(limit,
          onTimeout: () => throw TimeoutException('listener done checkpoint'));
      expect(values, [42]);
      expect(errors, isEmpty);
      expect(cancels, 1);
      print('CHECKPOINT done before release: $doneBeforeRelease');
    } finally {
      print('CHECKPOINT events: ${events.join(' -> ')}');
    }
  });
}
