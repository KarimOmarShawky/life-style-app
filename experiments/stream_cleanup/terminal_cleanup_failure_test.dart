// Review-only synthetic terminal cleanup failure contract.
// Run with --enable-vmservice. No real user or network data.
import 'dart:async';
import 'dart:developer' as developer;
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_transport.dart';
import 'package:vm_service/vm_service.dart' as vm;
import 'package:vm_service/vm_service_io.dart';

const limit = Duration(seconds: 10);
const logger = 'ai.transport.terminal_cleanup.failure';
const barrier = 'synthetic.terminal.probe.barrier';

class Gateway implements AiBackendGateway {
  final listening = Completer<void>();
  final started = Completer<void>();
  final release = Completer<void>();
  final cleanupFinished = Completer<void>();
  final paths = <String>[];
  var cancels = 0;
  late final StreamController<String> primary = StreamController<String>(
    onListen: listening.complete,
    onCancel: () async {
      cancels++;
      started.complete();
      await release.future;
      cleanupFinished.complete();
      Error.throwWithStackTrace(StateError('synthetic private error marker'),
          StackTrace.fromString('synthetic private stack marker'));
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
  test('terminal survives late cleanup failure with one safe diagnostic', () async {
    final initial = await developer.Service.getInfo().timeout(limit);
    var serverStarted = false;
    vm.VmService? service;
    StreamSubscription<vm.Event>? logs;
    addTearDown(() async {
      await logs?.cancel();
      await service?.dispose();
      if (serverStarted) {
        await developer.Service.controlWebServer(enable: false).timeout(limit);
      }
    });
    var uri = initial.serverUri;
    if (uri == null) {
      final info = await developer.Service.controlWebServer(
          enable: true, silenceOutput: true).timeout(limit);
      serverStarted = info.serverUri != null;
      uri = info.serverUri;
    }
    if (uri == null) fail('VM service unavailable; diagnostic NOT RUN');
    if (uri.host != '127.0.0.1' && uri.host != 'localhost' && uri.host != '::1') {
      fail('VM service is not loopback; stopped');
    }
    final ws = uri.replace(scheme: uri.scheme == 'https' ? 'wss' : 'ws',
        path: '${uri.path.endsWith('/') ? uri.path : '${uri.path}/'}ws');
    service = await vmServiceConnectUri(ws.toString()).timeout(limit);
    final isolateId = developer.Service.getIsolateId(Isolate.current);
    if (isolateId == null) fail('Isolate ID unavailable');
    final before = Completer<void>();
    final after = Completer<void>();
    final observed = Completer<void>();
    final records = <vm.LogRecord>[];
    logs = service.onLoggingEvent.listen((event) {
      if (event.isolate?.id != isolateId) return;
      final record = event.logRecord;
      if (record == null) return;
      final name = record.loggerName?.valueAsString;
      if (name == logger) {
        records.add(record);
        if (!observed.isCompleted) observed.complete();
      }
      if (name == barrier && record.message?.valueAsString == 'before' &&
          !before.isCompleted) before.complete();
      if (name == barrier && record.message?.valueAsString == 'after' &&
          !after.isCompleted) after.complete();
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
    ).listen(values.add, onError: (Object error, StackTrace stack) {
      errors.add(error);
    }, onDone: done.complete);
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
    expect(gateway.cleanupFinished.isCompleted, isFalse);
    expect(gateway.release.isCompleted, isFalse);
    expect(values, ['synthetic reply']);
    expect(errors, isEmpty);
    expect(gateway.cancels, 1);
    expect(gateway.paths, ['ai/assistant/turn/stream']);
    gateway.release.complete();
    await gateway.cleanupFinished.future.timeout(limit);
    await observed.future.timeout(limit,
        onTimeout: () => throw TimeoutException('terminal diagnostic not observed'));
    developer.log('after', name: barrier);
    await after.future.timeout(limit);
    expect(records, hasLength(1));
    expect(records.single.message?.valueAsString, 'AI stream cleanup failed');
    for (final ref in [records.single.error, records.single.stackTrace]) {
      expect(ref == null || (ref.kind == 'Null' && ref.id == 'objects/null'),
          isTrue, reason: 'diagnostic error and stack must be null');
    }
    expect(errors, isEmpty);
    expect(values, ['synthetic reply']);
    expect(gateway.cancels, 1);
  });
}
