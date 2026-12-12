import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/data/api_client.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_transport.dart';

// Review-only synthetic probe. The child Zone records uncaught asynchronous
// errors in the test; it is not installed in the application.
const _limit = Duration(seconds: 5);
const _candidate = bool.fromEnvironment('EXPECT_CANDIDATE');
const _marker = 'synthetic synchronous cleanup stack';

class _Gateway implements AiBackendGateway {
  final listening = Completer<void>();
  final failure = StateError('synthetic synchronous cleanup failure');
  final failureStack = StackTrace.fromString(_marker);
  final paths = <String>[];
  int cancels = 0;

  late final StreamController<String> primary = StreamController<String>(
    onListen: () => listening.complete(),
    onCancel: () {
      cancels++;
      Error.throwWithStackTrace(failure, failureStack);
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
  test('404 switch with synchronous primary onCancel throw', () async {
    final errors = <Object>[];
    final stacks = <StackTrace>[];
    final zoneErrors = <Object>[];
    final values = <String>[];
    final done = Completer<void>();
    late _Gateway gateway;
    late StreamSubscription<String> subscription;

    runZoned(() {
      gateway = _Gateway();
      subscription = BackendAiTransport(gateway).assistantTurnStream(
        history: const [], message: 'synthetic', clientLocale: 'en',
        languageName: 'English',
      ).listen(values.add, onError: (Object error, StackTrace stack) {
        errors.add(error);
        stacks.add(stack);
      }, onDone: done.complete);
    }, zoneSpecification: ZoneSpecification(
      handleUncaughtError: (self, parent, zone, error, stack) {
        zoneErrors.add(error);
      },
    ));
    addTearDown(() async {
      await subscription.cancel().timeout(_limit);
      if (!gateway.primary.isClosed) await gateway.primary.close().timeout(_limit);
    });

    await gateway.listening.future.timeout(_limit);
    gateway.primary.addError(const ApiException(
        statusCode: 404, code: 'NOT_FOUND', message: 'synthetic'));
    await done.future.timeout(_limit);
    // Checkpoint only: this cannot prove that no error could ever arrive later.
    await Future<void>.value();
    expect(gateway.cancels, 1);
    expect(gateway.paths, ['ai/assistant/turn/stream']);
    expect(values, isEmpty);
    expect(errors, hasLength(1));
    expect(stacks, hasLength(1));
    expect(zoneErrors, isEmpty);
    if (_candidate) {
      expect(errors.single, isA<AiTransportException>()
          .having((error) => error.code, 'code', 'stream_failed'));
      expect(identical(errors.single, gateway.failure), isFalse);
      expect(stacks.single.toString(), isNot(contains(_marker)));
    } else {
      expect(errors.single, same(gateway.failure));
      expect(stacks.single.toString(), gateway.failureStack.toString());
    }
  });
}
