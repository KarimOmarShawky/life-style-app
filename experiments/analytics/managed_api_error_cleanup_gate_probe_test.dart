// Diagnostic: real ManagedApiEventStream, synthetic HTTP and gated cleanup.
// No real server, credentials, screen, or user data.
import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:lifestyle_mobile/data/api_client.dart';

class _SyntheticClient extends http.BaseClient {
  _SyntheticClient(this.gate);
  final Completer<void> gate;
  int sends = 0;
  int bodyCancels = 0;
  bool clientClosed = false;
  late final StreamController<List<int>> body = StreamController<List<int>>(
    onCancel: () { bodyCancels++; return gate.future; },
  );
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    sends++;
    return http.StreamedResponse(body.stream, 200);
  }
  @override
  void close() { clientClosed = true; }
}

void main() {
  for (final autoCancel in [false, true]) {
    for (final explicitCancel in [false, true]) {
      testWidgets('managed error auto=$autoCancel explicit=$explicitCancel', (tester) async {
        final gate = Completer<void>();
        final client = _SyntheticClient(gate);
        final events = <String>[];
        var cancelComplete = false;
        Object? cancelError;
        final managed = ManagedApiEventStream((owner) async {
          owner.ownClient(client);
          await owner.send(client, http.Request('GET', Uri.parse('https://synthetic.invalid/')),
              const Duration(seconds: 10));
          throw const ApiException(statusCode: 400, code: 'SYNTHETIC', message: 'synthetic');
        });
        final sub = managed.stream.listen((_) { events.add('data'); },
          onError: (Object error) { events.add(error is ApiException && error.code == 'SYNTHETIC' ? 'error' : 'unexpected_error'); },
          onDone: () { events.add('done'); }, cancelOnError: autoCancel);
        for (var i = 0; i < 30; i++) { await tester.pump(Duration.zero); }
        final before = List<String>.of(events);
        final beforeBodyCancels = client.bodyCancels;
        print('PROBE auto=$autoCancel explicit=$explicitCancel before_gate events=$before sends=${client.sends} body_cancel=$beforeBodyCancels client_closed=${client.clientClosed}');
        // Explicit cancellation is a distinct scenario: it can suppress pending events.
        if (explicitCancel) {
          sub.cancel().then((_) { cancelComplete = true; },
            onError: (Object error, StackTrace stack) { cancelError = error; });
          for (var i = 0; i < 10; i++) { await tester.pump(Duration.zero); }
          print('PROBE auto=$autoCancel explicit=$explicitCancel before_release cancel_complete=$cancelComplete events=$events');
        }
        gate.complete();
        for (var i = 0; i < 40; i++) { await tester.pump(Duration.zero); }
        print('PROBE auto=$autoCancel explicit=$explicitCancel after_gate events=$events body_cancel=${client.bodyCancels} explicit_cancel_complete=$cancelComplete cancel_error=${cancelError != null}');
        // Observations are bounded; missing events or pending cancel are not
        // silently counted as success of the underlying lifecycle.
        print('PROBE auto=$autoCancel explicit=$explicitCancel status='
          '${explicitCancel ? (cancelComplete ? 'explicit_cancel_observed' : 'inconclusive_pending_cancel') : (events.contains('error') ? 'error_observed' : 'inconclusive_no_error')}');
        expect(client.sends, 1, reason: 'Synthetic request must run');
        expect(beforeBodyCancels, 1, reason: 'Cleanup must reach the gated body');
        expect(client.clientClosed, isTrue);
        expect(cancelError, isNull, reason: 'No cleanup exception is expected');
      }, timeout: const Timeout(Duration(seconds: 30)));
    }
  }
}
