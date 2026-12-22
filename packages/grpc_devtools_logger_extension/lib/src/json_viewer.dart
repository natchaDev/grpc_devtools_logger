import 'dart:convert';

import 'package:devtools_app_shared/ui.dart';
import 'package:material_ui/material_ui.dart';

/// The decoded JSON value, or null when [text] is not valid JSON.
///
/// Wrapped in a record so a JSON `null` body can be told apart from a failure.
({Object? value})? tryDecodeJson(String text) {
  try {
    return (value: jsonDecode(text));
  } on FormatException {
    return null;
  }
}

const _prettyEncoder = JsonEncoder.withIndent('  ');

String prettyJson(Object? value) => _prettyEncoder.convert(value);

/// Which containers start collapsed.
enum JsonExpansion {
  /// Collapse containers nested deeper than [JsonTreeView.autoExpandDepth].
  auto,
  expandAll,
  collapseAll,
}

enum _LineKind { leaf, open, close, collapsed }

class _Line {
  const _Line({
    required this.kind,
    required this.depth,
    required this.path,
    this.key,
    this.value,
    this.bracket = '',
    this.count = 0,
    this.comma = false,
  });

  final _LineKind kind;
  final int depth;
  final String path;

  /// Map key, or null for list items and the root.
  final String? key;

  /// Leaf value (string, num, bool, null) or an empty container.
  final Object? value;
  final String bracket;
  final int count;
  final bool comma;
}

/// A collapsible, syntax-coloured JSON tree, similar to the response viewer
/// in DevTools' Network tab.
class JsonTreeView extends StatefulWidget {
  const JsonTreeView({
    super.key,
    required this.data,
    this.expansion = JsonExpansion.auto,
    this.autoExpandDepth = 3,
    this.shrinkWrap = false,
  });

  final Object? data;
  final JsonExpansion expansion;
  final int autoExpandDepth;

  /// Lay out every line instead of a lazy list (for use inside another list).
  final bool shrinkWrap;

  @override
  State<JsonTreeView> createState() => _JsonTreeViewState();
}

class _JsonTreeViewState extends State<JsonTreeView> {
  late final Set<String> _collapsed = _initialCollapsed();

  Set<String> _initialCollapsed() {
    if (widget.expansion == JsonExpansion.expandAll) return <String>{};
    final result = <String>{};
    final minDepth = widget.expansion == JsonExpansion.collapseAll
        ? 1
        : widget.autoExpandDepth;
    void walk(Object? v, int depth, String path) {
      if (v is Map && v.isNotEmpty) {
        if (depth >= minDepth) result.add(path);
        v.forEach(
            (k, child) => walk(child, depth + 1, '$path/${jsonEncode(k)}'));
      } else if (v is List && v.isNotEmpty) {
        if (depth >= minDepth) result.add(path);
        for (var i = 0; i < v.length; i++) {
          walk(v[i], depth + 1, '$path[$i]');
        }
      }
    }

    walk(widget.data, 0, r'$');
    return result;
  }

  void _toggle(String path) {
    setState(() {
      if (!_collapsed.remove(path)) _collapsed.add(path);
    });
  }

  List<_Line> _lines() {
    final out = <_Line>[];
    void build(Object? v, int depth, String path, String? key, bool comma) {
      final isMap = v is Map;
      final count = v is Map ? v.length : (v is List ? v.length : 0);
      if (count > 0) {
        final open = isMap ? '{' : '[';
        final close = isMap ? '}' : ']';
        if (_collapsed.contains(path)) {
          out.add(_Line(
            kind: _LineKind.collapsed,
            depth: depth,
            path: path,
            key: key,
            bracket: open,
            count: count,
            comma: comma,
          ));
          return;
        }
        out.add(_Line(
          kind: _LineKind.open,
          depth: depth,
          path: path,
          key: key,
          bracket: open,
          count: count,
        ));
        if (v is Map) {
          var i = 0;
          v.forEach((k, child) {
            build(
                child, depth + 1, '$path/${jsonEncode(k)}', '$k', ++i < count);
          });
        } else if (v is List) {
          for (var i = 0; i < v.length; i++) {
            build(v[i], depth + 1, '$path[$i]', null, i < count - 1);
          }
        }
        out.add(_Line(
          kind: _LineKind.close,
          depth: depth,
          path: path,
          bracket: close,
          comma: comma,
        ));
      } else {
        out.add(_Line(
          kind: _LineKind.leaf,
          depth: depth,
          path: path,
          key: key,
          value: v,
          comma: comma,
        ));
      }
    }

    build(widget.data, 0, r'$', null, false);
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = _JsonColors.of(theme);
    final style = theme.fixedFontStyle;
    final lines = _lines();

    Widget lineWidget(_Line line) => _JsonLineRow(
        line: line, colors: colors, style: style, onToggle: _toggle);

    if (widget.shrinkWrap) {
      return SelectionArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [for (final l in lines) lineWidget(l)],
        ),
      );
    }
    return SelectionArea(
      child: ListView.builder(
        padding: const EdgeInsets.all(denseSpacing),
        itemCount: lines.length,
        itemBuilder: (context, i) => lineWidget(lines[i]),
      ),
    );
  }
}

class _JsonColors {
  const _JsonColors({
    required this.key,
    required this.string,
    required this.number,
    required this.literal,
    required this.punctuation,
    required this.subtle,
  });

  /// VS Code-like palette that reads well in both DevTools themes.
  factory _JsonColors.of(ThemeData theme) {
    final dark = theme.isDarkTheme;
    return _JsonColors(
      key: dark ? const Color(0xFF9CDCFE) : const Color(0xFF0451A5),
      string: dark ? const Color(0xFFCE9178) : const Color(0xFFA31515),
      number: dark ? const Color(0xFFB5CEA8) : const Color(0xFF098658),
      literal: dark ? const Color(0xFF569CD6) : const Color(0xFF0000FF),
      punctuation: theme.colorScheme.onSurface,
      subtle: theme.colorScheme.subtleTextColor,
    );
  }

  final Color key;
  final Color string;
  final Color number;
  final Color literal;
  final Color punctuation;
  final Color subtle;
}

class _JsonLineRow extends StatelessWidget {
  const _JsonLineRow({
    required this.line,
    required this.colors,
    required this.style,
    required this.onToggle,
  });

  static const _indent = 16.0;
  static const _toggleWidth = 16.0;

  final _Line line;
  final _JsonColors colors;
  final TextStyle style;
  final void Function(String path) onToggle;

  @override
  Widget build(BuildContext context) {
    final toggleable =
        line.kind == _LineKind.open || line.kind == _LineKind.collapsed;
    final spans = <InlineSpan>[
      if (line.key != null) ...[
        TextSpan(
            text: jsonEncode(line.key), style: TextStyle(color: colors.key)),
        TextSpan(text: ': ', style: TextStyle(color: colors.punctuation)),
      ],
      ..._valueSpans(),
      if (line.comma)
        TextSpan(text: ',', style: TextStyle(color: colors.punctuation)),
    ];

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: line.depth * _indent),
        SizedBox(
          width: _toggleWidth,
          child: toggleable
              ? GestureDetector(
                  onTap: () => onToggle(line.path),
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: Icon(
                      line.kind == _LineKind.open
                          ? Icons.arrow_drop_down
                          : Icons.arrow_right,
                      size: _toggleWidth,
                    ),
                  ),
                )
              : null,
        ),
        Flexible(child: Text.rich(TextSpan(children: spans), style: style)),
      ],
    );
  }

  List<InlineSpan> _valueSpans() {
    final punct = TextStyle(color: colors.punctuation);
    switch (line.kind) {
      case _LineKind.open:
        return [TextSpan(text: line.bracket, style: punct)];
      case _LineKind.close:
        return [TextSpan(text: line.bracket, style: punct)];
      case _LineKind.collapsed:
        final close = line.bracket == '{' ? '}' : ']';
        final unit = line.bracket == '{'
            ? (line.count == 1 ? 'key' : 'keys')
            : (line.count == 1 ? 'item' : 'items');
        return [
          TextSpan(text: '${line.bracket} … $close', style: punct),
          TextSpan(
            text: '  ${line.count} $unit',
            style: TextStyle(color: colors.subtle, fontStyle: FontStyle.italic),
          ),
        ];
      case _LineKind.leaf:
        final v = line.value;
        final Color color;
        if (v is String) {
          color = colors.string;
        } else if (v is num) {
          color = colors.number;
        } else if (v is Map || v is List) {
          color = colors.punctuation; // empty {} or []
        } else {
          color = colors.literal; // bool, null
        }
        return [TextSpan(text: jsonEncode(v), style: TextStyle(color: color))];
    }
  }
}
