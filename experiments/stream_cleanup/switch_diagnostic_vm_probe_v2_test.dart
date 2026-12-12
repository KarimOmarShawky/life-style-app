// Review-only synthetic probe. Requires a Dart VM service in the test process.
// It never reads application data and does not modify production code.
import 'dart:async';
import 'dart:developer' as developer;
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/data/api_client.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_transport.dart';
import 'package:vm_service/vm_service.dart' as vm;
import 'package:vm_service/vm_service_io.dart';

const _limit = Duration(seconds: 10);
const _expectCandidate = bool.fromEnvironment('EXPECT_CANDIDATE');
const _logger = 'ai.transport.switch_cleanup.failure';
const _barrierLogger = 'synthetic.switch.probe.barrier';

class _Gateway implements AiBackendGateway {
  final listening = Completer<void>();
  final cancelStarted = Completer<void>();
  final release = Completer<void>();
  final paths = <String>[];
  late final StreamController<String> primary = StreamController<String>(
    onListen: () => listening.complete(),
    onCancel: () async {
      cancelStarted.complete();
      await release.future;
      Error.throwWithStackTrace(StateError('synthetic secret error marker'),
          StackTrace.fromString('synthetic secret stack marker'));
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
  test('VM logging observes gated switch cleanup diagnostic', () async {
    final initial = await developer.Service.getInfo().timeout(_limit);
    var startedServer = false;
    vm.VmService? service;
    StreamSubscription<vm.Event>? logs;
    addTearDown(() async {
      await logs?.cancel();
      await service?.dispose();
      if (startedServer) {
        await developer.Service.controlWebServer(enable: false).timeout(_limit);
      }
    });
    var uri = initial.serverUri;
    if (uri == null) {
      final info = await developer.Service.controlWebServer(
              enable: true, silenceOutput: true)
          .timeout(_limit);
      startedServer = info.serverUri != null;
      uri = info.serverUri;
    }
    if (uri == null) {
      fail('VM service unavailable; diagnostic observation is NOT RUN');
    }
    // Do not send service credentials to a remote host.
    if (uri.host != '127.0.0.1' && uri.host != 'localhost' && uri.host != '::1') {
      fail('VM service is not loopback; diagnostic observation stopped');
    }
    final ws = uri.replace(scheme: uri.scheme == 'https' ? 'wss' : 'ws',
        path: '${uri.path.endsWith('/') ? uri.path : '${uri.path}/'}ws');
    service = await vmServiceConnectUri(ws.toString()).timeout(_limit);
    final isolateId = developer.Service.getIsolateId(Isolate.current);
    if (isolateId == null) fail('Current isolate ID unavailable');
    final before = Completer<void>();
    final after = Completer<void>();
    final records = <vm.LogRecord>[];
    logs = service.onLoggingEvent.listen((event) {
      if (event.isolate?.id != isolateId) return;
      final record = event.logRecord;
      if (record == null) return;
      final name = record.loggerName?.valueAsString;
      if (name == _logger) records.add(record);
      if (name == _barrierLogger) {
        if (record.message?.valueAsString == 'before' && !before.isCompleted) {
          before.complete();
        }
        if (record.message?.valueAsString == 'after' && !after.isCompleted) {
          after.complete();
        }
      }
    });
    await service.streamListen(vm.EventStreams.kLogging).timeout(_limit);
    developer.log('before', name: _barrierLogger);
    await before.future.timeout(_limit);

    final gateway = _Gateway();
    final errors = <Object>[];
    final done = Completer<void>();
    final subscription = BackendAiTransport(gateway).assistantTurnStream(
      history: const [], message: 'synthetic', clientLocale: 'en',
      languageName: 'English',
    ).listen((_) {}, onError: (Object error, StackTrace stack) {
      errors.add(error);
    }, onDone: done.complete);
    addTearDown(() async {
      if (!gateway.release.isCompleted) gateway.release.complete();
      await subscription.cancel().timeout(_limit);
      if (!gateway.primary.isClosed) await gateway.primary.close().timeout(_limit);
    });
    await gateway.listening.future.timeout(_limit);
    gateway.primary.addError(const ApiException(
        statusCode: 404, code: 'NOT_FOUND', message: 'synthetic'));
    await gateway.cancelStarted.future.timeout(_limit);
    gateway.release.complete();
    await done.future.timeout(_limit);
    developer.log('after', name: _barrierLogger);
    await after.future.timeout(_limit);

    expect(gateway.paths, ['ai/assistant/turn/stream']);
    expect(errors, hasLength(1));
    if (_expectCandidate) {
      expect(errors.single, isA<AiTransportException>()
          .having((error) => error.code, 'code', 'stream_failed'));
      expect(records, hasLength(1));
      expect(records.single.message?.valueAsString, 'AI stream cleanup failed');
      // The protocol may encode Dart null as an InstanceRef, rather than
      // omitting the field. Reject any non-null object in either field.
      for (final ref in [records.single.error, records.single.stackTrace]) {
        expect(ref == null || (ref.kind == 'Null' && ref.id == 'objects/null'),
            isTrue, reason: 'diagnostic error/stack must be Dart null');
      }
    } else {
      expect(errors.single, isA<StateError>());
      expect(records, isEmpty);
    }
  });
}
