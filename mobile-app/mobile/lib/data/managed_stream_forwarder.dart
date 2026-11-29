import 'dart:async';
import 'dart:developer' as developer;

/// A single-subscription forwarding stream. This is an unverified review
/// candidate, not installed in lib. Source creation starts on a microtask so
/// immediate cancellation does not start the source.
Stream<T> managedForward<T>(
  Stream<T> Function() createSource, {
  void Function()? onLateError,
}) {
  late StreamController<T> output;
  StreamSubscription<T>? upstream;
  Completer<void>? attaching;
  Future<void>? cancellation;
  var cancelled = false;
  var paused = false;
  var sourceDone = false;

  Future<void> cancelUpstream() {
    final existing = cancellation;
    if (existing != null) return existing;
    final result = Completer<void>();
    cancellation = result.future;
    Future<void>.sync(() async {
      final pending = attaching;
      if (pending != null) await pending.future;
      final subscription = upstream;
      upstream = null;
      if (subscription != null) await subscription.cancel();
    }).then(result.complete, onError: (Object error, StackTrace stack) {
      result.completeError(error, stack);
    });
    return result.future;
  }

  void start() {
    if (cancelled) return;
    final pending = Completer<void>();
    attaching = pending;
    try {
      final subscription = createSource().listen(
        (value) {
          if (!cancelled) output.add(value);
        },
        onError: (Object error, StackTrace stack) {
          if (!cancelled) output.addError(error, stack);
        },
        onDone: () {
          sourceDone = true;
          if (!cancelled) unawaited(output.close());
        },
      );
      upstream = subscription;
      if (paused && !cancelled) subscription.pause();
    } catch (error, stack) {
      sourceDone = true;
      if (!cancelled) {
        output.addError(error, stack);
        unawaited(output.close());
      } else {
        try {
          final log = onLateError;
          if (log == null) {
            developer.log('Stream forwarding failed after cancellation',
                name: 'managedForward');
          } else {
            log();
          }
        } catch (_) {
          // Logging is best-effort and cannot replace a cleanup error.
        }
      }
    } finally {
      pending.complete();
      attaching = null;
    }
  }

  output = StreamController<T>(
    onListen: () => scheduleMicrotask(start),
    onPause: () {
      paused = true;
      upstream?.pause();
    },
    onResume: () {
      paused = false;
      upstream?.resume();
    },
    onCancel: () {
      cancelled = true;
      if (sourceDone && attaching == null) return null;
      return cancelUpstream();
    },
  );
  return output.stream;
}
