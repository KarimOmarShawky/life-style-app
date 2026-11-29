import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:lifestyle_mobile/data/api_client.dart';

const _limit = Duration(seconds: 5);

class _Client extends http.BaseClient {
  _Client({this.closeError, this.onClose});
  final Object? closeError;
  final void Function()? onClose;
  int closes = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      Future<http.StreamedResponse>.error(StateError('unexpected send'));

  @override
  void close() {
    closes++;
    onClose?.call();
    final error = closeError;
    if (error != null) throw error;
  }
}

class _PendingClient extends http.BaseClient {
  final started = Completer<void>();
  final response = Completer<http.StreamedResponse>();
  int closes = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    started.complete();
    return response.future;
  }

  @override
  void close() => closes++;
}

Future<void> _case({
  required bool failBody,
  required bool failClient,
  bool bodyFailsOnClose = false,
}) async {
  final listened = Completer<void>();
  final bodyResult = Completer<void>();
  final bodyError = StateError('synthetic body cancel');
  final clientError = StateError('synthetic client close');
  final logs = <String>[];
  final client = _Client(
    closeError: failClient ? clientError : null,
    onClose: bodyFailsOnClose
        ? () => bodyResult.completeError(bodyError, StackTrace.current)
        : null,
  );
  final source = StreamController<int>(
    onListen: listened.complete,
    onCancel: () {
      if (bodyFailsOnClose) return bodyResult.future;
      if (failBody) return Future<void>.error(bodyError, StackTrace.current);
    },
  );
  addTearDown(() async {
    if (!source.isClosed) await source.close().timeout(_limit);
  });
  final operation = ManagedApiEventStream((operation) async {
    operation.ownClient(client);
    await operation.consume<int>(source.stream, (_) => true);
  }, onCleanupLog: logs.add);
  final subscription = operation.stream.listen((_) {});
  await listened.future.timeout(_limit);
  if (failBody || failClient || bodyFailsOnClose) {
    final expected = failBody || bodyFailsOnClose ? bodyError : clientError;
    await expectLater(
      subscription.cancel().timeout(_limit),
      throwsA(same(expected)),
    );
  } else {
    await subscription.cancel().timeout(_limit);
  }
  expect(client.closes, 1);
  expect(source.hasListener, isFalse);
  expect(
      logs,
      failClient && (failBody || bodyFailsOnClose)
          ? ['Event stream cleanup failed']
          : isEmpty);
}

void main() {
  test('body cancellation failure is returned',
      () => _case(failBody: true, failClient: false));
  test('client close failure is returned',
      () => _case(failBody: false, failClient: true));
  test('body failure wins and client failure is logged',
      () => _case(failBody: true, failClient: true));
  test('body failure signalled by close is not silently suppressed',
      () => _case(failBody: false, failClient: false, bodyFailsOnClose: true));

  test('normal source completion followed by cancel does not close twice',
      () async {
    final listened = Completer<void>();
    final done = Completer<void>();
    final client = _Client();
    final body = StreamController<int>(onListen: listened.complete);
    addTearDown(() async {
      if (!body.isClosed) await body.close().timeout(_limit);
    });
    final operation = ManagedApiEventStream((operation) async {
      operation.ownClient(client);
      await operation.consume<int>(body.stream, (_) => true);
    });
    final output = operation.stream.listen((_) {}, onDone: done.complete);
    await listened.future.timeout(_limit);
    await body.close().timeout(_limit);
    await done.future.timeout(_limit);
    await output.cancel().timeout(_limit);
    expect(client.closes, 1);
  });

  test('source close and cancel racing do not close client twice', () async {
    final listened = Completer<void>();
    final client = _Client();
    final body = StreamController<int>(onListen: listened.complete);
    addTearDown(() async {
      if (!body.isClosed) await body.close().timeout(_limit);
    });
    final operation = ManagedApiEventStream((operation) async {
      operation.ownClient(client);
      await operation.consume<int>(body.stream, (_) => true);
    });
    final output = operation.stream.listen((_) {});
    await listened.future.timeout(_limit);
    final closing = body.close();
    final cancellation = output.cancel();
    await Future.wait<void>([closing, cancellation]).timeout(_limit);
    expect(client.closes, 1);
    expect(body.hasListener, isFalse);
  });

  test('API body attachment supports reentrant cancellation and its error',
      () async {
    final expected = StateError('synthetic reentrant body cancellation');
    final expectedStack = StackTrace.current;
    final observedError = Completer<Object>();
    final observedStack = Completer<StackTrace>();
    final client = _Client();
    late StreamSubscription<String> output;
    final body = StreamController<int>(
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
      if (!body.isClosed) await body.close().timeout(_limit);
    });
    final operation = ManagedApiEventStream((operation) async {
      operation.ownClient(client);
      await operation.consume<int>(body.stream, (_) => true);
    });
    output = operation.stream.listen((_) {});
    expect(await observedError.future.timeout(_limit), same(expected));
    expect((await observedStack.future.timeout(_limit)).toString(),
        expectedStack.toString());
    expect(body.hasListener, isFalse);
    expect(client.closes, 1);
  });

  test('late body cleanup failure is safely logged after cancel', () async {
    final client = _PendingClient();
    final logged = Completer<String>();
    final body = StreamController<List<int>>(
      onCancel: () => Future<void>.error(StateError('synthetic cleanup')),
    );
    addTearDown(() async {
      if (!body.isClosed) await body.close().timeout(_limit);
    });
    final operation = ManagedApiEventStream((operation) async {
      operation.ownClient(client);
      await operation.send(
          client,
          http.Request('POST', Uri.parse('https://example.test/')),
          const Duration(seconds: 30));
    }, onCleanupLog: (message) {
      if (!logged.isCompleted) logged.complete(message);
    });
    final events = <String>[];
    final errors = <Object>[];
    final output = operation.stream
        .listen(events.add, onError: (Object error) => errors.add(error));
    await client.started.future.timeout(_limit);
    await output.cancel().timeout(_limit);
    expect(client.closes, 1);
    client.response.complete(http.StreamedResponse(body.stream, 200));
    expect(await logged.future.timeout(_limit), 'Event stream cleanup failed');
    expect(body.hasListener, isFalse);
    expect(events, isEmpty);
    expect(errors, isEmpty);
  });

  test('late send error is safely logged after cancel', () async {
    final client = _PendingClient();
    final logged = Completer<String>();
    final operation = ManagedApiEventStream((operation) async {
      operation.ownClient(client);
      await operation.send(
          client,
          http.Request('POST', Uri.parse('https://example.test/')),
          const Duration(seconds: 30));
    }, onCleanupLog: (message) {
      if (!logged.isCompleted) logged.complete(message);
    });
    final errors = <Object>[];
    final output = operation.stream
        .listen((_) {}, onError: (Object error) => errors.add(error));
    await client.started.future.timeout(_limit);
    await output.cancel().timeout(_limit);
    client.response.completeError(StateError('synthetic late send'));
    expect(await logged.future.timeout(_limit), 'Event stream cleanup failed');
    expect(client.closes, 1);
    expect(errors, isEmpty);
  });

  test('throwing cleanup logger cannot replace body cancellation error',
      () async {
    final listened = Completer<void>();
    final expected = StateError('synthetic body error');
    final expectedStack = StackTrace.current;
    final client = _Client(closeError: StateError('synthetic close error'));
    final source = StreamController<int>(
      onListen: listened.complete,
      onCancel: () => Future<void>.error(expected, expectedStack),
    );
    addTearDown(() async {
      if (!source.isClosed) await source.close().timeout(_limit);
    });
    var logCalls = 0;
    final operation = ManagedApiEventStream((operation) async {
      operation.ownClient(client);
      await operation.consume<int>(source.stream, (_) => true);
    }, onCleanupLog: (_) {
      logCalls++;
      throw StateError('synthetic logging failure');
    });
    final subscription = operation.stream.listen((_) {});
    await listened.future.timeout(_limit);
    Object? observed;
    StackTrace? observedStack;
    try {
      await subscription.cancel().timeout(_limit);
      fail('expected body cleanup error');
    } catch (error, stack) {
      observed = error;
      observedStack = stack;
    }
    expect(observed, same(expected));
    expect(observedStack.toString(), expectedStack.toString());
    expect(logCalls, 1);
    expect(client.closes, 1);
    expect(source.hasListener, isFalse);
  });

  test('timed-out send closes client and discards a late body', () async {
    final client = _PendingClient();
    final bodyCancelled = Completer<void>();
    final body = StreamController<List<int>>(onCancel: bodyCancelled.complete);
    addTearDown(() async {
      if (!body.isClosed) await body.close().timeout(_limit);
    });
    final errors = <Object>[];
    final done = Completer<void>();
    final operation = ManagedApiEventStream((operation) async {
      operation.ownClient(client);
      await operation.send(
        client,
        http.Request('POST', Uri.parse('https://example.test/')),
        const Duration(milliseconds: 20),
      );
    });
    operation.stream.listen((_) {}, onError: (Object error) {
      errors.add(error);
    }, onDone: done.complete);
    await client.started.future.timeout(_limit);
    await done.future.timeout(_limit);
    expect(errors, hasLength(1));
    expect(errors.single, isA<ApiException>());
    expect(client.closes, 1);
    client.response.complete(http.StreamedResponse(body.stream, 200));
    await bodyCancelled.future.timeout(_limit);
    expect(body.hasListener, isFalse);
    expect(client.closes, 1);
    expect(errors, hasLength(1));
  });
}
