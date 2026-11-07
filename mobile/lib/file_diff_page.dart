import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'core/errors/api_failure.dart';

class FileDiffPage extends StatefulWidget {
  final String path;
  final Future<String> Function() load;

  const FileDiffPage({super.key, required this.path, required this.load});

  @override
  State<FileDiffPage> createState() => _FileDiffPageState();
}

class _FileDiffPageState extends State<FileDiffPage> {
  final _horizontal = ScrollController();
  late var _request = _load();

  Future<List<_DiffLine>> _load() async => _diffLines(await widget.load());

  @override
  void dispose() {
    _horizontal.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.path, maxLines: 1, overflow: TextOverflow.ellipsis),
    ),
    body: SafeArea(
      child: FutureBuilder(
        future: _request,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(
              child: CircularProgressIndicator(semanticsLabel: '正在加载文件差异'),
            );
          }
          if (snapshot.hasError) {
            final error = snapshot.error;
            final (message, retry) = switch (error is ApiFailure
                ? error.code
                : null) {
              'file_diff_expired' => ('差异正文已过期', false),
              'file_diff_unavailable' => ('此文件的差异正文不可用', false),
              'file_diff_offline' => ('连接电脑后可查看文件差异', true),
              _ => ('暂时无法加载文件差异', true),
            };
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(message),
                  if (retry)
                    TextButton(
                      onPressed: () {
                        final request = _load();
                        setState(() {
                          _request = request;
                        });
                      },
                      child: const Text('重试'),
                    ),
                ],
              ),
            );
          }
          final lines = snapshot.requireData;
          if (lines.isEmpty) return const Center(child: Text('空文件'));
          return _buildDiff(context, lines);
        },
      ),
    ),
  );

  Widget _buildDiff(BuildContext context, List<_DiffLine> lines) {
    const fontSize = 13.0;
    const style = TextStyle(fontFamily: 'monospace', fontSize: fontSize);
    final scaledSize = MediaQuery.textScalerOf(context).scale(fontSize);
    final gutter = 3.3 * scaledSize;
    final widest = lines.fold(0.0, (width, line) {
      var columns = 2.0;
      for (final rune in line.text.runes) {
        columns += rune < 128 ? .65 : 1.15;
      }
      return math.max(width, columns * scaledSize);
    });
    return LayoutBuilder(
      builder: (context, constraints) => Scrollbar(
        controller: _horizontal,
        thumbVisibility: true,
        child: SingleChildScrollView(
          key: const ValueKey('file-diff-horizontal'),
          controller: _horizontal,
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: math.max(constraints.maxWidth, widest + gutter * 2 + 24),
            height: constraints.maxHeight,
            child: ListView.builder(
              primary: false,
              itemCount: lines.length,
              itemBuilder: (context, index) {
                final line = lines[index];
                final (background, foreground) = switch (line.prefix) {
                  '+' => (const Color(0xffe9f7ef), const Color(0xff126343)),
                  '-' => (const Color(0xffffefed), const Color(0xff9b3027)),
                  '@' => (const Color(0xffedf2f8), const Color(0xff38577a)),
                  _ => (Colors.transparent, const Color(0xff3a4554)),
                };
                return ColoredBox(
                  color: background,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      children: [
                        for (final number in [line.oldLine, line.newLine])
                          SizedBox(
                            width: gutter,
                            child: Text(
                              number?.toString() ?? '',
                              textAlign: TextAlign.right,
                              style: style.copyWith(color: foreground),
                            ),
                          ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            '${line.prefix == '@' ? '' : line.prefix}${line.text}',
                            softWrap: false,
                            maxLines: 1,
                            style: style.copyWith(color: foreground),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

typedef _DiffLine = ({String prefix, String text, int? oldLine, int? newLine});

final _hunkHeader = RegExp(r'^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@');

List<_DiffLine> _diffLines(String patch) {
  final rows = <_DiffLine>[];
  int? oldLine, newLine;
  for (final raw in patch.split('\n')) {
    if (raw.isEmpty) continue;
    final line = raw.endsWith('\r') ? raw.substring(0, raw.length - 1) : raw;
    final hunk = _hunkHeader.firstMatch(line);
    if (hunk != null) {
      oldLine = int.parse(hunk[1]!);
      newLine = int.parse(hunk[2]!);
      rows.add((prefix: '@', text: line, oldLine: null, newLine: null));
      continue;
    }
    if (oldLine == null || newLine == null || line.isEmpty) continue;
    final prefix = line[0];
    final text = line
        .substring(1)
        .replaceAll('\t', '    ')
        .replaceAll('\r', '␍');
    switch (prefix) {
      case '+':
        rows.add((
          prefix: prefix,
          text: text,
          oldLine: null,
          newLine: newLine++,
        ));
      case '-':
        rows.add((
          prefix: prefix,
          text: text,
          oldLine: oldLine++,
          newLine: null,
        ));
      case ' ':
        rows.add((
          prefix: prefix,
          text: text,
          oldLine: oldLine++,
          newLine: newLine++,
        ));
      case r'\':
        rows.add((prefix: prefix, text: text, oldLine: null, newLine: null));
    }
  }
  return rows;
}
