import 'dart:convert';
import 'dart:math' as math;

import 'package:devtools_app_shared/ui.dart';
import 'package:flutter/services.dart';
import 'package:grpc_devtools_logger/protocol.dart';
import 'package:material_ui/material_ui.dart';

import 'grpc_logger_controller.dart';
import 'json_viewer.dart';

String _time(int ms) {
  final t = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}.'
      '${t.millisecond.toString().padLeft(3, '0')}';
}

String _duration(GrpcCallRecord c) {
  final d = c.durationMs;
  if (d == null) return 'Pending';
  return d >= 1000 ? '${(d / 1000).toStringAsFixed(2)} s' : '$d ms';
}

String _statusText(GrpcCallRecord c) {
  switch (c.status) {
    case GrpcCallStatus.pending:
      return 'Pending';
    case GrpcCallStatus.success:
      return 'OK';
    case GrpcCallStatus.error:
      return c.errorCodeName ?? c.errorCode?.toString() ?? 'ERROR';
    case GrpcCallStatus.cancelled:
      return 'CANCELLED';
  }
}

void _copy(BuildContext context, String text, String what) {
  Clipboard.setData(ClipboardData(text: text));
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
    SnackBar(
        content: Text('Copied $what'), duration: const Duration(seconds: 1)),
  );
}

/// Single-line JSON when [body] parses, so it pastes cleanly into a shell.
String _compact(String body) {
  final decoded = tryDecodeJson(body);
  return decoded == null ? body : jsonEncode(decoded.value);
}

/// Builds a grpcurl command that replays a unary call.
String _grpcurl(GrpcCallRecord c) {
  String q(String s) => "'${s.replaceAll("'", r"'\''")}'";
  final buf = StringBuffer('grpcurl');
  if (c.requests.isNotEmpty) {
    buf.write(' -d ${q(_compact(c.requests.first.body))}');
  }
  c.requestMetadata.forEach((k, v) => buf.write(' -H ${q('$k: $v')}'));
  buf.write(' <host:port> ${c.method.replaceFirst('/', '')}');
  return buf.toString();
}

class GrpcLoggerScreen extends StatefulWidget {
  const GrpcLoggerScreen({super.key, this.controller});

  /// Supplied by tests; the screen creates its own otherwise.
  final GrpcLoggerController? controller;

  @override
  State<GrpcLoggerScreen> createState() => _GrpcLoggerScreenState();
}

class _GrpcLoggerScreenState extends State<GrpcLoggerScreen> {
  late final GrpcLoggerController controller =
      widget.controller ?? GrpcLoggerController();

  @override
  void initState() {
    super.initState();
    controller.init();
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Padding(
        padding: const EdgeInsets.all(denseSpacing),
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Toolbar(controller: controller),
                const SizedBox(height: denseSpacing),
                Expanded(child: _body()),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _body() {
    if (!controller.isConnected) {
      return const _CenteredMessage(
        'Not connected to an app.\n'
        'Run your app in debug mode and open DevTools from it.',
      );
    }
    return SplitPane(
      axis: Axis.horizontal,
      initialFractions: const [0.55, 0.45],
      minSizes: const [240, 240],
      children: [
        _CallTable(controller: controller),
        _DetailPane(controller: controller),
      ],
    );
  }
}

// ─── Toolbar ────────────────────────────────────────────────────────────────

class _Toolbar extends StatefulWidget {
  const _Toolbar({required this.controller});

  final GrpcLoggerController controller;

  @override
  State<_Toolbar> createState() => _ToolbarState();
}

class _ToolbarState extends State<_Toolbar> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final theme = Theme.of(context);
    const filters = StatusFilter.values;
    return SizedBox(
      height: defaultToolbarHeight,
      child: Row(
        children: [
          DevToolsButton(
            icon: c.paused ? Icons.play_arrow : Icons.pause,
            label: c.paused ? 'Resume' : 'Pause',
            tooltip: c.paused
                ? 'Resume adding new calls'
                : 'Stop adding new calls (the app keeps logging)',
            minScreenWidthForText: 900,
            onPressed: c.togglePaused,
          ),
          const SizedBox(width: denseSpacing),
          DevToolsButton(
            icon: Icons.block,
            label: 'Clear',
            tooltip: 'Clear all calls',
            minScreenWidthForText: 900,
            onPressed: c.clear,
          ),
          const SizedBox(width: denseSpacing),
          DevToolsButton(
            icon: Icons.refresh,
            label: 'Reload',
            tooltip: 'Load calls buffered in the app',
            minScreenWidthForText: 900,
            onPressed: c.refresh,
          ),
          const Spacer(),
          Text(
            c.visibleCalls.length == c.totalCount
                ? '${c.totalCount} calls'
                : '${c.visibleCalls.length} of ${c.totalCount} calls',
            style: theme.subtleTextStyle,
          ),
          const SizedBox(width: denseSpacing),
          DevToolsToggleButtonGroup(
            selectedStates: [for (final f in filters) f == c.statusFilter],
            onPressed: (i) => c.setStatusFilter(filters[i]),
            children: const [
              _ToggleLabel('All'),
              _ToggleLabel('Errors'),
              _ToggleLabel('Pending'),
            ],
          ),
          const SizedBox(width: denseSpacing),
          Flexible(
            child: ConstrainedBox(
              constraints:
                  const BoxConstraints(maxWidth: defaultSearchFieldWidth),
              child: DevToolsTextField(
                controller: _search,
                hintText: 'Filter',
                prefixIcon: const Icon(Icons.search, size: defaultIconSize),
                onChanged: c.setQuery,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ToggleLabel extends StatelessWidget {
  const _ToggleLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: denseSpacing),
        child: Text(text),
      );
}

// ─── Call table ─────────────────────────────────────────────────────────────

class _Col {
  const _Col(this.title, {this.width, this.alignRight = false});

  final String title;

  /// Fixed width, or null to take the remaining space.
  final double? width;
  final bool alignRight;
}

const _columns = [
  _Col('Method'),
  _Col('Status', width: 130),
  _Col('Type', width: 70),
  _Col('Duration', width: 90, alignRight: true),
  _Col('Time', width: 100, alignRight: true),
];

/// Below this width the table scrolls sideways instead of squeezing out the
/// Method column: the fixed columns (390) plus room for a method name.
const _minTableWidth = 580.0;

Widget _cell(_Col col, Widget child) {
  final aligned = Align(
    alignment: col.alignRight ? Alignment.centerRight : Alignment.centerLeft,
    child: child,
  );
  final padded = Padding(
    padding: const EdgeInsets.symmetric(horizontal: densePadding),
    child: aligned,
  );
  return col.width == null
      ? Expanded(child: padded)
      : SizedBox(width: col.width, child: padded);
}

class _CallTable extends StatefulWidget {
  const _CallTable({required this.controller});

  final GrpcLoggerController controller;

  @override
  State<_CallTable> createState() => _CallTableState();
}

class _CallTableState extends State<_CallTable> {
  final _scroll = ScrollController();
  final _horizontalScroll = ScrollController();
  final _focus = FocusNode();
  int _lastCount = 0;

  @override
  void dispose() {
    _scroll.dispose();
    _horizontalScroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Like the Network tab: keep following new calls while scrolled to the end.
  void _followNewCalls(int count) {
    final grew = count > _lastCount;
    _lastCount = count;
    if (!grew || !_scroll.hasClients) return;
    if (!_scroll.atScrollBottom) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  void _revealSelected(List<GrpcCallRecord> calls) {
    final i = calls.indexWhere((c) => c.id == widget.controller.selectedId);
    if (i == -1 || !_scroll.hasClients) return;
    final top = i * defaultRowHeight;
    final pos = _scroll.position;
    if (top < pos.pixels) {
      _scroll.jumpTo(top);
    } else if (top + defaultRowHeight > pos.pixels + pos.viewportDimension) {
      _scroll.jumpTo(top + defaultRowHeight - pos.viewportDimension);
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final delta = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowDown => 1,
      LogicalKeyboardKey.arrowUp => -1,
      _ => 0,
    };
    if (delta == 0) return KeyEventResult.ignored;
    widget.controller.selectRelative(delta);
    _revealSelected(widget.controller.visibleCalls);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final calls = c.visibleCalls;
    _followNewCalls(calls.length);

    final Widget body;
    if (calls.isEmpty) {
      body = _CenteredMessage(
        c.totalCount > 0
            ? 'No calls match the filter.'
            : c.appHasInterceptor
                ? 'Waiting for gRPC calls…'
                : 'No calls yet.\nMake sure your clients use '
                    'DevToolsLoggingInterceptor(), then make a call.',
      );
    } else {
      body = Focus(
        focusNode: _focus,
        onKeyEvent: _onKey,
        child: ListView.builder(
          controller: _scroll,
          itemExtent: defaultRowHeight,
          itemCount: calls.length,
          itemBuilder: (context, i) => _CallRow(
            call: calls[i],
            index: i,
            selected: calls[i].id == c.selectedId,
            onTap: () {
              _focus.requestFocus();
              c.select(calls[i].id);
            },
          ),
        ),
      );
    }

    return RoundedOutlinedBorder(
      clip: true,
      child: LayoutBuilder(
        builder: (context, constraints) => Scrollbar(
          controller: _horizontalScroll,
          thumbVisibility: true,
          child: SingleChildScrollView(
            controller: _horizontalScroll,
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: math.max(constraints.maxWidth, _minTableWidth),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const _TableHeader(),
                  Expanded(child: body),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TableHeader extends StatelessWidget {
  const _TableHeader();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      height: defaultHeaderHeight,
      padding: const EdgeInsets.symmetric(horizontal: densePadding),
      decoration: BoxDecoration(
        border: Border(bottom: defaultBorderSide(theme)),
      ),
      child: Row(
        children: [
          for (final col in _columns)
            _cell(col, Text(col.title, style: theme.boldTextStyle)),
        ],
      ),
    );
  }
}

class _CallRow extends StatelessWidget {
  const _CallRow({
    required this.call,
    required this.index,
    required this.selected,
    required this.onTap,
  });

  final GrpcCallRecord call;
  final int index;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final error = call.status == GrpcCallStatus.error;
    final pending = call.status == GrpcCallStatus.pending;
    final base = theme.regularTextStyle;
    final emphasis = error ? base.copyWith(color: scheme.error) : base;

    final background = selected
        ? scheme.selectedRowBackgroundColor
        : index.isEven
            ? scheme.alternatingBackgroundColor1
            : scheme.alternatingBackgroundColor2;

    Text text(String s, [TextStyle? style]) => Text(
          s,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: style ?? base,
        );

    return Material(
      color: background,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: densePadding),
          child: Row(
            children: [
              _cell(
                _columns[0],
                Text.rich(
                  TextSpan(children: [
                    TextSpan(text: call.methodName, style: emphasis),
                    TextSpan(
                      text: '  ${call.serviceName}',
                      style: theme.subtleTextStyle,
                    ),
                  ]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              _cell(
                _columns[1],
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (pending) ...[
                      const SizedBox(
                        width: smallProgressSize,
                        height: smallProgressSize,
                        child: CircularProgressIndicator(strokeWidth: 1.5),
                      ),
                      const SizedBox(width: densePadding),
                    ],
                    Flexible(
                      child: text(
                        _statusText(call),
                        call.status == GrpcCallStatus.cancelled
                            ? theme.subtleTextStyle
                            : emphasis,
                      ),
                    ),
                  ],
                ),
              ),
              _cell(
                _columns[2],
                text(call.kind == GrpcCallKind.unary ? 'unary' : 'stream'),
              ),
              _cell(
                _columns[3],
                text(_duration(call), pending ? theme.subtleTextStyle : null),
              ),
              _cell(_columns[4], text(_time(call.startTime))),
            ],
          ),
        ),
      ),
    );
  }
}

// ─── Detail pane ────────────────────────────────────────────────────────────

class _DetailPane extends StatelessWidget {
  const _DetailPane({required this.controller});

  final GrpcLoggerController controller;

  @override
  Widget build(BuildContext context) {
    final call = controller.selected;
    if (call == null) {
      return const RoundedOutlinedBorder(
        child: _CenteredMessage('Select a call to see details.'),
      );
    }
    final theme = Theme.of(context);
    // Kept above the selection so the open tab survives switching calls.
    return DefaultTabController(
      length: 3,
      child: RoundedOutlinedBorder(
        clip: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              height: defaultHeaderHeight + densePadding,
              decoration: BoxDecoration(
                border: Border(bottom: defaultBorderSide(theme)),
              ),
              child: TabBar(
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                labelStyle: theme.regularTextStyle,
                unselectedLabelStyle: theme.regularTextStyle,
                dividerHeight: 0,
                tabs: [
                  const Tab(text: 'Headers'),
                  Tab(text: 'Request (${call.requests.length})'),
                  Tab(text: 'Response (${call.responses.length})'),
                ],
              ),
            ),
            Expanded(
              child: TabBarView(
                physics: defaultTabBarViewPhysics,
                children: [
                  _HeadersView(call: call),
                  _MessagesView(
                    key: ValueKey('req-${call.id}'),
                    controller: controller,
                    call: call,
                    messages: call.requests,
                    dropped: call.droppedRequests,
                    label: 'request',
                  ),
                  _MessagesView(
                    key: ValueKey('res-${call.id}'),
                    controller: controller,
                    call: call,
                    messages: call.responses,
                    dropped: call.droppedResponses,
                    label: 'response',
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─── Headers tab ────────────────────────────────────────────────────────────

class _HeadersView extends StatelessWidget {
  const _HeadersView({required this.call});

  final GrpcCallRecord call;

  @override
  Widget build(BuildContext context) {
    final pending = call.status == GrpcCallStatus.pending;
    final general = <(String, String)>[
      ('Method', call.method),
      ('Service', call.serviceName),
      ('Type', call.kind == GrpcCallKind.unary ? 'unary' : 'streaming'),
      (
        'Status',
        call.errorCode != null
            ? '${call.errorCode} ${call.errorCodeName ?? ''}'.trim()
            : _statusText(call),
      ),
      if (call.errorMessage != null) ('Error', call.errorMessage!),
      ('Started', _time(call.startTime)),
      ('Duration', _duration(call)),
      if (call.timeoutMs != null) ('Timeout', '${call.timeoutMs} ms'),
    ];

    String? emptyText(Map<String, String>? m) => m == null
        ? (pending ? 'Not received yet' : 'None')
        : (m.isEmpty ? 'None' : null);

    return SelectionArea(
      child: ListView(
        padding: const EdgeInsets.symmetric(vertical: densePadding),
        children: [
          _Section(
            title: 'General',
            rows: general,
            trailing: Wrap(
              spacing: denseSpacing,
              runSpacing: densePadding,
              children: [
                DevToolsButton(
                  icon: Icons.copy,
                  label: 'Copy method',
                  onPressed: () => _copy(context, call.method, 'method'),
                ),
                if (call.kind == GrpcCallKind.unary)
                  DevToolsButton(
                    icon: Icons.terminal,
                    label: 'Copy as grpcurl',
                    onPressed: () =>
                        _copy(context, _grpcurl(call), 'grpcurl command'),
                  ),
              ],
            ),
          ),
          _Section(
            title: 'Request Metadata',
            rows: [
              for (final e in call.requestMetadata.entries) (e.key, e.value)
            ],
            emptyText: emptyText(call.requestMetadata),
          ),
          _Section(
            title: 'Response Headers',
            rows: [
              for (final e in (call.responseHeaders ?? const {}).entries)
                (e.key, e.value),
            ],
            emptyText: emptyText(call.responseHeaders),
          ),
          _Section(
            title: 'Response Trailers',
            rows: [
              for (final e in (call.responseTrailers ?? const {}).entries)
                (e.key, e.value),
            ],
            emptyText: emptyText(call.responseTrailers),
          ),
        ],
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({
    required this.title,
    required this.rows,
    this.emptyText,
    this.trailing,
  });

  final String title;
  final List<(String, String)> rows;
  final String? emptyText;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ExpansionTile(
      title: Text(title, style: theme.boldTextStyle),
      initiallyExpanded: true,
      dense: true,
      visualDensity: VisualDensity.compact,
      tilePadding: const EdgeInsets.symmetric(horizontal: denseSpacing),
      childrenPadding: const EdgeInsets.only(
        left: largeSpacing,
        right: denseSpacing,
        bottom: denseSpacing,
      ),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      shape: const Border(),
      collapsedShape: const Border(),
      children: [
        if (rows.isEmpty && emptyText != null)
          Text(emptyText!, style: theme.subtleTextStyle),
        for (final (k, v) in rows)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 150,
                  child: Text('$k:', style: theme.subtleTextStyle),
                ),
                Expanded(child: Text(v, style: theme.fixedFontStyle)),
              ],
            ),
          ),
        if (trailing != null) ...[
          const SizedBox(height: denseSpacing),
          trailing!,
        ],
      ],
    );
  }
}

// ─── Request / Response tabs ────────────────────────────────────────────────

class _MessagesView extends StatefulWidget {
  const _MessagesView({
    super.key,
    required this.controller,
    required this.call,
    required this.messages,
    required this.dropped,
    required this.label,
  });

  final GrpcLoggerController controller;
  final GrpcCallRecord call;
  final List<GrpcMessageRecord> messages;
  final int dropped;
  final String label;

  @override
  State<_MessagesView> createState() => _MessagesViewState();
}

class _MessagesViewState extends State<_MessagesView> {
  JsonExpansion _expansion = JsonExpansion.auto;

  /// Bumped by Expand all / Collapse all to rebuild the trees.
  int _generation = 0;

  void _setExpansion(JsonExpansion e) => setState(() {
        _expansion = e;
        _generation++;
      });

  String _textFor(GrpcMessageRecord m, bool pretty) {
    final decoded = tryDecodeJson(m.body);
    if (decoded == null) return m.body;
    return pretty ? prettyJson(decoded.value) : jsonEncode(decoded.value);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pretty = widget.controller.prettyJson;
    final messages = widget.messages;

    final toolbar = Container(
      height: defaultHeaderHeight + densePadding,
      padding: const EdgeInsets.symmetric(horizontal: densePadding),
      decoration:
          BoxDecoration(border: Border(bottom: defaultBorderSide(theme))),
      child: Row(
        children: [
          DevToolsToggleButtonGroup(
            selectedStates: [pretty, !pretty],
            onPressed: (i) => widget.controller.setPrettyJson(i == 0),
            children: const [_ToggleLabel('Pretty'), _ToggleLabel('Raw')],
          ),
          if (pretty) ...[
            const SizedBox(width: densePadding),
            DevToolsButton.iconOnly(
              icon: Icons.unfold_more,
              tooltip: 'Expand all',
              outlined: false,
              onPressed: () => _setExpansion(JsonExpansion.expandAll),
            ),
            DevToolsButton.iconOnly(
              icon: Icons.unfold_less,
              tooltip: 'Collapse all',
              outlined: false,
              onPressed: () => _setExpansion(JsonExpansion.collapseAll),
            ),
          ],
          const Spacer(),
          if (messages.length > 1 || widget.dropped > 0)
            Text(
              '${messages.length} messages'
              '${widget.dropped > 0 ? ' (+${widget.dropped} older dropped)' : ''}',
              style: theme.subtleTextStyle,
            ),
          DevToolsButton.iconOnly(
            icon: Icons.copy,
            tooltip: 'Copy ${widget.label}',
            outlined: false,
            onPressed: messages.isEmpty
                ? null
                : () => _copy(
                      context,
                      messages.map((m) => _textFor(m, pretty)).join('\n'),
                      widget.label,
                    ),
          ),
        ],
      ),
    );

    final Widget body;
    if (messages.isEmpty) {
      body = _CenteredMessage(
        widget.call.status == GrpcCallStatus.pending
            ? 'Waiting for ${widget.label}…'
            : 'No ${widget.label} messages.',
      );
    } else if (messages.length == 1) {
      body = _MessageBody(
        key: ValueKey(_generation),
        message: messages.single,
        pretty: pretty,
        expansion: _expansion,
        lazy: true,
      );
    } else {
      body = ListView.builder(
        padding: const EdgeInsets.all(denseSpacing),
        itemCount: messages.length,
        itemBuilder: (context, i) {
          final m = messages[i];
          final offset = m.timestamp - widget.call.startTime;
          return Padding(
            padding: const EdgeInsets.only(bottom: denseSpacing),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '#${i + 1 + widget.dropped}  +$offset ms',
                  style: theme.subtleTextStyle,
                ),
                const SizedBox(height: densePadding),
                _MessageBody(
                  key: ValueKey('$_generation-$i'),
                  message: m,
                  pretty: pretty,
                  expansion: _expansion,
                  lazy: false,
                ),
                const PaddedDivider.thin(),
              ],
            ),
          );
        },
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [toolbar, Expanded(child: body)],
    );
  }
}

class _MessageBody extends StatelessWidget {
  const _MessageBody({
    super.key,
    required this.message,
    required this.pretty,
    required this.expansion,
    required this.lazy,
  });

  final GrpcMessageRecord message;
  final bool pretty;
  final JsonExpansion expansion;

  /// True when this body fills the tab (lazy list); false inside a list.
  final bool lazy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final decoded = message.truncated ? null : tryDecodeJson(message.body);

    final Widget content;
    if (pretty && decoded != null) {
      content = JsonTreeView(
        data: decoded.value,
        expansion: expansion,
        shrinkWrap: !lazy,
      );
    } else {
      final text = decoded != null ? jsonEncode(decoded.value) : message.body;
      final selectable = SelectableText(text, style: theme.fixedFontStyle);
      content = lazy
          ? SingleChildScrollView(
              padding: const EdgeInsets.all(denseSpacing),
              child: selectable,
            )
          : selectable;
    }

    if (!message.truncated) return content;

    final banner = Container(
      width: double.infinity,
      padding: const EdgeInsets.all(densePadding),
      color: theme.colorScheme.warningContainer,
      child: Text(
        'Truncated by maxBodyLength, so it is shown as raw text.',
        style: theme.regularTextStyle.copyWith(
          color: theme.colorScheme.onWarningContainer,
        ),
      ),
    );
    return lazy
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [banner, Expanded(child: content)],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [banner, content],
          );
  }
}

// ─── Shared ─────────────────────────────────────────────────────────────────

class _CenteredMessage extends StatelessWidget {
  const _CenteredMessage(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(defaultSpacing),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: Theme.of(context).subtleTextStyle,
        ),
      ),
    );
  }
}
