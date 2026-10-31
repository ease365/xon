import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

// Keep the native table node in the document so inline markup and reference
// links are resolved by the original Markdown parser, including in nested blocks.
class AnswerTableSyntax extends md.TableSyntax {
  const AnswerTableSyntax();

  @override
  bool canParse(md.BlockParser parser) =>
      !const md.FencedCodeBlockSyntax().canParse(parser) &&
      !const md.CodeBlockSyntax().canParse(parser) &&
      super.canParse(parser);

  @override
  md.Node? parse(md.BlockParser parser) {
    final start = parser.lines.indexOf(parser.current);
    final table = super.parse(parser);
    if (table is! md.Element) return table;
    final end = parser.isDone
        ? parser.lines.length
        : parser.lines.indexOf(parser.current);
    final source = parser.lines
        .sublist(start, end)
        .map((line) => line.content)
        .join('\n');
    return _TableNode(table, source);
  }
}

class _TableNode extends md.Element {
  final md.Element table;
  final String source;
  _TableNode(this.table, this.source) : super('xon-table', [table]);
}

typedef TableCopy = Future<void> Function(BuildContext context, String source);

class AnswerTableBuilder extends MarkdownElementBuilder {
  final String storageId;
  final MarkdownStyleSheet style;
  final TableCopy onCopy;
  var _index = 0;
  AnswerTableBuilder(this.storageId, this.style, this.onCopy);

  @override
  bool isBlockElement() => true;

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    if (element is! _TableNode) return null;
    final id = '$storageId:${_index++}';
    return _TableCard(
      key: ValueKey('answer-table:$id'),
      node: element,
      style: style,
      storageId: id,
      onCopy: onCopy,
    );
  }
}

class _TableCard extends StatelessWidget {
  final _TableNode node;
  final MarkdownStyleSheet style;
  final String storageId;
  final TableCopy onCopy;
  const _TableCard({
    super.key,
    required this.node,
    required this.style,
    required this.storageId,
    required this.onCopy,
  });

  @override
  Widget build(BuildContext context) => Container(
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      border: Border.all(color: const Color(0xffdcdcdf)),
      borderRadius: BorderRadius.circular(12),
      color: Colors.white,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.only(left: 14, right: 2),
          decoration: const BoxDecoration(
            color: Color(0xffeeeef0),
            border: Border(bottom: BorderSide(color: Color(0xffdcdcdf))),
          ),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  '表格',
                  style: TextStyle(fontSize: 12, color: Color(0xff686870)),
                ),
              ),
              IconButton(
                tooltip: '复制表格',
                onPressed: () => onCopy(context, node.source),
                icon: const Icon(
                  Icons.copy_outlined,
                  size: 17,
                  color: Color(0xff77777d),
                ),
              ),
              IconButton(
                tooltip: '放大表格',
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (context) => Scaffold(
                      appBar: AppBar(
                        title: const Text('表格'),
                        actions: [
                          IconButton(
                            tooltip: '复制表格',
                            onPressed: () => onCopy(context, node.source),
                            icon: const Icon(Icons.copy_outlined, size: 20),
                          ),
                        ],
                      ),
                      body: SafeArea(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(16),
                          child: _TableContent(
                            node: node.table,
                            style: style,
                            storageId: '$storageId:expanded',
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                icon: const Icon(
                  Icons.open_in_full_rounded,
                  size: 16,
                  color: Color(0xff77777d),
                ),
              ),
            ],
          ),
        ),
        _TableContent(node: node.table, style: style, storageId: storageId),
      ],
    ),
  );
}

class _TableContent extends StatefulWidget {
  final md.Element node;
  final MarkdownStyleSheet style;
  final String storageId;
  const _TableContent({
    required this.node,
    required this.style,
    required this.storageId,
  });
  @override
  State<_TableContent> createState() => _TableContentState();
}

class _TableContentState extends State<_TableContent>
    implements MarkdownBuilderDelegate {
  final _scroll = ScrollController();
  final _links = <TapGestureRecognizer>[];

  @override
  GestureRecognizer createLink(String text, String? href, String title) {
    final link = TapGestureRecognizer();
    _links.add(link);
    return link;
  }

  @override
  TextSpan formatText(MarkdownStyleSheet styleSheet, String code) =>
      TextSpan(text: code, style: styleSheet.code);

  void _disposeLinks() {
    for (final link in _links) {
      link.dispose();
    }
    _links.clear();
  }

  @override
  void dispose() {
    _disposeLinks();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _disposeLinks();
    final style = MarkdownStyleSheet.fromTheme(Theme.of(context))
        .merge(widget.style)
        .copyWith(
          // A bounded equal-column table lets this widget own the scrolling and
          // selection. The package otherwise inserts an unkeyed horizontal scroller.
          tableColumnWidth: const FlexColumnWidth(),
          tablePadding: EdgeInsets.zero,
          tableBorder: const TableBorder(
            horizontalInside: BorderSide(color: Color(0xffdddddf)),
            verticalInside: BorderSide(color: Color(0xffdddddf)),
          ),
        );
    final cells = MarkdownBuilder(
      delegate: this,
      selectable: false,
      styleSheet: style,
      imageDirectory: null,
      imageBuilder: null,
      checkboxBuilder: null,
      bulletBuilder: null,
      builders: const {},
      paddingBuilders: const {},
      listItemCrossAxisAlignment: MarkdownListItemCrossAxisAlignment.baseline,
    ).build([widget.node]);
    final columns =
        ((widget.node.children!.first as md.Element).children!.first
                as md.Element)
            .children!
            .length;
    final columnWidth = MediaQuery.textScalerOf(context)
        .scale(160)
        .clamp(160.0, 240.0);
    return LayoutBuilder(
      builder: (context, constraints) => SelectionArea(
        key: PageStorageKey('answer-table-selection:${widget.storageId}'),
        child: Scrollbar(
          controller: _scroll,
          thumbVisibility: true,
          child: SingleChildScrollView(
            key: PageStorageKey('answer-table-scroll:${widget.storageId}'),
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.only(bottom: 8),
            child: SizedBox(
              width: math.max(constraints.maxWidth, columns * columnWidth),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: cells,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
