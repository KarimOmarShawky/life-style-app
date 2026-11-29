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
  int calls = 0;

  @override
  Stream<String> assistantTurnStream({
    required List<ChatMessage> history,
    required String message,
    required String clientLocale,
    required String languageName,
    List<String> contextScopes = const [],
    Duration timeout = const Duration(seconds: 60),
    bool Function()? sessionIsCurrent,
  }) {
    calls++;
    return create();
  }
}

class _ThrowOnListen extends Stream<String> {
  @override
  StreamSubscription<String> listen(void Function(String)? onData,
      {Function? onError, void Function()? onDone, bool? cancelOnError}) {
    throw StateError('listen failed');
  }
}

Stream<String> _turn(AiService service) => service.streamAssistantTurn(
      conversationHistory: const [],
      newMessage: 'synthetic',
      clientLocale: 'en',
    );

void main() {
  test('immediate cancellation prevents source creation', () async {
    final transport =
        _DirectTransport(() => Stream<String>.value('unexpected'));
    final service = AiService.forTesting(transport: transport);
    final subscription = _turn(service).listen((_) {});
    await subscription.cancel().timeout(_limit);
    await Future<void>.delayed(Duration.zero);
    expect(transport.calls, 0);
    expect(service.isPaused, isFalse);
  });

  test('open source cancellation reaches upstream before source close',
      () async {
    final opened = Completer<void>();
    final cancelled = Completer<void>();
    final source = StreamController<String>(
      onListen: () => opened.complete(),
      onCancel: () => cancelled.complete(),
    );
    addTearDown(() async {
      if (!source.isClosed) {
        await source.close().timeout(_limit);
      }
    });
    final transport = _DirectTransport(() => source.stream);
    final service = AiService.forTesting(transport: transport);
    final events = <String>[];
    final errors = <Object>[];
    final subscription = _turn(service)
        .listen(events.add, onError: (Object error) => errors.add(error));
    await opened.future.timeout(_limit);
    await subscription.cancel().timeout(_limit);
    expect(cancelled.isCompleted, isTrue);
    expect(source.isClosed, isFalse);
    expect(events, isEmpty);
    expect(errors, isEmpty);
    expect(service.isPaused, isFalse);
  });

  test('normal empty source still reports empty_response', () async {
    final transport = _DirectTransport(() => const Stream<String>.empty());
    final service = AiService.forTesting(transport: transport);
    await expectLater(
      _turn(service).toList(),
      throwsA(isA<AiStreamingException>()
          .having((e) => e.code, 'code', 'empty_response')),
    );
  });

  test('successful source forwards chunks and completes', () async {
    final transport =
        _DirectTransport(() => Stream<String>.fromIterable(['a', 'b']));
    final service = AiService.forTesting(transport: transport);
    expect(await _turn(service).toList().timeout(_limit), ['a', 'b']);
    expect(service.isPaused, isFalse);
  });

  test('transport denial is forwarded without tripping breaker', () async {
    final transport = _DirectTransport(() =>
        Stream<String>.error(const AiTransportException('consent_required')));
    final service = AiService.forTesting(transport: transport);
    for (var i = 0; i < 3; i++) {
      await expectLater(
        _turn(service).toList(),
        throwsA(isA<AiStreamingException>()
            .having((e) => e.code, 'code', 'consent_required')),
      );
    }
    expect(service.isPaused, isFalse);
  });
  test('pause and resume reach an open upstream source', () async {
    final opened = Completer<void>();
    final paused = Completer<void>();
    final resumed = Completer<void>();
    final source = StreamController<String>(
      onListen: () => opened.complete(),
      onPause: () => paused.complete(),
      onResume: () => resumed.complete(),
    );
    addTearDown(() async {
      if (!source.isClosed) {
        await source.close().timeout(_limit);
      }
    });
    final service =
        AiService.forTesting(transport: _DirectTransport(() => source.stream));
    final subscription = _turn(service).listen((_) {});
    await opened.future.timeout(_limit);
    subscription.pause();
    await paused.future.timeout(_limit);
    subscription.resume();
    await resumed.future.timeout(_limit);
    await subscription.cancel().timeout(_limit);
  });

  test('upstream cancellation failure reaches the caller', () async {
    final opened = Completer<void>();
    final source = StreamController<String>(
      onListen: () => opened.complete(),
      onCancel: () => Future<void>.error(StateError('cancel failed')),
    );
    addTearDown(() async {
      if (!source.isClosed) {
        await source.close().timeout(_limit);
      }
    });
    final service =
        AiService.forTesting(transport: _DirectTransport(() => source.stream));
    final subscription = _turn(service).listen((_) {});
    await opened.future.timeout(_limit);
    await expectLater(subscription.cancel().timeout(_limit), throwsStateError);
    expect(service.isPaused, isFalse);
  });

  test('stale session before listen does not dispatch', () async {
    final transport =
        _DirectTransport(() => Stream<String>.value('unexpected'));
    final service = AiService.forTesting(transport: transport);
    final turn = service.streamAssistantTurn(
      conversationHistory: const [],
      newMessage: 'synthetic',
      clientLocale: 'en',
      sessionIsCurrent: () => false,
    );
    await expectLater(
        turn.toList().timeout(_limit),
        throwsA(isA<AiStreamingException>()
            .having((e) => e.code, 'code', 'unauthenticated')));
    expect(transport.calls, 0);
    expect(service.isPaused, isFalse);
  });

  test('session invalidated while source open rejects later chunk', () async {
    var current = true;
    final opened = Completer<void>();
    final source = StreamController<String>(onListen: () => opened.complete());
    addTearDown(() async {
      if (!source.isClosed) {
        await source.close().timeout(_limit);
      }
    });
    final service =
        AiService.forTesting(transport: _DirectTransport(() => source.stream));
    final turn = service.streamAssistantTurn(
      conversationHistory: const [],
      newMessage: 'synthetic',
      clientLocale: 'en',
      sessionIsCurrent: () => current,
    );
    final collected = turn.toList();
    final expected = expectLater(
        collected,
        throwsA(isA<AiStreamingException>()
            .having((e) => e.code, 'code', 'unauthenticated')));
    await opened.future.timeout(_limit);
    current = false;
    source.add('must not be delivered');
    await expected.timeout(_limit);
    expect(service.isPaused, isFalse);
  });

  test('synchronous source creation errors are not remapped', () async {
    final transport =
        _DirectTransport(() => throw StateError('source creation'));
    final service = AiService.forTesting(transport: transport);
    await expectLater(
        _turn(service).toList().timeout(_limit), throwsStateError);
    expect(service.isPaused, isFalse);
  });

  test('terminal transport error plus cleanup failure is reported once',
      () async {
    final opened = Completer<void>();
    final zoneFailure = Completer<Object>();
    final errors = <Object>[];
    final done = Completer<void>();
    final source = StreamController<String>(
      onListen: () => opened.complete(),
      onCancel: () => Future<void>.error(StateError('cleanup failed')),
    );
    addTearDown(() async {
      if (!source.isClosed) {
        await source.close().timeout(_limit);
      }
    });
    final service =
        AiService.forTesting(transport: _DirectTransport(() => source.stream));
    final unexpectedZoneErrors = <Object>[];
    runZonedGuarded(() {
      _turn(service).listen((_) {},
          onError: (Object error) {
            errors.add(error);
          },
          onDone: () => done.complete());
    }, (error, stack) {
      if (!zoneFailure.isCompleted) {
        zoneFailure.complete(error);
      } else {
        unexpectedZoneErrors.add(error);
      }
    });
    await opened.future.timeout(_limit);
    source.addError(const AiTransportException('stream_failed'));
    expect(await zoneFailure.future.timeout(_limit), isA<StateError>());
    await done.future.timeout(_limit);
    await Future<void>.delayed(Duration.zero);
    expect(errors, hasLength(1));
    expect(
        errors.single,
        isA<AiStreamingException>()
            .having((e) => e.code, 'code', 'stream_failed'));
    expect(unexpectedZoneErrors, isEmpty);
  });

  test('synchronous listen failures use stream_failed mapping', () async {
    final service = AiService.forTesting(
      transport: _DirectTransport(() => _ThrowOnListen()),
    );
    await expectLater(
      _turn(service).toList().timeout(_limit),
      throwsA(isA<AiStreamingException>()
          .having((e) => e.code, 'code', 'stream_failed')),
    );
    expect(service.isPaused, isFalse);
  });
}
