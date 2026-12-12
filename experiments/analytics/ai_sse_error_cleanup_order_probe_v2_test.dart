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
      var listenerCancelComplete = false;
      Object? listenerCancelError;
      listener.cancel().then((_) { listenerCancelComplete = true; },
          onError: (Object error, StackTrace stack) { listenerCancelError = error; });
      // Closing the cancelled synthetic body is cleanup only; never await a
      // future from fake time without pumping its zone.
      var bodyCloseComplete = false;
      Object? bodyCloseError;
      body.close().then((_) { bodyCloseComplete = true; },
          onError: (Object error, StackTrace stack) { bodyCloseError = error; });
      for (var i = 0; i < 30; i++) { await tester.pump(Duration.zero); }
      print('PROBE close_first=$closeBeforeCleanup final '
          'listener_cancel=$listenerCancelComplete body_close=$bodyCloseComplete '
          'listener_error=${listenerCancelError != null} body_error=${bodyCloseError != null}');
      expect(cleanupStarted, isTrue);
      expect(beforeRelease.where((e) => e == 'error').length, 1);
      expect(beforeRelease.contains('cancel_complete'), isFalse);
      expect(beforeRelease.contains('done'), closeBeforeCleanup);
      expect(cancelCompleted, isTrue);
      expect(events.where((e) => e == 'done').length, 1);
      expect(events.indexOf('error'), lessThan(events.indexOf('done')));
      expect(listenerCancelError, isNull);
      expect(bodyCloseError, isNull);
      expect(listenerCancelComplete, isTrue, reason: 'Diagnostic harness cleanup after bounded fake pumps');
      expect(bodyCloseComplete, isTrue, reason: 'Diagnostic body close after bounded fake pumps');
    }, timeout: const Timeout(Duration(seconds: 30)));
  }
}
