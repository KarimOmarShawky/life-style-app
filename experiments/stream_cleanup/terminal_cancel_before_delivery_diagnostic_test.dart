// Review-only synthetic ordering test. Requires --enable-vmservice.
import 'dart:async';
import 'dart:developer' as developer;
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_transport.dart';
import 'package:vm_service/vm_service.dart' as vm;
import 'package:vm_service/vm_service_io.dart';

const limit = Duration(seconds: 10);
const logger = 'ai.transport.terminal_cleanup.failure';
const barrier = 'synthetic.terminal.order.barrier';

class Gateway implements AiBackendGateway {
  final listening = Completer<void>();
  final started = Completer<void>();
  final release = Completer<void>();
  final error = StateError('synthetic cancellation failure');
  final stack = StackTrace.fromString('synthetic cancellation stack');
  var cancels = 0;
  void Function()? pauseListener;
  final paths = <String>[];
  late final StreamController<String> primary = StreamController<String>(
    onListen: listening.complete,
    onCancel: () async {
      pauseListener!();
      cancels++;
      started.complete();
      await release.future;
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
  test('cancel before done delivery has safe late failure diagnostic', () async {
    final info = await developer.Service.getInfo().timeout(limit);
    var startedServer = false;
    var uri = info.serverUri;
    if (uri == null) {
      final opened = await developer.Service.controlWebServer(
          enable: true, silenceOutput: true).timeout(limit);
      startedServer = opened.serverUri != null;
      uri = opened.serverUri;
    }
    if (uri == null) fail('VM service unavailable; diagnostic NOT RUN');
    if (uri.host != '127.0.0.1' && uri.host != 'localhost' && uri.host != '::1') {
      fail('VM service not loopback');
    }
    final ws = uri.replace(scheme: uri.scheme == 'https' ? 'wss' : 'ws',
        path: '${uri.path.endsWith('/') ? uri.path : '${uri.path}/'}ws');
    final service = await vmServiceConnectUri(ws.toString()).timeout(limit);
    final isolate = developer.Service.getIsolateId(Isolate.current);
    if (isolate == null) fail('isolate unavailable');
    final before = Completer<void>();
    final after = Completer<void>();
    final observed = Completer<void>();
    final records = <vm.LogRecord>[];
    final logs = service.onLoggingEvent.listen((event) {
      if (event.isolate?.id != isolate || event.logRecord == null) return;
      final record = event.logRecord!;
      if (record.loggerName?.valueAsString == logger) {
        records.add(record);
        if (!observed.isCompleted) observed.complete();
      }
      if (record.loggerName?.valueAsString == barrier) {
        if (record.message?.valueAsString == 'before' && !before.isCompleted) before.complete();
        if (record.message?.valueAsString == 'after' && !after.isCompleted) after.complete();
      }
    });
    addTearDown(() async {
      await logs.cancel();
      await service.dispose();
      if (startedServer) await developer.Service.controlWebServer(enable: false).timeout(limit);
    });
    await service.streamListen(vm.EventStreams.kLogging).timeout(limit);
    developer.log('before', name: barrier);
    await before.future.timeout(limit);

    final gateway = Gateway();
    final values = <String>[];
    final errors = <Object>[];
    final done = Completer<void>();
    final subscription = BackendAiTransport(gateway).assistantTurnStream(
      history: const [], message: 'synthetic', clientLocale: 'en',
      languageName: 'English',
    ).listen(values.add, onError: (Object e) => errors.add(e), onDone: done.complete);
    gateway.pauseListener = subscription.pause;
    addTearDown(() async {
      if (!gateway.release.isCompleted) gateway.release.complete();
      await subscription.cancel().timeout(limit);
      if (!gateway.primary.isClosed) await gateway.primary.close().timeout(limit);
    });
    await gateway.listening.future.timeout(limit);
    gateway.primary.add('{"text":"synthetic reply"}');
    gateway.primary.add('[DONE]');
    await gateway.started.future.timeout(limit);
    expect(done.isCompleted, isFalse);
    expect(gateway.release.isCompleted, isFalse);
    await subscription.cancel().timeout(limit,
        onTimeout: () => throw TimeoutException('cancel before release'));
    expect(done.isCompleted, isFalse);
    expect(gateway.release.isCompleted, isFalse);
    gateway.release.complete();
    await observed.future.timeout(limit,
        onTimeout: () => throw TimeoutException('safe diagnostic checkpoint'));
    developer.log('after', name: barrier);
    await after.future.timeout(limit);
    expect(records, hasLength(1));
    expect(records.single.message?.valueAsString, 'AI stream cleanup failed');
    for (final ref in [records.single.error, records.single.stackTrace]) {
      expect(ref == null || (ref.kind == 'Null' && ref.id == 'objects/null'), isTrue);
    }
    expect(done.isCompleted, isFalse);
    expect(values, ['synthetic reply']);
    expect(errors, isEmpty);
    expect(gateway.cancels, 1);
    expect(gateway.paths, ['ai/assistant/turn/stream']);
  });
}
