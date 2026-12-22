import 'dart:async';

import 'package:devtools_extensions/devtools_extensions.dart';
import 'package:flutter/foundation.dart';
import 'package:grpc_devtools_logger/protocol.dart';
import 'package:vm_service/vm_service.dart';

enum StatusFilter { all, errors, pending }

/// Holds the calls received from the app and the current UI filter state.
class GrpcLoggerController extends ChangeNotifier {
  /// Insertion-ordered: oldest first.
  final Map<String, GrpcCallRecord> _calls = {};

  StreamSubscription<Event>? _eventSubscription;
  Timer? _pingTimer;
  bool _disposed = false;

  /// The app stops sending live events when not pinged for 75 s; ping well
  /// within that, even when a hidden browser tab throttles timers to 1/min.
  static const _pingInterval = Duration(seconds: 15);

  /// True once we know the app uses `DevToolsLoggingInterceptor`.
  bool appHasInterceptor = false;

  bool get isConnected =>
      debugConnected ?? serviceManager.connectedState.value.connected;

  /// Tests set this to render the call list without a real app.
  @visibleForTesting
  bool? debugConnected;

  @visibleForTesting
  void debugAddCall(GrpcCallRecord record) {
    _upsert(record);
    _notify();
  }

  String? selectedId;
  String query = '';
  StatusFilter statusFilter = StatusFilter.all;

  /// Stop adding new calls to the list (the app keeps logging).
  bool paused = false;

  /// Request/Response tabs: collapsible tree (true) or raw text (false).
  bool prettyJson = true;

  void init() {
    serviceManager.connectedState.addListener(_onConnectionChanged);
    _onConnectionChanged();
  }

  @override
  void dispose() {
    _disposed = true;
    serviceManager.connectedState.removeListener(_onConnectionChanged);
    unawaited(_eventSubscription?.cancel());
    _pingTimer?.cancel();
    super.dispose();
  }

  Future<void> _ping() async {
    try {
      final response = await serviceManager
          .callServiceExtensionOnMainIsolate(kPingMethod)
          .timeout(const Duration(seconds: 5));
      // The app stopped sending while we were away: reload what it buffered.
      if (response.json?['resync'] == true) await refresh();
    } catch (_) {
      // No interceptor yet, or the isolate is paused.
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _onConnectionChanged() {
    unawaited(_eventSubscription?.cancel());
    _eventSubscription = null;
    _pingTimer?.cancel();
    _pingTimer = null;

    final service = serviceManager.service;
    if (isConnected && service != null) {
      // ServiceManager already subscribes to the Extension stream.
      _eventSubscription = service.onExtensionEvent.listen(_onExtensionEvent);
      _pingTimer = Timer.periodic(_pingInterval, (_) => unawaited(_ping()));
      unawaited(refresh());
    }
    _notify();
  }

  void _onExtensionEvent(Event event) {
    if (event.extensionKind == kReadyEventKind) {
      unawaited(refresh());
      return;
    }
    if (event.extensionKind != kGrpcCallEventKind) return;
    final data = event.extensionData?.data;
    if (data == null) return;
    appHasInterceptor = true;
    if (paused && !_calls.containsKey(data['id'])) return;
    _upsert(
      GrpcCallRecord.fromJson(Map<String, Object?>.from(data)),
      delta: data['delta'] == true,
    );
    _notify();
  }

  /// [delta]: [record] holds only the messages added since the last event.
  void _upsert(GrpcCallRecord record, {bool delta = false}) {
    final existing = _calls[record.id];
    if (existing != null && existing.revision > record.revision) return;
    _calls[record.id] = delta && existing != null
        ? GrpcCallRecord.mergeDelta(existing, record)
        : record;
  }

  /// Loads calls the app buffered before DevTools connected.
  Future<void> refresh() async {
    try {
      final response = await serviceManager
          .callServiceExtensionOnMainIsolate(kGetCallsMethod)
          .timeout(const Duration(seconds: 5));
      final calls = (response.json?['calls'] as List?) ?? const [];
      for (final c in calls) {
        _upsert(GrpcCallRecord.fromJson(Map<String, Object?>.from(c as Map)));
      }
      appHasInterceptor = true;
    } catch (_) {
      // Extension not registered yet: no interceptor has been created, or
      // the isolate is paused at a breakpoint. Live events still arrive.
    }
    _notify();
  }

  Future<void> clear() async {
    _calls.clear();
    selectedId = null;
    _notify();
    try {
      await serviceManager.callServiceExtensionOnMainIsolate(kClearCallsMethod);
    } catch (_) {}
  }

  void select(String? id) {
    selectedId = id;
    _notify();
  }

  void setQuery(String value) {
    query = value.trim().toLowerCase();
    _notify();
  }

  void setStatusFilter(StatusFilter value) {
    statusFilter = value;
    _notify();
  }

  void setPrettyJson(bool value) {
    prettyJson = value;
    _notify();
  }

  /// Moves the selection up (-1) or down (+1) in [visibleCalls].
  void selectRelative(int delta) {
    final calls = visibleCalls;
    if (calls.isEmpty) return;
    final current = calls.indexWhere((c) => c.id == selectedId);
    final next = current == -1
        ? (delta > 0 ? 0 : calls.length - 1)
        : (current + delta).clamp(0, calls.length - 1);
    select(calls[next].id);
  }

  void togglePaused() {
    paused = !paused;
    _notify();
  }

  int get totalCount => _calls.length;

  GrpcCallRecord? get selected =>
      selectedId == null ? null : _calls[selectedId];

  /// Oldest first (like the Network tab), after search + status filter.
  List<GrpcCallRecord> get visibleCalls {
    return _calls.values.where((c) {
      switch (statusFilter) {
        case StatusFilter.all:
          break;
        case StatusFilter.errors:
          if (c.status != GrpcCallStatus.error) return false;
        case StatusFilter.pending:
          if (c.status != GrpcCallStatus.pending) return false;
      }
      if (query.isEmpty) return true;
      return c.method.toLowerCase().contains(query) ||
          (c.errorMessage?.toLowerCase().contains(query) ?? false);
    }).toList();
  }
}
