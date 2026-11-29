import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_service.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_transport.dart';

const _limit = Duration(seconds: 5);
final _clock = Stopwatch()..start();
// Diagnostic trace only; retained so the failing stage can be identified.
void _trace(String stage) {
  // ignore: avoid_print
  print('BREAKER PROBE +${_clock.elapsedMilliseconds}ms $stage');
}

Future<T> _wait<T>(String stage, Future<T> future) async {
  _trace('$stage begin');
  try {
    final value = await future.timeout(_limit,
        onTimeout: () => throw TimeoutException('$stage timed out', _limit));
    _trace('$stage complete');
    return value;
  } catch (error) {
    _trace('$stage failed: ${error.runtimeType}');
    rethrow;
  }
}

class _Gateway implements AiBackendGateway {
  final paths = <String>[];
  final opened = Completer<void>();
  final cancelled = Completer<void>();
  late final StreamController<String> live = StreamController<String>(
    onListen: () {
      _trace('gateway live onListen');
      opened.complete();
    },
    onCancel: () {
      _trace('gateway live onCancel');
      cancelled.complete();
    },
  );

  @override
  Future<Object?> post(String path, {Object? body}) =>
      Future<Object?>.error(StateError('unexpected request'));

  @override
  Stream<String> postEventStream(String path,
      {Object? body, required Duration timeout}) {
    paths.add(path);
    _trace('gateway request ${paths.length}: $path');
    if (paths.length == 3) return live.stream;
    return Stream<String>.error(const AiTransportException('stream_failed'));
  }
}

void main() {
  test('cancelled open turn does not count toward the breaker', () async {
    final gateway = _Gateway();
    final service =
        AiService.forTesting(transport: BackendAiTransport(gateway));
    addTearDown(() async {
      if (!gateway.live.isClosed) {
        await _wait('teardown source close', gateway.live.close());
      }
    });

    Stream<String> turn() => service.streamAssistantTurn(
          conversationHistory: const [],
          newMessage: 'synthetic',
          clientLocale: 'en',
          languageName: 'English',
        );

    for (var i = 0; i < 2; i++) {
      await _wait(
          'failure turn ${i + 1}',
          expectLater(
              turn().toList(),
              throwsA(isA<AiStreamingException>()
                  .having((e) => e.code, 'code', 'stream_failed'))));
    }
    expect(service.isPaused, isFalse);
    final chunks = <String>[];
    final errors = <Object>[];
    final subscription =
        turn().listen(chunks.add, onError: (Object error) => errors.add(error));
    await _wait('gateway open', gateway.opened.future);
    await _wait('service subscription cancel', subscription.cancel());
    expect(gateway.cancelled.isCompleted, isTrue);
    expect(gateway.live.isClosed, isFalse);
    expect(chunks, isEmpty);
    expect(errors, isEmpty);
    expect(service.isPaused, isFalse);
    expect(gateway.paths, List<String>.filled(3, 'ai/assistant/turn/stream'));

    // The next real failure must trip the breaker: this also checks the
    // earlier two failures were not accidentally cleared by cancellation.
    await _wait(
        'post-cancellation failure turn',
        expectLater(
            turn().toList(),
            throwsA(isA<AiStreamingException>()
                .having((e) => e.code, 'code', 'stream_failed'))));
    expect(service.isPaused, isTrue);
  });
}
