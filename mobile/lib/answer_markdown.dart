import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

import 'answer_table.dart';

const _ink = Color(0xff242428),
    _muted = Color(0xff77777d),
    _soft = Color(0xfff3f3f4);

Future<void> copyAnswerText(
  BuildContext context,
  String text,
  String label,
) async {
  var message = '$label已复制';
  try {
    await Clipboard.setData(ClipboardData(text: text));
  } catch (_) {
    message = '复制失败，请重试';
  }
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
}

class AnswerMarkdown extends StatelessWidget {
  final String data, storageId;
  const AnswerMarkdown({
    super.key,
    required this.data,
    required this.storageId,
  });

  @override
  Widget build(BuildContext context) {
    final style = _style(context);
    return MarkdownBody(
      data: data,
      selectable: true,
      fitContent: false,
      blockSyntaxes: const [AnswerTableSyntax()],
      builders: {
        'pre': AnswerCodeBuilder(storageId),
        'xon-table': AnswerTableBuilder(
          storageId,
          style,
          (context, source) => copyAnswerText(context, source, '表格'),
        ),
      },
      styleSheet: style,
    );
  }

  MarkdownStyleSheet _style(BuildContext context) => MarkdownStyleSheet(
    p: const TextStyle(fontSize: 15, height: 1.65, color: _ink),
    h1: const TextStyle(
      fontSize: 22,
      height: 1.35,
      fontWeight: FontWeight.w600,
      color: _ink,
    ),
    h2: const TextStyle(
      fontSize: 20,
      height: 1.4,
      fontWeight: FontWeight.w600,
      color: _ink,
    ),
    h3: const TextStyle(
      fontSize: 17,
      height: 1.45,
      fontWeight: FontWeight.w600,
      color: _ink,
    ),
    h4: const TextStyle(
      fontSize: 16,
      height: 1.5,
      fontWeight: FontWeight.w600,
      color: _ink,
    ),
    h5: const TextStyle(
      fontSize: 15,
      height: 1.5,
      fontWeight: FontWeight.w600,
      color: _ink,
    ),
    h6: const TextStyle(
      fontSize: 15,
      height: 1.5,
      fontWeight: FontWeight.w600,
      color: _muted,
    ),
    h1Padding: const EdgeInsets.only(top: 8, bottom: 4),
    h2Padding: const EdgeInsets.only(top: 8, bottom: 4),
    h3Padding: const EdgeInsets.only(top: 6, bottom: 2),
    blockSpacing: 14,
    listIndent: 22,
    listBullet: const TextStyle(fontSize: 15, height: 1.65, color: _ink),
    code: const TextStyle(
      fontFamily: 'monospace',
      fontSize: 13,
      backgroundColor: _soft,
      color: _ink,
    ),
    codeblockDecoration: BoxDecoration(
      color: _soft,
      borderRadius: BorderRadius.circular(12),
    ),
    codeblockPadding: EdgeInsets.zero,
    blockquote: const TextStyle(fontSize: 14, height: 1.6, color: _muted),
    blockquotePadding: const EdgeInsets.only(left: 12, top: 3, bottom: 3),
    blockquoteDecoration: const BoxDecoration(
      border: Border(left: BorderSide(color: Color(0xffd9d9de), width: 3)),
    ),
    horizontalRuleDecoration: const BoxDecoration(
      border: Border(top: BorderSide(color: Color(0xffe8e8eb))),
    ),
    tableHead: const TextStyle(
      fontSize: 14,
      height: 1.5,
      fontWeight: FontWeight.w600,
      color: _ink,
    ),
    tableBody: const TextStyle(fontSize: 14, height: 1.6, color: _ink),
    tableHeadAlign: TextAlign.left,
    tableColumnWidth: FixedColumnWidth(
      MediaQuery.textScalerOf(context).scale(160).clamp(160.0, 220.0),
    ),
    tableScrollbarThumbVisibility: true,
    tablePadding: const EdgeInsets.only(bottom: 10),
    tableCellsPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
    tableHeadCellsDecoration: const BoxDecoration(color: Color(0xfff7f7f8)),
    tableCellsDecoration: const BoxDecoration(color: Colors.white),
    tableBorder: TableBorder.all(
      color: const Color(0xffe3e3e7),
      borderRadius: BorderRadius.circular(10),
    ),
    tableVerticalAlignment: TableCellVerticalAlignment.top,
  );
}

class AnswerCodeBuilder extends MarkdownElementBuilder {
  final String storageId;
  var _index = 0;
  AnswerCodeBuilder(this.storageId);
  @override
  bool isBlockElement() => true;
  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final code = element.children
        ?.whereType<md.Element>()
        .where((e) => e.tag == 'code')
        .firstOrNull;
    final language =
        (code?.attributes['class'] ?? '')
            .split(' ')
            .where((c) => c.startsWith('language-'))
            .firstOrNull
            ?.substring(9) ??
        '';
    final id = '$storageId:${_index++}';
    return AnswerCodeBlock(
      key: ValueKey('answer-code:$id'),
      code: code?.textContent ?? element.textContent,
      language: language,
      storageId: id,
    );
  }
}

class AnswerCodeBlock extends StatefulWidget {
  final String code, language, storageId;
  const AnswerCodeBlock({
    super.key,
    required this.code,
    required this.language,
    required this.storageId,
  });
  @override
  State<AnswerCodeBlock> createState() => _AnswerCodeBlockState();
}

class _AnswerCodeBlockState extends State<AnswerCodeBlock> {
  final _scroll = ScrollController();
  bool _wrap = false, _restored = false;
  String get _wrapId => 'answer-code-wrap:${widget.storageId}';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_restored) {
      _wrap =
          PageStorage.maybeOf(context)
              ?.readState(context, identifier: _wrapId) ==
          true;
      _restored = true;
    }
  }

  void toggleWrap() {
    setState(() => _wrap = !_wrap);
    PageStorage.maybeOf(context)
        ?.writeState(context, _wrap, identifier: _wrapId);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.only(left: 14, right: 4),
        child: Row(
          children: [
            Expanded(
              child: Text(
                widget.language.isEmpty ? '代码' : widget.language,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11, color: _muted),
              ),
            ),
            IconButton(
              tooltip: _wrap ? '关闭自动换行' : '开启自动换行',
              isSelected: _wrap,
              onPressed: toggleWrap,
              icon: const Icon(
                Icons.wrap_text_rounded,
                size: 18,
                color: _muted,
              ),
              selectedIcon: const Icon(
                Icons.wrap_text_rounded,
                size: 18,
                color: _ink,
              ),
            ),
            IconButton(
              tooltip: '复制代码',
              onPressed: () => copyAnswerText(context, widget.code, '代码'),
              icon: const Icon(Icons.copy_outlined, size: 16, color: _muted),
            ),
          ],
        ),
      ),
      const Divider(height: 1, color: Color(0xffe5e5e8)),
      // Keep selection outside the scroller so normal horizontal drags scroll;
      // a selection region inside it can win the same gesture on Android.
      SelectionArea(
        key: PageStorageKey('answer-code-text:${widget.storageId}'),
        child: _wrap
            ? Padding(padding: const EdgeInsets.all(14), child: codeText(true))
            : Scrollbar(
                controller: _scroll,
                thumbVisibility: true,
                child: SingleChildScrollView(
                  key: PageStorageKey('answer-code-scroll:${widget.storageId}'),
                  controller: _scroll,
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.all(14),
                  child: codeText(false),
                ),
              ),
      ),
    ],
  );

  Widget codeText(bool wrap) => Text(
    widget.code,
    softWrap: wrap,
    style: const TextStyle(
      fontFamily: 'monospace',
      fontSize: 13,
      height: 1.55,
      color: _ink,
    ),
  );
}
