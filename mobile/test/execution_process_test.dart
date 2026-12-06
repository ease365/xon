import 'package:xon/main.dart';
import 'package:xon/execution_process.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/execution_process.dart';

void main() {
  testWidgets(
    'paired model bodies stay collapsed until opened and show truncation explicitly',
    (tester) async {
      final c = setup();
      addTearDown(c.dispose);
      c.executionLoaded.add('r1');
      c.executionEvents['r1'] = [
        {
          'seq': 1,
          'type': 'model.request',
          'payload': {
            'callId': 'native-attempt',
            'model': 'actual-model',
            'body': 'REQUEST_BODY_ONLY',
            'bodyTruncated': true,
          },
        },
        {
          'seq': 2,
          'type': 'model.response',
          'payload': {
            'callId': 'native-attempt',
            'model': 'actual-model',
            'body': 'RESPONSE_BODY_ONLY',
            'usage': {'output_tokens': 2},
          },
        },
      ];
      await tester.pumpWidget(XonApp(controller: c));
      await open(tester);
      expect(find.text('REQUEST_BODY_ONLY'), findsNothing);
      await tester.tap(find.text('01 · 模型调用'));
      await tester.pumpAndSettle();
      expect(find.text('请求输入 · 内容已截断'), findsOneWidget);
      expect(find.text('REQUEST_BODY_ONLY'), findsOneWidget);
      expect(find.text('RESPONSE_BODY_ONLY'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  test('short list captions gain structure while Markdown, fenced and indented code remain unchanged', () {
    expect(
      reasoningMarkdown('Run:\n- ls files\n- start server'),
      '**Run:**\n- ls files\n- start server',
    );
    expect(reasoningMarkdown('检查：\n\n1. 文件\n2. 服务'), '**检查：**\n\n1. 文件\n2. 服务');
    for (final source in [
      '```text\nRun:\n- raw\n```',
      '~~~\nRun:\n- raw\n~~~',
      '    Run:\n    - raw',
      '## Run:\n- file',
      'Run:\nplain paragraph',
      '- Options:\n  - keep this list',
    ]) {
      expect(reasoningMarkdown(source), source);
    }
  });

  testWidgets(
    'long summaries use a bottom sheet without expanding chat or corrupting scroll restoration',
    (tester) async {
      tester.view.physicalSize = const Size(393, 873);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = setup();
      addTearDown(c.dispose);
      c.reasoning = [
        block(
          'long',
          List.generate(180, (i) => '摘要第 $i 行：逐项核对并检查结果。').join('\n'),
        ),
        for (var i = 0; i < 25; i++)
          block('later-$i', '片段正文 $i。${'补充说明。' * 80}'),
      ];
      c.messages.addAll([
        for (var i = 0; i < 30; i++)
          {
            'id': 'reply-$i',
            'runId': 'later-$i',
            'role': 'assistant',
            'text': '后续回复 $i。${'说明。' * 100}',
          },
      ]);
      await tester.pumpWidget(XonApp(controller: c));
      final chat = tester
          .widget<ListView>(find.byType(ListView).first)
          .controller!;
      // A lazy ListView estimates its total extent as children are measured.
      // Check actual reply geometry and reading offset instead of that estimate.
      final reply = find.byKey(const ValueKey('assistant-turn:c1:a1'));
      final replyHeight = tester.getSize(reply).height;
      for (var cycle = 0; cycle < 3; cycle++) {
        await tester.ensureVisible(find.byType(ExecutionProcessButton).first);
        await tester.pumpAndSettle();
        final readingOffset = chat.offset;
        await open(tester);
        expect(chat.offset, closeTo(readingOffset, .1));
        expect(tester.getSize(reply).height, closeTo(replyHeight, .1));
        final sheet = tester
            .widget<ListView>(
              find.byKey(const PageStorageKey('execution-sheet-scroll:c1:r1')),
            )
            .controller!;
        for (var scroll = 0; scroll < 2; scroll++) {
          sheet.jumpTo(sheet.position.maxScrollExtent);
          await tester.pumpAndSettle();
          sheet.jumpTo(0);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text('01 · 思考文本'), findsOneWidget);
        }
        await tester.tap(find.byTooltip('关闭执行过程'));
        await tester.pumpAndSettle();
        expect(find.byType(ExecutionProcessSheet), findsNothing);
        chat.jumpTo(chat.position.maxScrollExtent);
        await tester.pumpAndSettle();
        chat.jumpTo(0);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'open panel follows streamed and restored blocks without moving its reader or mixing turns',
    (tester) async {
      final c = setup();
      addTearDown(c.dispose);
      c.runs = [
        {'id': 'r1', 'status': 'running'},
      ];
      c.reasoning = [block('b1', '先核对条件。', complete: false)];
      await tester.pumpWidget(XonApp(controller: c));
      expect(find.text('2 个片段'), findsOneWidget);
      await open(tester);
      expect(find.text('先核对条件。'), findsOneWidget);
      final scroll = tester
          .widget<ListView>(
            find.byKey(const PageStorageKey('execution-sheet-scroll:c1:r1')),
          )
          .controller!;
      final offset = scroll.offset;
      // A restored snapshot replaces the objects rather than mutating the old maps.
      c.reasoning = [
        block('b1', '先核对条件。再验证结果。', complete: false),
        block('b2', '下一段摘要。'),
      ];
      c.refresh();
      await tester.pumpAndSettle();
      expect(find.text('先核对条件。再验证结果。'), findsOneWidget);
      expect(scroll.offset, closeTo(offset, .1));
      expect(find.text('02 · 思考文本'), findsOneWidget);
      c.confirmed = false;
      c.refresh();
      await tester.pumpAndSettle();
      expect(find.textContaining('等待同步 · 3 步 · 按发生顺序'), findsOneWidget);
      c.runs = [];
      c.refresh();
      await tester.pumpAndSettle();
      expect(find.textContaining('已接收 · 3 步 · 按发生顺序'), findsOneWidget);
      await c.newConversation();
      await tester.pumpAndSettle();
      expect(find.byType(ExecutionProcessSheet), findsNothing);
    },
  );

  testWidgets(
    'block Markdown boundaries stay separate and summary images never fetch remotely',
    (tester) async {
      final c = setup();
      addTearDown(c.dispose);
      c.reasoning = [
        block('b1', '```text\nfirst block'),
        block(
          'b2',
          '## 第二片段\n\n- 条目\n\n![diagram](https://example.invalid/track.png)',
        ),
      ];
      await tester.pumpWidget(XonApp(controller: c));
      await open(tester);
      await tester.ensureVisible(find.text('02 · 思考文本'));
      await tester.tap(find.text('02 · 思考文本'));
      await tester.pumpAndSettle();
      final bodies = tester
          .widgetList<MarkdownBody>(
            find.descendant(
              of: find.byType(ExecutionProcessSheet),
              matching: find.byType(MarkdownBody),
            ),
          )
          .toList();
      expect(bodies.map((body) => body.data).toList(), [
        '```text\nfirst block',
        '## 第二片段\n\n- 条目\n\n![diagram](https://example.invalid/track.png)',
      ]);
      expect(find.text('第二片段'), findsOneWidget);
      expect(find.text('diagram'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'small phone with large text keeps a visible close button and supports back dismissal',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = setup();
      addTearDown(c.dispose);
      c.reasoning = [block('b1', '# 核对项目\n\n摘要正文。${'进一步说明。' * 80}')];
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(1.7)),
            child: child!,
          ),
          home: Scaffold(
            body: ExecutionProcessButton(
              controller: c,
              conversationId: 'c1',
              runId: 'r1',
            ),
          ),
        ),
      );
      await open(tester);
      expect(find.byTooltip('关闭执行过程'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(ExecutionProcessSheet), findsNothing);
      expect(find.byType(ExecutionProcessButton), findsOneWidget);
    },
  );
}
