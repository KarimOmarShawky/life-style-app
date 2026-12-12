// Synthetic characterization: pause inside source onCancel, then cancel before
// listener done. A bounded observation is not proof of indefinite blocking.
import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_transport.dart';

const limit = Duration(seconds: 5);

class Gateway implements AiBackendGateway {
  final listening = Completer<void>();
  final started = Completer<void>();
  final release = Completer<void>();
  final finished = Completer<void>();
  final error = StateError('synthetic cleanup failure');
  final stack = StackTrace.fromString('synthetic cleanup stack');
  final events = <String>[];
  final paths = <String>[];
  void Function()? pauseListener;
  var cancels = 0;
  late final StreamController<String> primary = StreamController<String>(
    onListen: listening.complete,
    onCancel: () async {
      cancels++;
      events.add('source cleanup started');
      pauseListener!();
      events.add('listener paused');
      started.complete();
      await release.future;
      events.add('cleanup failure released');
      finished.complete();
      Error.throwWithStackTrace(error, stack);
    },
  );
  @override
  Future<Object?> post(String path, {Object? body}) =>
      Future<Object?>.error(StateError('unexpected post'));
  @override
  Stream<String> postEventStream(String path,
      {Object? body, required Duration timeout}) {
    paths.add(path);
    if (paths.length != 1) throw StateError('unexpected fallback');
    return primary.stream;
  }
}

void main() {
  test('characterize cancel after cleanup starts before done delivery', () async {
    final gateway = Gateway();
    final values = <String>[];
    final errors = <Object>[];
    var doneCount = 0;
    late StreamSubscription<String> subscription;
    subscription = BackendAiTransport(gateway).assistantTurnStream(
      history: const [], message: 'synthetic', clientLocale: 'en',
      languageName: 'English',
    ).listen((value) { values.add(value); gateway.events.add('listener value'); },
        onError: (Object error) { errors.add(error); gateway.events.add('listener error'); },
        onDone: () { doneCount++; gateway.events.add('listener done'); });
    gateway.pauseListener = subscription.pause;
    addTearDown(() async {
      if (!gateway.release.isCompleted) gateway.release.complete();
      if (!gateway.primary.isClosed) await gateway.primary.close().timeout(limit);
    });
    try {
      await gateway.listening.future.timeout(limit);
      gateway.primary.add('{"text":"synthetic reply"}');
      gateway.primary.add('[DONE]');
      await gateway.started.future.timeout(limit,
          onTimeout: () => throw TimeoutException('cleanup start checkpoint'));
      expect(doneCount, 0);
      expect(gateway.release.isCompleted, isFalse);
      gateway.events.add('user cancel requested');
      Object? cancelError;
      StackTrace? cancelStack;
      var settled = false;
      final result = subscription.cancel().then<void>((_) {
        settled = true;
        gateway.events.add('user cancel succeeded');
      }, onError: (Object e, StackTrace s) {
        cancelError = e;
        cancelStack = s;
        settled = true;
        gateway.events.add('user cancel failed');
      });
      try {
        await result.timeout(limit);
      } on TimeoutException {
        gateway.events.add('cancel not settled before release');
      }
      final beforeRelease = settled;
      expect(doneCount, 0);
      expect(gateway.release.isCompleted, isFalse);
      gateway.release.complete();
      await gateway.finished.future.timeout(limit);
      await result.timeout(limit,
          onTimeout: () => throw TimeoutException('cancel after release checkpoint'));
      expect(doneCount, 0);
      expect(errors, isEmpty);
      expect(gateway.cancels, 1);
      expect(gateway.paths, ['ai/assistant/turn/stream']);
      print('CHECKPOINT cancel settled before release: $beforeRelease');
      print('CHECKPOINT cancel result: ${cancelError == null ? 'success' : identical(cancelError, gateway.error) ? 'identical synthetic error' : 'other error'}');
      print('CHECKPOINT synthetic stack marker: ${cancelStack?.toString().contains('synthetic cleanup stack') ?? false}');
      print('CHECKPOINT values delivered: ${values.length}');
    } finally {
      print('CHECKPOINT events: ${gateway.events.join(' -> ')}');
    }
  });
}
