import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_service.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_transport.dart';

const _limit = Duration(seconds: 5);

class _UnusedGateway implements AiBackendGateway {
  @override
  Future<Object?> post(String path, {Object? body}) =>
      Future<Object?>.error(StateError('unexpected post'));

  @override
  Stream<String> postEventStream(String path,
          {Object? body, required Duration timeout}) =>
      Stream<String>.error(StateError('unexpected gateway stream'));
}

class _DirectTransport extends BackendAiTransport {
  _DirectTransport(this.create) : super(_UnusedGateway());
  final Stream<String> Function() create;

  @override
  Stream<String> assistantTurnStream({
    required List<ChatMessage> history,
    required String message,
    required String clientLocale,
    required String languageName,
    List<String> contextScopes = const [],
    Duration timeout = const Duration(seconds: 60),
    bool Function()? sessionIsCurrent,
  }) =>
      create();
}

Stream<String> _turn(AiService service) => service.streamAssistantTurn(
      conversationHistory: const [],
      newMessage: 'synthetic',
      clientLocale: 'en',
    );

// Explicitly permits invoking saved callbacks after cancel to simulate an
// adversarial source; a normal StreamController suppresses such callbacks.
class _ControlledStream extends Stream<String> {
  _ControlledStream({this.duringListen, this.cleanupGate});
  final void Function()? duringListen;
  final Future<void>? cleanupGate;
  final opened = Completer<void>();
  final cancelled = Completer<void>();
  late final StreamController<String> _controller = StreamController<String>(
    onListen: () {
      opened.complete();
      duringListen?.call();
    },
    onCancel: () {
      cancelled.complete();
      return cleanupGate ?? Future<void>.value();
    },
  );
  void Function(String)? _data;
  Function? _error;
  void Function()? _done;

  @override
  StreamSubscription<String> listen(void Function(String)? onData,
      {Function? onError, void Function()? onDone, bool? cancelOnError}) {
    _data = onData;
    _error = onError;
    _done = onDone;
    return _controller.stream.listen(onData,
        onError: onError, onDone: onDone, cancelOnError: cancelOnError);
  }

  void sendLateCallbacks() {
    _data?.call('late');
    final error = _error;
    if (error != null) {
      Function.apply(error, [StateError('late error'), StackTrace.current]);
    }
    _done?.call();
  }

  Future<void> close() => _controller.close();
}

void main() {
  test('cancel during attachment waits for asynchronous upstream cleanup',
      () async {
    late StreamSubscription<String> subscription;
    Future<void>? cancellation;
    final releaseCleanup = Completer<void>();
    final source = _ControlledStream(
      cleanupGate: releaseCleanup.future,
      duringListen: () {
        cancellation = subscription.cancel();
      },
    );
    addTearDown(() async {
      if (!releaseCleanup.isCompleted) {
        releaseCleanup.complete();
      }
      await source.close().timeout(_limit);
    });
    final service =
        AiService.forTesting(transport: _DirectTransport(() => source));
    final values = <String>[];
    subscription = _turn(service).listen(values.add);
    await source.opened.future.timeout(_limit);
    final result = cancellation;
    expect(result, isNotNull);
    var completed = false;
    final observed = result!.then((_) => completed = true);
    await source.cancelled.future.timeout(_limit);
    // Give an erroneously completed cancellation a chance to propagate while
    // cleanup remains blocked, without making the five-second limit a policy.
    await Future<void>.delayed(Duration.zero);
    expect(completed, isFalse);
    releaseCleanup.complete();
    await observed.timeout(_limit);
    expect(completed, isTrue);
    expect(values, isEmpty);
    expect(service.isPaused, isFalse);
  });

  test('late callbacks neither deliver events nor alter breaker count',
      () async {
    final source = _ControlledStream();
    addTearDown(() async => source.close().timeout(_limit));
    var calls = 0;
    final transport = _DirectTransport(() {
      calls++;
      if (calls == 3) {
        return source;
      }
      return Stream<String>.error(StateError('real failure'));
    });
    final service = AiService.forTesting(transport: transport);
    for (var i = 0; i < 2; i++) {
      await expectLater(_turn(service).toList().timeout(_limit),
          throwsA(isA<AiStreamingException>()));
    }
    expect(service.isPaused, isFalse);
    final values = <String>[];
    final errors = <Object>[];
    var done = false;
    final subscription = _turn(service).listen(values.add,
        onError: (Object error) => errors.add(error),
        onDone: () => done = true);
    await source.opened.future.timeout(_limit);
    await subscription.cancel().timeout(_limit);
    expect(source.cancelled.isCompleted, isTrue);
    source.sendLateCallbacks();
    await Future<void>.delayed(Duration.zero);
    expect(values, isEmpty);
    expect(errors, isEmpty);
    expect(done, isFalse);
    // A counted late error would reach the threshold prematurely.
    expect(service.isPaused, isFalse);
    await expectLater(_turn(service).toList().timeout(_limit),
        throwsA(isA<AiStreamingException>()));
    expect(calls, 4);
    // A late data/done callback must not reset the two prior failures either.
    expect(service.isPaused, isTrue);
  });
}
