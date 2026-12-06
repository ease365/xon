import 'package:xon/answer_markdown.dart';
import 'package:xon/file_changes.dart';
import 'package:xon/main.dart';
import 'package:xon/task_status.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/reply_controller.dart' show RecordingReplyController;
import 'support/execution_process.dart' as process;

void main() {
  testWidgets(
    'terminal footer shares a row with actions, retains errors and files, and wraps at large text',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final c = RecordingReplyController()
        ..conversationId = 'c1'
        ..connection.setStateForTesting(online: true)
        ..voiceConfigured = true;
      addTearDown(c.dispose);
      c.messages = [
        {'id': 'u1', 'runId': 'r1', 'role': 'user', 'text': '检查项目'},
        {'id': 'a1', 'runId': 'r1', 'role': 'assistant', 'text': '完整回答'},
      ];
      c.runs = [
        {
          'id': 'r1',
          'status': 'completed',
          'createdAt': '2026-10-24T00:00:00Z',
          'endedAt': '2026-10-24T00:01:23Z',
          'fileChanges': {'state': 'available', 'total': 0},
        },
      ];
      tester.view.physicalSize = const Size(393, 1200);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pumpAndSettle();
      final footer = find.byKey(const ValueKey('answer-footer:r1'));
      expect(
        find.descendant(of: footer, matching: find.byTooltip('复制回答')),
        findsOneWidget,
      );
      final status = find.text('已完成 · 用时 1分23秒');
      expect(
        (tester.getCenter(status).dy -
                tester.getCenter(find.byTooltip('复制回答')).dy)
            .abs(),
        lessThan(3),
      );
      expect(find.byType(RunStatusBar), findsOneWidget);
      expect(find.byType(FileChangesSummary), findsNothing);
      expect(find.text('未检测到文件变化'), findsNothing);
      await tester.tap(find.byTooltip('播报回复'));
      await tester.pump();
      expect(c.spoken?['text'], '完整回答');
      tester.view.physicalSize = const Size(320, 1500);
      tester.platformDispatcher.textScaleFactorTestValue = 1.7;
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(status).dy,
        greaterThan(tester.getTopLeft(find.byTooltip('复制回答')).dy),
      );
      expect(tester.takeException(), isNull);
      c.runs.first['status'] = 'interrupted';
      c.runs.first['error'] = 'host_restarted';
      c.runs.first.remove('endedAt');
      c.setDraft('');
      await tester.pumpAndSettle();
      await tester.tap(find.text('已中断'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(DraggableScrollableSheet),
          matching: find.text(taskFailure(c.runs.first)),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('关闭任务详情'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('收起回答'));
      await tester.pumpAndSettle();
      expect(find.byType(RunStatusBar), findsNothing);
      expect(find.byTooltip('复制回答'), findsNothing);
      expect(find.byType(FileChangesSummary), findsNothing);
      expect(find.text('检查项目'), findsOneWidget);
    },
  );

  testWidgets(
    'each code block toggles wrapping independently and preserves source, scroll and stored state through recreation',
    (tester) async {
      tester.view.physicalSize = const Size(360, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final bucket = PageStorageBucket();
      final line = 'long_value_' * 28;
      final original = '$line\nnext_line\n';
      Widget reader({bool shown = true, String tail = ''}) => MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PageStorage(
              bucket: bucket,
              child: shown
                  ? AnswerMarkdown(
                      data:
                          '```bash\n$original```\n\n```json\n{"text":"$line"}\n```\n$tail',
                      storageId: 'c1:a1',
                    )
                  : const Text('collapsed'),
            ),
          ),
        ),
      );
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.pumpWidget(reader());
      await tester.pumpAndSettle();
      final first = find.byType(AnswerCodeBlock).first,
          second = find.byType(AnswerCodeBlock).last;
      final scroll = find.byKey(
        const PageStorageKey('answer-code-scroll:c1:a1:0'),
      );
      await tester.drag(scroll, const Offset(-180, 0));
      await tester.pumpAndSettle();
      final offset = tester
          .widget<SingleChildScrollView>(scroll)
          .controller!
          .offset;
      expect(offset, greaterThan(0));
      await tester.tap(
        find.descendant(of: first, matching: find.byTooltip('开启自动换行')),
      );
      await tester.pumpAndSettle();
      expect(scroll, findsNothing);
      expect(
        find.descendant(of: second, matching: find.byTooltip('开启自动换行')),
        findsOneWidget,
      );
      expect(tester.widget<Text>(find.text(original)).softWrap, true);
      await tester.tap(
        find.descendant(of: first, matching: find.byTooltip('复制代码')),
      );
      await tester.pumpAndSettle();
      expect(copied, original);
      await tester.pumpWidget(reader(tail: '流式新增文字'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: first, matching: find.byTooltip('关闭自动换行')),
        findsOneWidget,
      );
      await tester.tap(
        find.descendant(of: first, matching: find.byTooltip('关闭自动换行')),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<SingleChildScrollView>(scroll).controller!.offset,
        closeTo(offset, .1),
      );
      await tester.tap(
        find.descendant(of: first, matching: find.byTooltip('开启自动换行')),
      );
      await tester.pumpAndSettle();
      await tester.pumpWidget(reader(shown: false));
      await tester.pumpAndSettle();
      await tester.pumpWidget(reader());
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: first, matching: find.byTooltip('关闭自动换行')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'execution JSON, tool output and Markdown bash use independent no-wrap blocks',
    (tester) async {
      tester.view.physicalSize = const Size(600, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = process.setup();
      addTearDown(c.dispose);
      c.executionLoaded.add('r1');
      final command = 'echo ${'long_value ' * 12}';
      c.executionEvents['r1'] = [
        {
          'seq': 1,
          'type': 'tool.started',
          'payload': {
            'toolUseId': 't1',
            'toolName': 'Bash',
            'input': {'command': command},
          },
        },
        {
          'seq': 2,
          'type': 'tool.completed',
          'payload': {'toolUseId': 't1', 'content': command},
        },
        {
          'seq': 3,
          'type': 'message.completed',
          'payload': {'messageId': 'm1', 'text': '```bash\n$command\n```'},
        },
      ];
      await tester.pumpWidget(XonApp(controller: c));
      await process.open(tester);
      await tester.tap(find.text('01 · 工具调用 · Bash'));
      await tester.pumpAndSettle();
      var blocks = find.byType(AnswerCodeBlock);
      expect(blocks, findsNWidgets(2));
      expect(tester.widget<AnswerCodeBlock>(blocks.first).language, 'json');
      expect(
        find.descendant(of: blocks.first, matching: find.byTooltip('开启自动换行')),
        findsOneWidget,
      );
      await tester.tap(
        find.descendant(of: blocks.first, matching: find.byTooltip('开启自动换行')),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: blocks.last, matching: find.byTooltip('开启自动换行')),
        findsOneWidget,
      );
      await tester.ensureVisible(find.text('01 · 工具调用 · Bash'));
      await tester.tap(find.text('01 · 工具调用 · Bash'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('01 · 工具调用 · Bash'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('关闭自动换行'), findsOneWidget);
      await tester.ensureVisible(find.text('02 · 回复片段'));
      await tester.tap(find.text('02 · 回复片段'));
      await tester.pumpAndSettle();
      final bash = find.byWidgetPredicate(
        (w) => w is AnswerCodeBlock && w.language == 'bash',
      );
      expect(bash, findsOneWidget);
      expect(
        find.descendant(of: bash, matching: find.byTooltip('开启自动换行')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
