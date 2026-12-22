// Run with: flutter test --platform chrome
// (devtools_extensions imports dart:js_interop, so the VM can't load it.)
import 'dart:ui' show Offset, PointerDeviceKind, Size;

import 'package:devtools_extensions/devtools_extensions.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc_devtools_logger/protocol.dart';
import 'package:grpc_devtools_logger_extension/main.dart';
import 'package:grpc_devtools_logger_extension/src/grpc_logger_controller.dart';
import 'package:grpc_devtools_logger_extension/src/grpc_logger_screen.dart';

const _cartJson =
    '{\n  "cartId": "c-1",\n  "items": [\n    {\n      "sku": "A1",\n'
    '      "qty": 2\n    }\n  ],\n  "paid": false\n}';

GrpcCallRecord _call(
  String id,
  GrpcCallStatus status, {
  String method = '/proto.bff.mobile.v1.CartService/GetCart',
  GrpcCallKind kind = GrpcCallKind.unary,
  List<GrpcMessageRecord>? responses,
}) =>
    GrpcCallRecord(
      id: id,
      method: method,
      kind: kind,
      status: status,
      startTime: 1700000000000,
      endTime: status == GrpcCallStatus.pending ? null : 1700000000120,
      timeoutMs: 30000,
      requestMetadata: {'x-app': 'test'},
      responseHeaders: {'content-type': 'application/grpc'},
      responseTrailers: {'grpc-status': '0'},
      requests: [
        const GrpcMessageRecord(
            timestamp: 1700000000000, body: '{\n  "id": "1"\n}'),
      ],
      responses: responses ??
          [const GrpcMessageRecord(timestamp: 1700000000120, body: _cartJson)],
      errorCode: status == GrpcCallStatus.error ? 5 : null,
      errorCodeName: status == GrpcCallStatus.error ? 'NOT_FOUND' : null,
      errorMessage: status == GrpcCallStatus.error ? 'cart not found' : null,
    );

Future<GrpcLoggerController> _pumpScreen(
  WidgetTester tester, {
  double width = 1400,
  required List<GrpcCallRecord> calls,
}) async {
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final controller = GrpcLoggerController()..debugConnected = true;
  await tester.pumpWidget(
    DevToolsExtension(child: GrpcLoggerScreen(controller: controller)),
  );
  for (final c in calls) {
    controller.debugAddCall(c);
  }
  await tester.pump();
  return controller;
}

Future<void> _openTab(WidgetTester tester, String prefix) async {
  // Tab labels are 'Headers', 'Request (n)', 'Response (n)'.
  await tester.tap(find.textContaining(RegExp('^$prefix( \\(\\d+\\))?\$')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

void main() {
  testWidgets('renders inside DevToolsExtension without errors',
      (tester) async {
    await tester.pumpWidget(const GrpcLoggerDevToolsExtension());
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(DevToolsExtension), findsOneWidget);
  });

  for (final width in [800.0, 1400.0]) {
    testWidgets('table and every detail tab render at ${width}px',
        (tester) async {
      await _pumpScreen(tester, width: width, calls: [
        _call('1', GrpcCallStatus.success),
        _call('2', GrpcCallStatus.error),
        _call('3', GrpcCallStatus.pending),
      ]);
      expect(tester.takeException(), isNull);
      for (final h in ['Method', 'Status', 'Type', 'Duration', 'Time']) {
        expect(find.text(h), findsOneWidget, reason: 'column $h');
      }
      expect(find.text('NOT_FOUND'), findsOneWidget);

      // Oldest first, like the Network tab: row 0 = success, row 1 = error.
      await tester.tap(find.text('NOT_FOUND'));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('cart not found'), findsOneWidget); // Headers tab

      for (final tab in ['Request', 'Response', 'Headers']) {
        await _openTab(tester, tab);
        expect(tester.takeException(), isNull, reason: 'tab $tab');
      }
    });
  }

  for (final width in [520.0, 640.0, 740.0]) {
    testWidgets('narrow ${width}px: Method stays visible, table scrolls',
        (tester) async {
      await _pumpScreen(tester, width: width, calls: [
        _call('1', GrpcCallStatus.success),
        _call('2', GrpcCallStatus.error),
      ]);
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.text('Method')).width, greaterThan(0));
      expect(find.text('Method').hitTestable(), findsOneWidget);

      final before = tester.getTopLeft(find.text('Time')).dx;
      await tester.drag(find.text('Method'), const Offset(-400, 0),
          kind: PointerDeviceKind.touch);
      await tester.pump();
      expect(tester.getTopLeft(find.text('Time')).dx, lessThan(before));
      expect(find.text('Time').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('response JSON: pretty tree, collapse/expand, raw',
      (tester) async {
    final controller = await _pumpScreen(tester, calls: [
      _call('1', GrpcCallStatus.success),
    ]);
    await tester.tap(find.textContaining('GetCart', findRichText: true));
    await tester.pump();
    await _openTab(tester, 'Response');

    // Pretty: keys rendered as tree lines.
    expect(find.textContaining('"cartId"', findRichText: true), findsOneWidget);
    expect(find.textContaining('"sku"', findRichText: true), findsOneWidget);

    // Collapse all keeps the root open and folds its children to a summary.
    await tester.tap(find.byTooltip('Collapse all'));
    await tester.pump();
    expect(find.textContaining('"sku"', findRichText: true), findsNothing);
    expect(find.textContaining('1 item', findRichText: true), findsOneWidget);
    expect(find.textContaining('"cartId"', findRichText: true), findsOneWidget);

    // Expand all brings them back.
    await tester.tap(find.byTooltip('Expand all'));
    await tester.pump();
    expect(find.textContaining('"sku"', findRichText: true), findsOneWidget);

    // Raw: compact single-line JSON.
    await tester.tap(find.text('Raw'));
    await tester.pump();
    expect(controller.prettyJson, isFalse);
    expect(
      find.text('{"cartId":"c-1","items":[{"sku":"A1","qty":2}],"paid":false}'),
      findsOneWidget,
    );
    expect(find.byTooltip('Expand all'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('stream with several messages and a truncated body',
      (tester) async {
    await _pumpScreen(tester, calls: [
      _call(
        's',
        GrpcCallStatus.success,
        method: '/proto.Chat/Watch',
        kind: GrpcCallKind.streaming,
        responses: const [
          GrpcMessageRecord(timestamp: 1700000000010, body: '{"n": 1}'),
          GrpcMessageRecord(timestamp: 1700000000020, body: '{"n": 2}'),
          GrpcMessageRecord(
              timestamp: 1700000000030, body: '{"n": 3, "te', truncated: true),
        ],
      ),
    ]);
    await tester.tap(find.textContaining('Watch', findRichText: true));
    await tester.pump();
    await _openTab(tester, 'Response');

    expect(find.text('3 messages'), findsOneWidget);
    expect(find.text('#1  +10 ms'), findsOneWidget);
    expect(find.textContaining('Truncated by maxBodyLength'), findsOneWidget);
    expect(find.text('{"n": 3, "te'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an error without a name shows its code', (tester) async {
    await _pumpScreen(tester, calls: [
      _call('1', GrpcCallStatus.success)
        ..status = GrpcCallStatus.error
        ..errorCode = 4103
        ..errorMessage = 'wrong code',
    ]);
    expect(find.text('4103'), findsOneWidget);
    await tester.tap(find.text('4103'));
    await tester.pump();
    expect(find.text('wrong code'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('arrow keys move the selection', (tester) async {
    final controller = await _pumpScreen(tester, calls: [
      _call('1', GrpcCallStatus.success),
      _call('2', GrpcCallStatus.error),
    ]);
    await tester.tap(find.text('OK'));
    await tester.pump();
    expect(controller.selectedId, '1');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(controller.selectedId, '2');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(controller.selectedId, '1');
  });
}
