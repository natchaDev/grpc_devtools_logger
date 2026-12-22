import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:grpc/grpc.dart';
import 'package:protobuf/protobuf.dart';

import '../protocol.dart';

/// Keeps recent calls in memory, pushes updates to DevTools with
/// `postEvent`, and answers the extension's service-extension requests.
///
/// To keep the app fast while debugging:
/// - changes are batched: one event per call every [flushDelay] at most,
///   instead of one per header, message and status change;
/// - events after the first carry only the messages added since the last one;
/// - no events are sent unless the extension pinged in the last
///   [listenerTimeout]; calls are still buffered and sent in bulk when the
///   extension (re)connects.
class GrpcCallStore {
  GrpcCallStore._();

  static final GrpcCallStore instance = GrpcCallStore._();

  /// How many calls to keep for when DevTools connects (or reconnects) later.
  int maxCalls = 300;

  /// How long changes wait so several of them go out as one event.
  Duration flushDelay = const Duration(milliseconds: 50);

  /// Stop sending live events when the extension has not pinged for this
  /// long (its tab was closed, or DevTools disconnected).
  Duration listenerTimeout = const Duration(seconds: 75);

  final ListQueue<GrpcCallRecord> _calls = ListQueue<GrpcCallRecord>();
  int _counter = 0;
  bool _initialized = false;

  final Set<GrpcCallRecord> _dirty = <GrpcCallRecord>{};
  Timer? _flushTimer;
  var _sent = Expando<_SentState>();
  DateTime? _lastPing;

  /// The buffered calls, oldest first (read-only view).
  List<GrpcCallRecord> get calls => List.unmodifiable(_calls);

  /// True while an open extension is receiving live events.
  bool get hasListener {
    final last = _lastPing;
    return last != null && DateTime.now().difference(last) < listenerTimeout;
  }

  /// Registers the service extensions once per isolate.
  ///
  /// Called automatically by `DevToolsLoggingInterceptor`. Must run on the
  /// main isolate (where your gRPC clients normally live).
  void ensureInitialized() {
    if (_initialized) return;
    _initialized = true;
    try {
      developer.registerExtension(kGetCallsMethod, (method, params) async {
        return developer.ServiceExtensionResponse.result(
            jsonEncode({'calls': snapshotForListener()}));
      });
      developer.registerExtension(kClearCallsMethod, (method, params) async {
        clear();
        return developer.ServiceExtensionResponse.result('{}');
      });
      developer.registerExtension(kPingMethod, (method, params) async {
        return developer.ServiceExtensionResponse.result(
            jsonEncode({'resync': ping()}));
      });
    } on ArgumentError {
      // Already registered in this isolate (e.g. after a hot reload).
      return;
    }
    developer.postEvent(kReadyEventKind, const {});
  }

  /// Records that the extension is listening. Returns true when it was not,
  /// so the extension should reload the buffer.
  bool ping() {
    final resync = !hasListener;
    _lastPing = DateTime.now();
    return resync;
  }

  /// Every buffered call as JSON, for an extension that just connected.
  /// Later events for these calls carry only what changes after this.
  List<Map<String, Object?>> snapshotForListener() {
    _lastPing = DateTime.now();
    _sent = Expando<_SentState>();
    return [
      for (final c in _calls) _markSent(c).toJson(),
    ];
  }

  GrpcCallRecord _markSent(GrpcCallRecord record) {
    _sent[record] = _SentState.of(record);
    return record;
  }

  void clear() {
    _calls.clear();
    _dirty.clear();
    _sent = Expando<_SentState>();
  }

  GrpcCallRecord startCall({
    required String method,
    required GrpcCallKind kind,
    required Map<String, String> requestMetadata,
    int? timeoutMs,
  }) {
    final now = DateTime.now();
    final record = GrpcCallRecord(
      // Timestamp prefix keeps ids unique across hot restarts.
      id: '${now.microsecondsSinceEpoch}-${_counter++}',
      method: method,
      kind: kind,
      startTime: now.millisecondsSinceEpoch,
      timeoutMs: timeoutMs,
      requestMetadata: requestMetadata,
    );
    _calls.addLast(record);
    while (_calls.length > maxCalls) {
      _dirty.remove(_calls.removeFirst());
    }
    publish(record);
    return record;
  }

  /// Marks [record] changed; it goes out with the next batch.
  void publish(GrpcCallRecord record) {
    record.revision++;
    if (!hasListener) return; // Sent with the snapshot on (re)connect.
    _dirty.add(record);
    _flushTimer ??= Timer(flushDelay, flush);
  }

  /// Sends every pending change now.
  void flush() {
    _flushTimer?.cancel();
    _flushTimer = null;
    if (_dirty.isEmpty) return;
    final records = _dirty.toList();
    _dirty.clear();
    if (!hasListener) return;
    for (final record in records) {
      final sent = _sent[record];
      final json = sent == null
          ? record.toJson()
          : record.toDeltaJson(
              requestsFrom: sent.requests,
              responsesFrom: sent.responses,
            );
      _markSent(record);
      developer.postEvent(kGrpcCallEventKind, json);
    }
  }
}

/// How many messages of a call the extension already has.
class _SentState {
  _SentState.of(GrpcCallRecord r)
      : requests = r.droppedRequests + r.requests.length,
        responses = r.droppedResponses + r.responses.length;

  final int requests;
  final int responses;
}

/// Turns messages into readable text and enforces size limits.
class GrpcMessageEncoder {
  GrpcMessageEncoder({
    required this.maxBodyLength,
    required this.typeRegistry,
  });

  final int maxBodyLength;
  final TypeRegistry typeRegistry;

  GrpcMessageRecord encode(Object? message, {int index = 0}) {
    var body = _toText(message);
    var truncated = false;
    if (body.length > maxBodyLength) {
      body = body.substring(0, maxBodyLength);
      truncated = true;
    }
    return GrpcMessageRecord(
      timestamp: DateTime.now().millisecondsSinceEpoch,
      body: body,
      truncated: truncated,
      index: index,
    );
  }

  String _toText(Object? message) {
    if (message is GeneratedMessage) {
      try {
        // Compact: about a third smaller than indented JSON, so it is cheaper
        // to send and more fits under maxBodyLength. The extension indents it.
        return jsonEncode(message.toProto3Json(typeRegistry: typeRegistry));
      } catch (_) {
        // e.g. an `Any` field whose type is not in the registry.
        return message.toString();
      }
    }
    return '$message';
  }
}

/// Tracks the lifecycle of one call and publishes each change.
class GrpcCallTracker {
  GrpcCallTracker({
    required this.record,
    required this.encoder,
    required this.maxMessagesPerCall,
    GrpcCallStore? store,
  }) : _store = store ?? GrpcCallStore.instance;

  final GrpcCallRecord record;
  final GrpcMessageEncoder encoder;
  final int maxMessagesPerCall;
  final GrpcCallStore _store;

  bool get _isPending => record.status == GrpcCallStatus.pending;

  void addRequest(Object? message) {
    record.requests.add(encoder.encode(
      message,
      index: record.droppedRequests + record.requests.length,
    ));
    if (record.requests.length > maxMessagesPerCall) {
      record.requests.removeAt(0);
      record.droppedRequests++;
    }
    _store.publish(record);
  }

  void addResponse(Object? message) {
    record.responses.add(encoder.encode(
      message,
      index: record.droppedResponses + record.responses.length,
    ));
    if (record.responses.length > maxMessagesPerCall) {
      record.responses.removeAt(0);
      record.droppedResponses++;
    }
    _store.publish(record);
  }

  void setHeaders(Map<String, String> headers) {
    record.responseHeaders = Map.of(headers);
    _store.publish(record);
  }

  void setTrailers(Map<String, String> trailers) {
    record.responseTrailers = Map.of(trailers);
    _store.publish(record);
  }

  void succeed() {
    if (!_isPending) return;
    record
      ..status = GrpcCallStatus.success
      ..endTime = DateTime.now().millisecondsSinceEpoch;
    _store.publish(record);
  }

  void fail(Object error) {
    if (!_isPending) return;
    record
      ..status = GrpcCallStatus.error
      ..endTime = DateTime.now().millisecondsSinceEpoch;
    if (error is GrpcError) {
      record
        ..errorCode = error.code
        ..errorCodeName = error.codeName
        ..errorMessage = error.message;
    } else {
      record.errorMessage = error.toString();
    }
    _store.publish(record);
  }

  void cancel() {
    if (!_isPending) return;
    record
      ..status = GrpcCallStatus.cancelled
      ..endTime = DateTime.now().millisecondsSinceEpoch;
    _store.publish(record);
  }
}
