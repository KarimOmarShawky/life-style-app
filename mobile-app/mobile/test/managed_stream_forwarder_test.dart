import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/data/managed_stream_forwarder.dart';

const _limit = Duration(seconds: 5);

class _ThrowingListenStream extends Stream<int> {
  _ThrowingListenStream(this.error, this.stack);
  final Object error;
  final StackTrace stack;

  @override
  StreamSubscription<int> listen(void Function(int)? onData,
      {Function? onError, void Function()? onDone, bool? cancelOnError}) {
    Error.throwWithStackTrace(error, stack);
  }
}

void main() {
  test('immediate cancel prevents source creation', () async {
    var created = false;
    final wrapped = managedForward<int>(() {
      created = true;
      return const Stream<int>.empty();
    });
    await wrapped.listen((_) {}).cancel().timeout(_limit);
    expect(created, isFalse);
  });

  test('cancel reaches source before close', () async {
    final events = <String>[];
    final listening = Completer<void>();
    final source = StreamController<int>.broadcast(
      onListen: listening.complete,
      onCancel: () => events.add('source-onCancel'),
    );
    addTearDown(() async {
      if (!source.isClosed) await source.close().timeout(_limit);
    });
    final subscription =
        managedForward<int>(() => source.stream).listen((_) {});
    await listening.future.timeout(_limit);
    await subscription.cancel().timeout(_limit);
    events.add('source-close');
    await source.close().timeout(_limit);
    expect(events, ['source-onCancel', 'source-close']);
  });

  test('reentrant cancel during source listen cancels the subscription',
      () async {
    final sourceCancelled = Completer<void>();
    final cancellation = Completer<Future<void>>();
    late StreamSubscription<int> output;
    final source = StreamController<int>(
      sync: true,
      onListen: () => cancellation.complete(output.cancel()),
      onCancel: () => sourceCancelled.complete(),
    );
    addTearDown(() async {
      if (!source.isClosed) await source.close().timeout(_limit);
    });
    output = managedForward<int>(() => source.stream).listen((_) {});
    final result = await cancellation.future.timeout(_limit);
    await result.timeout(_limit);
    expect(sourceCancelled.isCompleted, isTrue);
    expect(source.hasListener, isFalse);
  });

  test('source cancellation error and stack reach cancel', () async {
    final listening = Completer<void>();
    final expected = StateError('synthetic cancellation failure');
    final source = StreamController<int>(
      onListen: listening.complete,
      onCancel: () => Future<void>.error(expected, StackTrace.current),
    );
    addTearDown(() async {
      if (!source.isClosed) await source.close().timeout(_limit);
    });
    final subscription =
        managedForward<int>(() => source.stream).listen((_) {});
    await listening.future.timeout(_limit);
    try {
      await subscription.cancel().timeout(_limit);
      fail('expected source cancellation to fail');
    } catch (error, stack) {
      expect(identical(error, expected), isTrue);
      expect(stack.toString(), isNotEmpty);
    }
  });

  test('reentrant cancel returns the source cleanup error and stack', () async {
    final expected = StateError('synthetic reentrant cancel');
    final expectedStack = StackTrace.current;
    final observedError = Completer<Object>();
    final observedStack = Completer<StackTrace>();
    late StreamSubscription<int> output;
    final source = StreamController<int>(
      sync: true,
      onListen: () {
        output.cancel().then((_) {
          observedError.complete(StateError('cancel unexpectedly succeeded'));
          observedStack.complete(StackTrace.current);
        }, onError: (Object error, StackTrace stack) {
          observedError.complete(error);
          observedStack.complete(stack);
        });
      },
      onCancel: () => Future<void>.error(expected, expectedStack),
    );
    addTearDown(() async {
      if (!source.isClosed) await source.close().timeout(_limit);
    });
    output = managedForward<int>(() => source.stream).listen((_) {});
    expect(await observedError.future.timeout(_limit), same(expected));
    expect((await observedStack.future.timeout(_limit)).toString(),
        expectedStack.toString());
    expect(source.hasListener, isFalse);
  });

  test('pause before attachment and resume reach the source', () async {
    final paused = Completer<void>();
    final resumed = Completer<void>();
    final source = StreamController<int>(
      onPause: paused.complete,
      onResume: resumed.complete,
    );
    addTearDown(() async {
      if (!source.isClosed) await source.close().timeout(_limit);
    });
    final output = managedForward<int>(() => source.stream).listen((_) {});
    output.pause();
    await paused.future.timeout(_limit);
    output.resume();
    await resumed.future.timeout(_limit);
    await output.cancel().timeout(_limit);
    expect(source.hasListener, isFalse);
  });

  test('cancel while paused reaches the open source', () async {
    final paused = Completer<void>();
    final cancelled = Completer<void>();
    final source = StreamController<int>(
      onPause: paused.complete,
      onCancel: cancelled.complete,
    );
    addTearDown(() async {
      if (!source.isClosed) await source.close().timeout(_limit);
    });
    final output = managedForward<int>(() => source.stream).listen((_) {});
    output.pause();
    await paused.future.timeout(_limit);
    await output.cancel().timeout(_limit);
    expect(cancelled.isCompleted, isTrue);
    expect(source.isClosed, isFalse);
  });

  test('second listener is rejected', () async {
    var sourceListened = false;
    final source = StreamController<int>(onListen: () => sourceListened = true);
    addTearDown(() async {
      if (!source.isClosed) {
        if (!sourceListened) {
          source.stream.listen((_) {});
        }
        await source.close().timeout(_limit);
      }
    });
    final wrapped = managedForward<int>(() => source.stream);
    final first = wrapped.listen((_) {});
    expect(() => wrapped.listen((_) {}), throwsStateError);
    await first.cancel().timeout(_limit);
  });
  test('synchronous source listen error is forwarded with its stack', () async {
    final expected = StateError('synthetic listen error');
    final expectedStack = StackTrace.current;
    final result = managedForward<int>(
      () => _ThrowingListenStream(expected, expectedStack),
    );
    final observed = Completer<Object>();
    final observedStack = Completer<StackTrace>();
    final done = Completer<void>();
    result.listen((_) {}, onError: (Object error, StackTrace stack) {
      observed.complete(error);
      observedStack.complete(stack);
    }, onDone: done.complete);
    expect(await observed.future.timeout(_limit), same(expected));
    expect((await observedStack.future.timeout(_limit)).toString(),
        expectedStack.toString());
    await done.future.timeout(_limit);
  });
}
