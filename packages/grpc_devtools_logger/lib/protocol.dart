/// Data model and constants shared by the app-side interceptor and the
/// DevTools extension.
///
/// This library must stay free of `dart:io` and `package:grpc` imports so the
/// DevTools extension (a Flutter web app) can import it.
library;

/// `postEvent` kind used for every call update.
const String kGrpcCallEventKind = 'grpc_devtools_logger:call';

/// `postEvent` kind sent once when the app registers its service extensions
/// (first interceptor created, also after a hot restart). The extension
/// answers by loading the buffer, which also starts live events.
const String kReadyEventKind = 'grpc_devtools_logger:ready';

/// Service extension that returns the calls buffered in the app.
const String kGetCallsMethod = 'ext.grpc_devtools_logger.getCalls';

/// Service extension that clears the app-side buffer.
const String kClearCallsMethod = 'ext.grpc_devtools_logger.clear';

/// Service extension the extension calls periodically while it is open.
///
/// The app only sends live events while a listener has pinged recently, so
/// an app with no DevTools tab open pays almost nothing per call. The reply
/// is `{"resync": true}` when the app had stopped sending, telling the
/// extension to reload the buffer with [kGetCallsMethod].
const String kPingMethod = 'ext.grpc_devtools_logger.ping';

enum GrpcCallKind { unary, streaming }

enum GrpcCallStatus { pending, success, error, cancelled }

int _int(Object? v) => (v as num).toInt();
int? _intOrNull(Object? v) => v == null ? null : (v as num).toInt();

Map<String, String> _stringMap(Object? v) => v == null
    ? <String, String>{}
    : (v as Map).map((k, val) => MapEntry('$k', '$val'));

Map<String, String>? _stringMapOrNull(Object? v) =>
    v == null ? null : _stringMap(v);

/// One request or response message.
class GrpcMessageRecord {
  const GrpcMessageRecord({
    required this.timestamp,
    required this.body,
    this.truncated = false,
    this.index = 0,
  });

  factory GrpcMessageRecord.fromJson(Map<String, Object?> json) =>
      GrpcMessageRecord(
        timestamp: _int(json['t']),
        body: json['b'] as String? ?? '',
        truncated: json['tr'] == true,
        index: _int(json['i'] ?? 0),
      );

  /// Milliseconds since epoch.
  final int timestamp;

  /// Position of this message in its direction of the call, counting from 0
  /// and including messages dropped by `maxMessagesPerCall`.
  final int index;

  /// Compact proto3 JSON (or `toString()` if JSON conversion failed).
  final String body;

  /// True when [body] was cut to the interceptor's `maxBodyLength`.
  final bool truncated;

  Map<String, Object?> toJson() => {
        't': timestamp,
        'b': body,
        if (truncated) 'tr': true,
        if (index != 0) 'i': index,
      };
}

/// Everything we know about one gRPC call.
class GrpcCallRecord {
  GrpcCallRecord({
    required this.id,
    required this.method,
    required this.kind,
    required this.startTime,
    this.status = GrpcCallStatus.pending,
    this.revision = 0,
    this.endTime,
    this.timeoutMs,
    Map<String, String>? requestMetadata,
    this.responseHeaders,
    this.responseTrailers,
    List<GrpcMessageRecord>? requests,
    List<GrpcMessageRecord>? responses,
    this.droppedRequests = 0,
    this.droppedResponses = 0,
    this.errorCode,
    this.errorCodeName,
    this.errorMessage,
  })  : requestMetadata = requestMetadata ?? <String, String>{},
        requests = requests ?? <GrpcMessageRecord>[],
        responses = responses ?? <GrpcMessageRecord>[];

  factory GrpcCallRecord.fromJson(Map<String, Object?> json) {
    List<GrpcMessageRecord> messages(Object? v) => v == null
        ? <GrpcMessageRecord>[]
        : (v as List)
            .map((e) =>
                GrpcMessageRecord.fromJson(Map<String, Object?>.from(e as Map)))
            .toList();

    return GrpcCallRecord(
      id: json['id'] as String,
      method: json['method'] as String,
      kind: GrpcCallKind.values.byName(json['kind'] as String),
      status: GrpcCallStatus.values.byName(json['status'] as String),
      revision: _int(json['rev'] ?? 0),
      startTime: _int(json['start']),
      endTime: _intOrNull(json['end']),
      timeoutMs: _intOrNull(json['timeoutMs']),
      requestMetadata: _stringMap(json['reqMeta']),
      responseHeaders: _stringMapOrNull(json['headers']),
      responseTrailers: _stringMapOrNull(json['trailers']),
      requests: messages(json['requests']),
      responses: messages(json['responses']),
      droppedRequests: _int(json['droppedReq'] ?? 0),
      droppedResponses: _int(json['droppedRes'] ?? 0),
      errorCode: _intOrNull(json['errCode']),
      errorCodeName: json['errName'] as String?,
      errorMessage: json['errMsg'] as String?,
    );
  }

  final String id;

  /// Full path, e.g. `/helloworld.Greeter/SayHello`.
  final String method;
  final GrpcCallKind kind;
  GrpcCallStatus status;

  /// Incremented on every update so the extension can ignore stale copies.
  int revision;

  final int startTime;
  int? endTime;
  int? timeoutMs;
  final Map<String, String> requestMetadata;
  Map<String, String>? responseHeaders;
  Map<String, String>? responseTrailers;
  final List<GrpcMessageRecord> requests;
  final List<GrpcMessageRecord> responses;

  /// Messages discarded because the call exceeded `maxMessagesPerCall`.
  int droppedRequests;
  int droppedResponses;

  int? errorCode;
  String? errorCodeName;
  String? errorMessage;

  int? get durationMs => endTime == null ? null : endTime! - startTime;

  /// `helloworld.Greeter` from `/helloworld.Greeter/SayHello`.
  String get serviceName {
    final parts = method.split('/');
    return parts.length >= 3 ? parts[1] : method;
  }

  /// `SayHello` from `/helloworld.Greeter/SayHello`.
  String get methodName => method.split('/').last;

  /// Every field, with all kept messages.
  Map<String, Object?> toJson() => _toJson(requests, responses);

  /// Every field, but only the messages whose index is at least
  /// [requestsFrom] / [responsesFrom]: what changed since the last event.
  /// Marked with `"delta": true`; apply it with [mergeDelta].
  Map<String, Object?> toDeltaJson({
    required int requestsFrom,
    required int responsesFrom,
  }) =>
      {
        ..._toJson(
          requests.where((m) => m.index >= requestsFrom),
          responses.where((m) => m.index >= responsesFrom),
        ),
        'delta': true,
      };

  /// [update] with the messages of [previous] that it did not resend.
  ///
  /// Use when [update] came from [toDeltaJson].
  static GrpcCallRecord mergeDelta(
    GrpcCallRecord previous,
    GrpcCallRecord update,
  ) {
    List<GrpcMessageRecord> merge(
      List<GrpcMessageRecord> old,
      List<GrpcMessageRecord> added,
    ) {
      if (added.isEmpty) return old;
      final first = added.first.index;
      return [...old.where((m) => m.index < first), ...added];
    }

    return GrpcCallRecord(
      id: update.id,
      method: update.method,
      kind: update.kind,
      startTime: update.startTime,
      status: update.status,
      revision: update.revision,
      endTime: update.endTime,
      timeoutMs: update.timeoutMs,
      requestMetadata: update.requestMetadata,
      responseHeaders: update.responseHeaders,
      responseTrailers: update.responseTrailers,
      requests: merge(previous.requests, update.requests),
      responses: merge(previous.responses, update.responses),
      droppedRequests: update.droppedRequests,
      droppedResponses: update.droppedResponses,
      errorCode: update.errorCode,
      errorCodeName: update.errorCodeName,
      errorMessage: update.errorMessage,
    );
  }

  Map<String, Object?> _toJson(
    Iterable<GrpcMessageRecord> requests,
    Iterable<GrpcMessageRecord> responses,
  ) =>
      {
        'id': id,
        'method': method,
        'kind': kind.name,
        'status': status.name,
        'rev': revision,
        'start': startTime,
        if (endTime != null) 'end': endTime,
        if (timeoutMs != null) 'timeoutMs': timeoutMs,
        'reqMeta': requestMetadata,
        if (responseHeaders != null) 'headers': responseHeaders,
        if (responseTrailers != null) 'trailers': responseTrailers,
        'requests': requests.map((m) => m.toJson()).toList(),
        'responses': responses.map((m) => m.toJson()).toList(),
        if (droppedRequests > 0) 'droppedReq': droppedRequests,
        if (droppedResponses > 0) 'droppedRes': droppedResponses,
        if (errorCode != null) 'errCode': errorCode,
        if (errorCodeName != null) 'errName': errorCodeName,
        if (errorMessage != null) 'errMsg': errorMessage,
      };
}
