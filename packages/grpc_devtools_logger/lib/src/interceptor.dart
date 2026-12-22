import 'dart:async';

import 'package:grpc/grpc.dart';
import 'package:protobuf/protobuf.dart';

import '../protocol.dart';
import 'call_store.dart';

/// A gRPC [ClientInterceptor] that sends every call to the
/// "grpc_devtools_logger" tab in Flutter DevTools.
///
/// ```dart
/// final client = GreeterClient(
///   channel,
///   interceptors: [DevToolsLoggingInterceptor()],
/// );
/// ```
///
/// Disabled automatically in release builds.
///
/// Fields named in `redactedBodyKeys` show as `***` in requests and responses,
/// at any depth; `redactedRequestBodyKeys` applies to requests only. Names
/// ignore case and underscores.
class DevToolsLoggingInterceptor extends ClientInterceptor {
  DevToolsLoggingInterceptor({
    bool? enabled,
    Set<String> redactedMetadataKeys = const {'authorization', 'cookie'},
    Set<String> redactedBodyKeys = const {},
    Set<String> redactedRequestBodyKeys = const {},
    this.responseError,
    int maxBodyLength = 32 * 1024,
    this.maxMessagesPerCall = 50,
    TypeRegistry typeRegistry = const TypeRegistry.empty(),
  })  : enabled = enabled ?? !_isReleaseMode,
        _redacted = redactedMetadataKeys.map((k) => k.toLowerCase()).toSet(),
        _requestEncoder = GrpcMessageEncoder(
          maxBodyLength: maxBodyLength,
          typeRegistry: typeRegistry,
          redactedKeys: {...redactedBodyKeys, ...redactedRequestBodyKeys},
        ),
        _responseEncoder = GrpcMessageEncoder(
          maxBodyLength: maxBodyLength,
          typeRegistry: typeRegistry,
          redactedKeys: redactedBodyKeys,
        ) {
    if (this.enabled) GrpcCallStore.instance.ensureInitialized();
  }

  static const bool _isReleaseMode = bool.fromEnvironment('dart.vm.product');

  /// When false, calls pass straight through with no overhead.
  final bool enabled;

  /// Keep at most this many request/response messages per call (streams).
  final int maxMessagesPerCall;

  /// Finds errors that the backend reports inside a successful response, so
  /// the call shows as an error in DevTools. It never changes the call itself.
  final GrpcResponseErrorResolver? responseError;

  final Set<String> _redacted;
  final GrpcMessageEncoder _requestEncoder;
  final GrpcMessageEncoder _responseEncoder;

  GrpcCallTracker _start(String path, GrpcCallKind kind, CallOptions options) {
    final metadata = <String, String>{
      for (final e in options.metadata.entries)
        e.key: _redacted.contains(e.key.toLowerCase()) ? '***' : e.value,
    };
    final record = GrpcCallStore.instance.startCall(
      method: path,
      kind: kind,
      requestMetadata: metadata,
      timeoutMs: options.timeout?.inMilliseconds,
    );
    return GrpcCallTracker(
      record: record,
      requestEncoder: _requestEncoder,
      responseEncoder: _responseEncoder,
      maxMessagesPerCall: maxMessagesPerCall,
      responseError: responseError,
    );
  }

  void _watchMetadata(Response response, GrpcCallTracker tracker) {
    unawaited(response.headers.then(tracker.setHeaders, onError: (_) {}));
    unawaited(response.trailers.then(tracker.setTrailers, onError: (_) {}));
  }

  @override
  ResponseFuture<R> interceptUnary<Q, R>(
    ClientMethod<Q, R> method,
    Q request,
    CallOptions options,
    ClientUnaryInvoker<Q, R> invoker,
  ) {
    if (!enabled) return invoker(method, request, options);

    final tracker = _start(method.path, GrpcCallKind.unary, options);
    tracker.addRequest(request);

    final ResponseFuture<R> response;
    try {
      response = invoker(method, request, options);
    } catch (e) {
      tracker.fail(e);
      rethrow;
    }

    _watchMetadata(response, tracker);
    unawaited(response.then<void>(
      (value) {
        tracker.addResponse(value);
        tracker.succeed();
      },
      onError: (Object e) => tracker.fail(e),
    ));
    return response;
  }

  @override
  ResponseStream<R> interceptStreaming<Q, R>(
    ClientMethod<Q, R> method,
    Stream<Q> requests,
    CallOptions options,
    ClientStreamingInvoker<Q, R> invoker,
  ) {
    if (!enabled) return invoker(method, requests, options);

    final tracker = _start(method.path, GrpcCallKind.streaming, options);
    final loggedRequests = requests.map((q) {
      tracker.addRequest(q);
      return q;
    });

    final ResponseStream<R> inner;
    try {
      inner = invoker(method, loggedRequests, options);
    } catch (e) {
      tracker.fail(e);
      rethrow;
    }

    _watchMetadata(inner, tracker);
    return _LoggedResponseStream<R>(inner, tracker);
  }
}

/// Wraps a [ResponseStream] so each response, error, completion and
/// cancellation is recorded, while behaving exactly like the original.
class _LoggedResponseStream<R> extends StreamView<R>
    implements ResponseStream<R> {
  _LoggedResponseStream(ResponseStream<R> inner, GrpcCallTracker tracker)
      : _inner = inner,
        _tracker = tracker,
        super(_track<R>(inner, tracker));

  final ResponseStream<R> _inner;
  final GrpcCallTracker _tracker;

  static Stream<T> _track<T>(Stream<T> source, GrpcCallTracker tracker) {
    StreamSubscription<T>? subscription;
    late final StreamController<T> controller;
    controller = StreamController<T>(
      sync: true,
      onListen: () {
        subscription = source.listen(
          (data) {
            tracker.addResponse(data);
            controller.add(data);
          },
          onError: (Object error, StackTrace stackTrace) {
            tracker.fail(error);
            controller.addError(error, stackTrace);
          },
          onDone: () {
            tracker.succeed();
            controller.close();
          },
        );
      },
      onPause: () => subscription?.pause(),
      onResume: () => subscription?.resume(),
      onCancel: () {
        tracker.cancel(); // no-op if the call already finished
        return subscription?.cancel();
      },
    );
    return controller.stream;
  }

  /// Used by client-streaming calls (`stream in, single response out`).
  @override
  ResponseFuture<R> get single {
    final result = _inner.single;
    unawaited(result.then<void>(
      (value) {
        _tracker.addResponse(value);
        _tracker.succeed();
      },
      onError: (Object e) => _tracker.fail(e),
    ));
    return result;
  }

  @override
  Future<Map<String, String>> get headers => _inner.headers;

  @override
  Future<Map<String, String>> get trailers => _inner.trailers;

  @override
  Future<void> cancel() {
    _tracker.cancel();
    return _inner.cancel();
  }
}
