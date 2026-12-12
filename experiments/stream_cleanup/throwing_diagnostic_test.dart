// TEST ONLY: requires throwing_diagnostic_candidate.patch, never production.
import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_transport.dart' as transport;

const limit = Duration(seconds: 10);

class Gateway implements transport.AiBackendGateway {
  final listening = Completer<void>();
  final started = Completer<void>();
  final release = Completer<void>();
  final paths = <String>[];
  var cancels = 0;
  late final StreamController<String> primary = StreamController<String>(
    onListen: listening.complete,
    onCancel: () async {
      cancels++;
      started.complete();
      await release.future;
      throw StateError('synthetic cleanup failure');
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
  test('terminal cleanup survives a throwing diagnostic hook', () async {
    final previousHook = transport.terminalDiagnosticTestHook;
    final hookCalled = Completer<void>();
    var hookCalls = 0;
    transport.terminalDiagnosticTestHook = () {
      hookCalls++;
      if (!hookCalled.isCompleted) hookCalled.complete();
      throw StateError('synthetic diagnostic failure');
    };
    addTearDown(() { transport.terminalDiagnosticTestHook = previousHook; });

    final gateway = Gateway();
    final uncaught = <Object>[];
    final values = <String>[];
    final errors = <Object>[];
    final done = Completer<void>();
    late StreamSubscription<String> subscription;
    runZonedGuarded(() {
      subscription = transport.BackendAiTransport(gateway).assistantTurnStream(
        history: const [], message: 'synthetic', clientLocale: 'en',
        languageName: 'English',
      ).listen(values.add, onError: (Object e) => errors.add(e), onDone: done.complete);
    }, (error, stack) { uncaught.add(error); });
    addTearDown(() async {
      if (!gateway.release.isCompleted) gateway.release.complete();
      await subscription.cancel().timeout(limit);
      if (!gateway.primary.isClosed) await gateway.primary.close().timeout(limit);
    });
    await gateway.listening.future.timeout(limit);
    gateway.primary.add('{"text":"synthetic reply"}');
    gateway.primary.add('[DONE]');
    await gateway.started.future.timeout(limit);
    await done.future.timeout(limit,
        onTimeout: () => throw TimeoutException('done before cleanup release'));
    expect(gateway.release.isCompleted, isFalse);
    expect(values, ['synthetic reply']);
    expect(errors, isEmpty);
    gateway.release.complete();
    await hookCalled.future.timeout(limit,
        onTimeout: () => throw TimeoutException('throwing hook not reached'));
    // Let asynchronous errors scheduled by the handler reach the guarded zone.
    await Future<void>.delayed(Duration.zero);
    expect(hookCalls, 1);
    expect(uncaught, isEmpty);
    expect(errors, isEmpty);
    expect(gateway.cancels, 1);
    expect(gateway.paths, ['ai/assistant/turn/stream']);
    print('CHECKPOINT done before release; throwing hook called once; no zone error through checkpoint');
  });
}
