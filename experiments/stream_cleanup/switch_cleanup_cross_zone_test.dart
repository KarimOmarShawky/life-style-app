import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/data/api_client.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_transport.dart';

// Synthetic probe: the cancellation future is created in the subscription
// zone, then completed with an error from a different error zone. This is not
// a test of a Future created in one error zone and awaited in another.
const _limit = Duration(seconds: 5);
const _candidate = bool.fromEnvironment('EXPECT_CANDIDATE');
const _marker = 'synthetic cross-zone cleanup stack';

class _Gateway implements AiBackendGateway {
  final listening = Completer<void>();
  final cancelStarted = Completer<void>();
  final release = Completer<void>();
  final failure = StateError('synthetic cross-zone cleanup failure');
  final failureStack = StackTrace.fromString(_marker);
  final paths = <String>[];
  Zone? cancelZone;
  int cancels = 0;

  late final StreamController<String> primary = StreamController<String>(
    onListen: () => listening.complete(),
    onCancel: () {
      cancels++;
      cancelZone = Zone.current;
      cancelStarted.complete();
      return release.future;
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
    return Stream<String>.fromIterable(['{"text":"unexpected"}', '[DONE]']);
  }
}

void main() {
  test('switch cleanup failure completed from another error zone', () async {
    final listenerErrors = <Object>[];
    final stacks = <StackTrace>[];
    final values = <String>[];
    final ownerZoneErrors = <Object>[];
    final releaseZoneErrors = <Object>[];
    final done = Completer<void>();
    late _Gateway gateway;
    late StreamSubscription<String> subscription;
    late Zone ownerZone;
    late Zone releaseZone;

    runZoned(() {
      ownerZone = Zone.current;
      gateway = _Gateway();
      subscription = BackendAiTransport(gateway).assistantTurnStream(
        history: const [], message: 'synthetic', clientLocale: 'en',
        languageName: 'English',
      ).listen(values.add, onError: (Object error, StackTrace stack) {
        listenerErrors.add(error);
        stacks.add(stack);
      }, onDone: done.complete);
    }, zoneSpecification: ZoneSpecification(
      handleUncaughtError: (self, parent, zone, error, stack) {
        ownerZoneErrors.add(error);
      },
    ));
    addTearDown(() async {
      if (!gateway.release.isCompleted) gateway.release.complete();
      await subscription.cancel().timeout(_limit);
      if (!gateway.primary.isClosed) await gateway.primary.close().timeout(_limit);
    });

    await gateway.listening.future.timeout(_limit);
    gateway.primary.addError(const ApiException(
        statusCode: 404, code: 'NOT_FOUND', message: 'synthetic'));
    await gateway.cancelStarted.future.timeout(_limit);
    expect(gateway.cancelZone, same(ownerZone));
    expect(done.isCompleted, isFalse);
    expect(gateway.paths, ['ai/assistant/turn/stream']);

    runZoned(() {
      releaseZone = Zone.current;
      gateway.release.completeError(gateway.failure, gateway.failureStack);
    }, zoneSpecification: ZoneSpecification(
      handleUncaughtError: (self, parent, zone, error, stack) {
        releaseZoneErrors.add(error);
      },
    ));
    expect(identical(ownerZone, releaseZone), isFalse);
    await done.future.timeout(_limit);
    // A checkpoint, not proof that no later asynchronous error is possible.
    await Future<void>.value();
    expect(gateway.cancels, 1);
    expect(gateway.paths, ['ai/assistant/turn/stream']);
    expect(values, isEmpty);
    expect(listenerErrors, hasLength(1));
    expect(stacks, hasLength(1));
    expect(ownerZoneErrors, isEmpty);
    expect(releaseZoneErrors, isEmpty);
    if (_candidate) {
      expect(listenerErrors.single, isA<AiTransportException>()
          .having((error) => error.code, 'code', 'stream_failed'));
      expect(identical(listenerErrors.single, gateway.failure), isFalse);
      expect(stacks.single.toString(), isNot(contains(_marker)));
    } else {
      expect(listenerErrors.single, same(gateway.failure));
      expect(stacks.single.toString(), gateway.failureStack.toString());
    }
  });
}
