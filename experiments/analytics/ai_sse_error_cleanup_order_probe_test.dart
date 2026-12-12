// Synthetic ordering model, not production transport/service or a real socket.
import 'dart:async';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final closeBeforeCleanup in [false, true]) {
    testWidgets('controlled ordering closeBeforeCleanup=$closeBeforeCleanup',
        (tester) async {
      final gate = Completer<void>();
      final events = <String>[];
      var cleanupStarted = false;
      var cancelCompleted = false;
      // Identical synthetic body and cleanup gate in both cases.
      late StreamController<String> body;
      body = StreamController<String>(onCancel: () {
        cleanupStarted = true;
        events.add('cleanup_start');
        return gate.future;
      });
      final source = body.stream.listen((_) {}, onError: (Object _) {});
      final output = StreamController<String>();
      final listener = output.stream.listen((_) {}, onError: (Object _) {
        events.add('error');
      }, onDone: () { events.add('done'); }, cancelOnError: false);
      body.add('identical synthetic body');
      await tester.pump(Duration.zero);
      output.addError(StateError('synthetic'));
      final cleanup = source.cancel();
      cleanup.then((_) { cancelCompleted = true; events.add('cancel_complete'); });
      if (closeBeforeCleanup) {
        unawaited(output.close());
      } else {
        unawaited(cleanup.then((_) { unawaited(output.close()); }));
      }
      for (var i = 0; i < 10; i++) { await tester.pump(Duration.zero); }
      print('PROBE close_first=$closeBeforeCleanup before_release events=$events '
          'cleanup_started=$cleanupStarted cancel_complete=$cancelCompleted');
      final beforeRelease = List<String>.from(events);
      gate.complete();
      for (var i = 0; i < 10; i++) { await tester.pump(Duration.zero); }
      print('PROBE close_first=$closeBeforeCleanup after_release events=$events '
          'cancel_complete=$cancelCompleted');
      expect(cleanupStarted, isTrue);
      expect(beforeRelease.where((e) => e == 'error').length, 1);
      expect(beforeRelease.contains('cancel_complete'), isFalse);
      expect(beforeRelease.contains('done'), closeBeforeCleanup);
      expect(cancelCompleted, isTrue);
      expect(events.where((e) => e == 'done').length, 1);
      expect(events.indexOf('error'), lessThan(events.indexOf('done')));
      await listener.cancel();
    }, timeout: const Timeout(Duration(seconds: 30)));
  }
}
