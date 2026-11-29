part of 'api_client.dart';

class _EventStreamCancelled implements Exception {
  const _EventStreamCancelled();
}

/// Owns one event-stream request, not the ApiClient's shared HTTP client.
/// Public so tests can exercise the actual lifecycle implementation.
@visibleForTesting
class ManagedApiEventStream {
  ManagedApiEventStream(this._start, {void Function(String)? onCleanupLog})
      : _onCleanupLog = onCleanupLog {
    _output = StreamController<String>(
      onListen: () => scheduleMicrotask(_run),
      onPause: () {
        _paused = true;
        _body?.pause();
      },
      onResume: () {
        _paused = false;
        _body?.resume();
      },
      onCancel: _cancel,
    );
  }

  final Future<void> Function(ManagedApiEventStream) _start;
  final void Function(String)? _onCleanupLog;
  late final StreamController<String> _output;
  http.Client? _client;
  http.StreamedResponse? _response;
  StreamSubscription<dynamic>? _body;
  Completer<void>? _bodyDone;
  Completer<void>? _bodyAttaching;
  Future<void>? _bodyCancellation;
  Future<void>? _cleanup;
  bool _cancelled = false;
  bool _paused = false;
  bool _clientClosed = false;
  bool _finished = false;

  Stream<String> get stream => _output.stream;

  void checkCancelled() {
    if (_cancelled) throw const _EventStreamCancelled();
  }

  void ownClient(http.Client client) {
    _client = client;
  }

  void emit(String value) {
    checkCancelled();
    _output.add(value);
  }

  // Log fixed text only. Logging must never replace the original error.
  void _logCleanupFailure() {
    try {
      final callback = _onCleanupLog;
      if (callback != null) {
        callback('Event stream cleanup failed');
      } else {
        developer.log('Event stream cleanup failed', name: 'ApiClient');
      }
    } catch (_) {
      // Logging is best-effort and must not throw into cleanup.
    }
  }

  Future<void> _discard(http.StreamedResponse response) async {
    final subscription = response.stream.listen(
      (_) {},
      onError: (Object error, StackTrace stack) => _logCleanupFailure(),
    );
    await subscription.cancel();
  }

  Future<void> _discardLate(http.StreamedResponse response) async {
    try {
      await _discard(response);
    } catch (_) {
      _logCleanupFailure();
    }
  }

  Future<http.StreamedResponse> send(
      http.Client client, http.Request request, Duration timeout) async {
    checkCancelled();
    var expired = false;
    final tracked = client.send(request).then((response) {
      if (_cancelled || expired) {
        unawaited(_discardLate(response));
        throw const _EventStreamCancelled();
      }
      _response = response;
      return response;
    }, onError: (Object error, StackTrace stack) {
      if (_cancelled || expired) _logCleanupFailure();
      Error.throwWithStackTrace(error, stack);
    });
    return tracked.timeout(timeout, onTimeout: () {
      expired = true;
      throw TimeoutException('Event stream send timed out', timeout);
    });
  }

  /// Owns one body subscription at a time; [onData] returns false to stop.
  Future<void> consume<T>(Stream<T> stream, bool Function(T) onData) async {
    checkCancelled();
    final done = Completer<void>();
    _bodyDone = done;
    final attaching = Completer<void>();
    _bodyAttaching = attaching;
    try {
      final subscription = stream.listen((value) {
        if (_cancelled || done.isCompleted) return;
        try {
          if (!onData(value) && !done.isCompleted) done.complete();
        } catch (error, stack) {
          if (!done.isCompleted) done.completeError(error, stack);
        }
      }, onError: (Object error, StackTrace stack) {
        if (!done.isCompleted) done.completeError(error, stack);
      }, onDone: () {
        if (!done.isCompleted) done.complete();
      });
      _body = subscription;
      _response = null;
      _bodyCancellation = null;
      if (_paused && !_cancelled) subscription.pause();
      if (!attaching.isCompleted) attaching.complete();
      _bodyAttaching = null;
      await done.future;
    } finally {
      if (!attaching.isCompleted) attaching.complete();
      if (identical(_bodyAttaching, attaching)) _bodyAttaching = null;
      await _stopBody();
      _bodyDone = null;
    }
    checkCancelled();
  }

  Future<void> _stopBody() {
    final existing = _bodyCancellation;
    if (existing != null) return existing;
    final subscription = _body;
    _body = null;
    final result = Completer<void>();
    _bodyCancellation = result.future;
    Future<void>.sync(() async {
      if (subscription != null) await subscription.cancel();
    }).then(
      (_) => result.complete(),
      onError: (Object error, StackTrace stack) {
        result.completeError(error, stack);
      },
    );
    return result.future;
  }

  Future<void> _ensureCleanup() {
    final existing = _cleanup;
    if (existing != null) return existing;
    final result = Completer<void>();
    _cleanup = result.future;
    _cleanupOwned().then(
      (_) => result.complete(),
      onError: (Object error, StackTrace stack) {
        result.completeError(error, stack);
      },
    );
    return result.future;
  }

  Future<void> _cancel() {
    if (_finished) return Future<void>.value();
    _cancelled = true;
    final done = _bodyDone;
    if (done != null && !done.isCompleted) done.complete();
    return _ensureCleanup();
  }

  Future<void> _cleanupOwned() async {
    // listen() can synchronously re-enter cancellation before returning the
    // subscription. Let that synchronous attachment finish before cleanup.
    final attaching = _bodyAttaching;
    if (attaching != null) await attaching.future;
    final response = _response;
    _response = null;
    // Start body cleanup before closing the client, but do not wait to close:
    // closing the client may be necessary for the body cleanup to settle.
    final bodyCleanup = response == null
        ? _stopBody()
        : Future<void>.sync(() => _discard(response));
    Object? clientError;
    StackTrace? clientStack;
    if (!_clientClosed) {
      _clientClosed = true;
      try {
        _client?.close();
      } catch (error, stack) {
        clientError = error;
        clientStack = stack;
      }
    }
    try {
      await bodyCleanup;
    } catch (error, stack) {
      if (clientError != null) _logCleanupFailure();
      Error.throwWithStackTrace(error, stack);
    }
    if (clientError != null) {
      Error.throwWithStackTrace(clientError, clientStack!);
    }
  }

  Future<void> _run() async {
    try {
      checkCancelled();
      await _start(this);
    } on _EventStreamCancelled {
      // Deliberate cancellation is not an application error.
    } on ApiException catch (error, stack) {
      if (!_cancelled) _output.addError(error, stack);
    } on Exception catch (_, stack) {
      if (!_cancelled) {
        _output.addError(
            const ApiException(
              statusCode: 0,
              code: 'NETWORK_ERROR',
              message:
                  'Could not connect to Livora. Check your connection and try again.',
            ),
            stack);
      }
    } on Object catch (error, stack) {
      if (!_cancelled) _output.addError(error, stack);
    } finally {
      if (!_cancelled) {
        try {
          await _ensureCleanup();
        } catch (error, stack) {
          if (!_cancelled) _output.addError(error, stack);
        }
        if (!_cancelled) {
          _finished = true;
          unawaited(_output.close());
        }
      }
    }
  }
}
