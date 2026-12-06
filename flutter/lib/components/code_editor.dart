import 'dart:async';
import 'dart:math' as math;

import '../widgets.dart';

import '../ui/json/engine/json_formatter.dart';
import '../ui/json/engine/json_tree.dart';
import '../ui/json/engine/schema_completion.dart';
import '../ui/json/engine/schema_validator.dart';

/// A JSON text field with a gutter for logical lines, including wrapped lines, engine-driven token
/// colors, wavy underlines for [JsonIssue]s and, with a [SchemaCompletion], the suggestion panel.
class CodeEditor extends StatefulWidget {
  const CodeEditor({
    super.key,
    required this.controller,
    required this.undoController,
    this.readOnly = false,
    this.completion,
    this.issues = const [],
  });
  final JsonCodeController controller;
  final UndoHistoryController undoController;
  final bool readOnly;

  /// Non-null turns the suggestion panel on; the completer answers per caret context.
  final SchemaCompletion? completion;
  final List<JsonIssue> issues;

  @override
  State<CodeEditor> createState() => _CodeEditorState();
}

/// A [TextEditingController] whose [buildTextSpan] paints the engine's tokens: keys, strings,
/// numbers, literals and comments, plus a wavy underline per issue span.
class JsonCodeController extends TextEditingController {
  JsonCodeController({super.text});

  /// Set by the page when the validator (or the parser) ran; cleared on the next change.
  List<JsonIssue> issues = [];

  /// The parse result for [_parsedText]. [buildTextSpan] runs on every rebuild —
  /// each keystroke and each caret move — so re-parsing a large document on the
  /// paint path made typing jank. The parse depends only on the text.
  String? _parsedText;
  JsonParseResult? _parsed;

  JsonParseResult _treeOf(String text) {
    final parsed = _parsed;
    if (parsed != null && _parsedText == text) return parsed;
    final next = JsonTree.parse(text);
    _parsedText = text;
    _parsed = next;
    return next;
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final text = this.text;
    if (text.length > 400000 ||
        value.composing.isValid && !value.composing.isCollapsed) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }
    final colors = Theme.of(context).colorScheme;
    final parsed = _treeOf(text);
    final spans = <TextSpan>[];
    var cursor = 0;

    // The issue painting [offset]: the span covering it, or a zero-length issue
    // (missing comma, unexpected end) starting there, so the caret's target is
    // visible in the text and not only in the issues strip.
    JsonIssue? issueAt(int offset) {
      for (final issue in issues) {
        final span = issue.span;
        if (span.length == 0
            ? span.offset == offset
            : offset >= span.offset && offset < span.end) {
          return issue;
        }
      }
      return null;
    }

    // The first issue start in (from, end), so a gap between tokens is split
    // where an issue begins instead of being painted plain as a whole.
    int nextIssueStart(int from, int end) {
      var next = end;
      for (final issue in issues) {
        final start = issue.span.offset;
        if (start > from && start < next) next = start;
      }
      return next;
    }

    TextStyle issueDecoration(JsonIssue issue) => TextStyle(
      decoration: TextDecoration.underline,
      decorationStyle: TextDecorationStyle.wavy,
      decorationColor: issue.severity == Severity.error
          ? colors.error
          : colors.warning,
      decorationThickness: 2,
    );

    void paint(
      int start,
      int end,
      Color? color,
      bool italic,
      JsonIssue? issue,
    ) {
      if (end <= start) return;
      spans.add(
        TextSpan(
          text: text.substring(start, end),
          style: TextStyle(
            color: color,
            fontStyle: italic ? FontStyle.italic : null,
          ).merge(issue == null ? null : issueDecoration(issue)),
        ),
      );
    }

    void emit(int start, int end, Color? color, {bool italic = false}) {
      if (end <= start) return;
      // Text between tokens is not always plain: an issue can start in
      // whitespace (a missing comma, an unexpected end), so a gap is split at
      // its boundaries and underlined like a token.
      while (cursor < start) {
        final issue = issueAt(cursor);
        final next = issue == null
            ? math.min(start, nextIssueStart(cursor, start))
            : math.min(
                start,
                issue.span.length == 0 ? cursor + 1 : issue.span.end,
              );
        paint(cursor, next, null, false, issue);
        cursor = next;
      }
      var at = start;
      while (at < end) {
        final issue = issueAt(at);
        final next = issue == null
            ? math.min(end, nextIssueStart(at, end))
            : math.min(end, issue.span.length == 0 ? at + 1 : issue.span.end);
        paint(at, next, color, italic, issue);
        at = next;
      }
      cursor = end;
    }

    if (parsed.root != null) {
      _paint(text, parsed.root!, colors, emit);
    } else {
      // The parse error underlines its own span; the rest stays plain.
      final span = parsed.errorSpan;
      if (span.length > 0) {
        emit(span.offset, math.min(span.end, text.length), null);
      }
    }
    if (cursor < text.length) spans.add(TextSpan(text: text.substring(cursor)));
    return TextSpan(style: style, children: spans);
  }

  void _paint(
    String text,
    JsonValue value,
    ColorScheme colors,
    void Function(int, int, Color?, {bool italic}) emit,
  ) {
    void walk(JsonValue node) {
      switch (node.type) {
        case JsonType.object_ || JsonType.array:
          if (node.type == JsonType.object_) {
            for (var i = 0; i < node.keys.length; i++) {
              final key = node.keySpans[i];
              emit(key.offset, key.end, colors.primary);
              walk(node.members[i]);
            }
          } else {
            for (final element in node.elements) {
              walk(element);
            }
          }
        case JsonType.string:
          emit(node.span.offset, node.span.end, colors.tertiary);
        case JsonType.number:
          emit(node.span.offset, node.span.end, colors.secondary);
        case JsonType.bool_ || JsonType.null_:
          emit(node.span.offset, node.span.end, colors.secondary, italic: true);
      }
    }

    walk(value);
  }
}

class _CodeEditorState extends State<CodeEditor> {
  final _scroll = ScrollController();
  String? _content;
  int _lineCount = 1;
  Object? _layoutKey;
  List<({int number, double top})> _lines = [];
  List<Suggestion> _suggestions = [];
  Timer? _suggestDebounce;
  int _suggestCaret = -1;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
    _changed();
  }

  void _changed() {
    final controller = widget.controller;
    final text = controller.text;
    final caret = controller.selection.baseOffset;
    final textChanged = _content != text;
    if (!textChanged && caret == _suggestCaret) return;
    if (textChanged) {
      setState(() {
        _content = text;
        _lineCount = '\n'.allMatches(text).length + 1;
      });
    }
    // A selection-only notification still invalidates the panel: the suggestions
    // were computed for `_suggestCaret`, and `_apply` may only use them there.
    if (textChanged || _suggestions.isNotEmpty) _scheduleSuggestions();
  }

  @override
  void didUpdateWidget(CodeEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
      _changed();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    _suggestDebounce?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _scheduleSuggestions() {
    final completion = widget.completion;
    if (completion == null) return;
    _suggestDebounce?.cancel();
    _suggestDebounce = Timer(const Duration(milliseconds: 150), () {
      if (!mounted) return;
      final text = widget.controller.text;
      final selection = widget.controller.selection;
      final caret = selection.baseOffset;
      if (!selection.isCollapsed || caret < 0 || caret > text.length) {
        _suggestCaret = -1;
        if (_suggestions.isEmpty) return;
        setState(() {
          _suggestions = const [];
        });
        return;
      }
      // Remember the caret these suggestions belong to even when the result is
      // empty: it is what `_apply` checks before touching the text.
      _suggestCaret = caret;
      final suggestions = completion.suggest(text, caret);
      if (suggestions.isEmpty && _suggestions.isEmpty) return;
      setState(() {
        _suggestions = suggestions;
      });
    });
  }

  void _apply(Suggestion suggestion) {
    final controller = widget.controller;
    final caret = controller.selection.baseOffset;
    // `before`/`after` describe the caret the suggestion was computed for. A
    // caret that moved since then must not reuse them: drop the panel and
    // recompute instead of rewriting an unrelated range.
    if (caret < 0 || caret != _suggestCaret) {
      if (_suggestions.isNotEmpty) {
        setState(() => _suggestions = const []);
      }
      _scheduleSuggestions();
      return;
    }
    final start = math.max(0, caret - suggestion.before);
    final end = math.min(controller.text.length, caret + suggestion.after);
    final replaced = controller.text.replaceRange(
      start,
      end,
      suggestion.insert,
    );
    final selectionStart = start + suggestion.selectStart;
    final selectionEnd = start + suggestion.selectEnd;
    controller.issues = const [];
    controller.value = TextEditingValue(
      text: replaced,
      selection: TextSelection(
        baseOffset: selectionStart.clamp(0, replaced.length),
        extentOffset: selectionEnd.clamp(0, replaced.length),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = TextStyle(
      inherit: false,
      fontFamily: 'JetBrainsMono',
      fontSize: 13,
      fontWeight: FontWeight.normal,
      textBaseline: TextBaseline.alphabetic,
      height: 1.6,
      color: scheme.onSurface,
    );
    final strut = StrutStyle.fromTextStyle(style, forceStrutHeight: true);
    final scaler = MediaQuery.textScalerOf(context);
    final locale = Localizations.maybeLocaleOf(context);
    final number = TextPainter(
      text: TextSpan(text: '$_lineCount', style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      strutStyle: strut,
      locale: locale,
    )..layout();
    final gutterWidth = number.width + 24;
    final numberBaseline = number.computeLineMetrics().single.baseline;
    number.dispose();
    return LayoutBuilder(
      builder: (context, constraints) {
        // RenderEditable in the pinned Flutter version reserves cursorWidth + 1
        // pixels after its text. Keep the same wrapping width as the text field.
        final textWidth = math.max(
          0.0,
          constraints.maxWidth - gutterWidth - 12 - 16 - 3,
        );
        final layoutKey = (_content, textWidth, style, scaler, locale);
        if (_layoutKey != layoutKey) {
          final text = TextPainter(
            text: TextSpan(text: _content, style: style),
            textDirection: TextDirection.ltr,
            textScaler: scaler,
            strutStyle: strut,
            locale: locale,
          )..layout(minWidth: textWidth, maxWidth: textWidth);
          var logicalLine = 1;
          var start = true;
          _lines = [];
          for (final line in text.computeLineMetrics()) {
            if (start) {
              _lines.add((
                number: logicalLine,
                top: line.baseline - numberBaseline,
              ));
            }
            start = line.hardBreak;
            if (start) logicalLine++;
          }
          text.dispose();
          _layoutKey = layoutKey;
        }
        return Column(
          children: [
            Expanded(
              child: Row(
                textDirection: TextDirection.ltr,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ExcludeSemantics(
                    child: SizedBox(
                      width: gutterWidth,
                      child: ColoredBox(
                        color: scheme.surfaceContainerLow,
                        child: ClipRect(
                          child: ListenableBuilder(
                            listenable: _scroll,
                            builder: (context, _) {
                              final offset = _scroll.hasClients
                                  ? _scroll.offset
                                  : 0.0;
                              // Only materialize visible numbers; scrolling does not lay out the document again.
                              var low = 0, high = _lines.length;
                              while (low < high) {
                                final middle = (low + high) ~/ 2;
                                if (_lines[middle].top < offset - 16) {
                                  low = middle + 1;
                                } else {
                                  high = middle;
                                }
                              }
                              final first = math.max(0, low - 1);
                              return Stack(
                                fit: StackFit.expand,
                                children: [
                                  for (
                                    var index = first;
                                    index < _lines.length &&
                                        _lines[index].top <
                                            offset + constraints.maxHeight;
                                    index++
                                  )
                                    Positioned(
                                      top: 16 + _lines[index].top - offset,
                                      left: 0,
                                      right: 12,
                                      child: Text(
                                        '${_lines[index].number}',
                                        key: ValueKey(
                                          'code-line-${_lines[index].number}',
                                        ),
                                        textAlign: TextAlign.right,
                                        textDirection: TextDirection.ltr,
                                        style: style.copyWith(
                                          color: scheme.onSurfaceVariant,
                                        ),
                                        strutStyle: strut,
                                      ),
                                    ),
                                ],
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: NotificationListener<ScrollMetricsNotification>(
                      onNotification: (_) {
                        // A shorter document can clamp the offset during layout without a scroll event.
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted) setState(() {});
                        });
                        return false;
                      },
                      child: TextField(
                        controller: widget.controller,
                        undoController: widget.undoController,
                        scrollController: _scroll,
                        expands: true,
                        maxLines: null,
                        minLines: null,
                        readOnly: widget.readOnly,
                        autocorrect: false,
                        smartDashesType: SmartDashesType.disabled,
                        smartQuotesType: SmartQuotesType.disabled,
                        keyboardType: TextInputType.multiline,
                        textDirection: TextDirection.ltr,
                        textAlignVertical: TextAlignVertical.top,
                        style: style,
                        strutStyle: strut,
                        cursorWidth: 2,
                        decoration: const InputDecoration(
                          border: NoInputBorder(),
                          isDense: true,
                          contentPadding: EdgeInsets.fromLTRB(12, 16, 16, 16),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (_suggestions.isNotEmpty)
              _SuggestionPanel(
                suggestions: _suggestions,
                onApply: _apply,
                onDismiss: () => setState(() => _suggestions = const []),
              ),
          ],
        );
      },
    );
  }
}

/// The completion panel, docked under the field: label, detail, and the insert preview.
class _SuggestionPanel extends StatelessWidget {
  const _SuggestionPanel({
    required this.suggestions,
    required this.onApply,
    required this.onDismiss,
  });
  final List<Suggestion> suggestions;
  final ValueChanged<Suggestion> onApply;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Surface(
      color: colors.surfaceContainerHigh,
      elevation: 4,
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 220),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Padding(
                    padding: const EdgeInsets.only(left: 16),
                    child: Text(
                      '${suggestions.length}',
                      style: context.listCaptionStyle,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const GlyphIcon(AppGlyphs.close),
                    tooltip: context.tr('Dismiss'),
                    onPressed: onDismiss,
                  ),
                ],
              ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: math.min(suggestions.length, 10),
                  itemBuilder: (context, index) {
                    final suggestion = suggestions[index];
                    return ListItem(
                      title: Text(
                        suggestion.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: suggestion.detail.isEmpty
                          ? null
                          : Text(
                              suggestion.detail,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: context.listCaptionStyle,
                            ),
                      onTap: () => onApply(suggestion),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The issues strip the pages render above or below the editor: line, column, message; a tap moves
/// the caret to the span so the underline is on screen.
class JsonIssuesStrip extends StatelessWidget {
  const JsonIssuesStrip({
    super.key,
    required this.issues,
    required this.text,
    required this.controller,
  });
  final List<JsonIssue> issues;
  final String text;
  final TextEditingController controller;

  @override
  Widget build(BuildContext context) {
    if (issues.isEmpty) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 120),
      child: Surface(
        color: colors.surfaceContainerLow,
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final issue in issues.take(20))
              ListItem(
                title: Text(
                  issue.message,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(() {
                  final at = JsonTree.lineColumn(text, issue.span.offset);
                  return '${at[0]}:${at[1]}';
                }(), style: context.listCaptionStyle),
                trailing: GlyphIcon(
                  issue.severity == Severity.error
                      ? AppGlyphs.warning
                      : AppGlyphs.info,
                  size: 16,
                  color: issue.severity == Severity.error
                      ? colors.error
                      : colors.warning,
                ),
                onTap: () {
                  final offset = issue.span.offset.clamp(0, text.length);
                  controller.value = TextEditingValue(
                    text: text,
                    selection: TextSelection.collapsed(offset: offset),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}

/// Formats [text] with the engine's pretty printer; null when the text does not parse.
String? formatJson(String text) => JsonFormatter.format(text);
