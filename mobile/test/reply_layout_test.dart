import 'package:xon/data.dart';
import 'package:xon/main.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/reply_controller.dart';

void main() {
  testWidgets(
    'history, completed and failed answers align collapse with copy',
    (tester) async {
      tester.view.physicalSize = const Size(320, 1200);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.7;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final c = RecordingReplyController()
        ..messages = [
          {'id': 'u1', 'role': 'user', 'text': '历史提问'},
          {'id': 'a1', 'role': 'assistant', 'text': '历史回答'},
          for (final id in ['r1', 'r2']) ...[
            {'id': 'u-$id', 'runId': id, 'role': 'user', 'text': '问题'},
            {'id': 'a-$id', 'runId': id, 'role': 'assistant', 'text': '回答'},
          ],
        ]
        ..runs = [
          {'id': 'r1', 'status': 'completed'},
          {'id': 'r2', 'status': 'failed'},
        ];
      addTearDown(c.dispose);
      await tester.pumpWidget(XonApp(controller: c));
      final copies = find.byTooltip('复制回答');
      final collapses = find.byTooltip('收起回答');
      expect(copies, findsNWidgets(3));
      expect(collapses, findsNWidgets(3));
      final collapseX = tester.getCenter(collapses.first).dx;
      for (var i = 0; i < 3; i++) {
        expect(tester.getCenter(collapses.at(i)).dx, closeTo(collapseX, 0.1));
        expect(
          tester.getCenter(collapses.at(i)).dx,
          greaterThan(tester.getCenter(copies.at(i)).dx),
        );
      }
      expect(find.byKey(const ValueKey('task-result:r2')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'one turn has a compact reply, one playback action and stable streaming/snapshot updates',
    (tester) async {
      tester.view.physicalSize = const Size(393, 873);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = RecordingReplyController();
      addTearDown(c.dispose);
      c.conversationId = 'c1';
      c.connection.setStateForTesting(online: true);
      c.voiceConfigured = true;
      c.messages = [
        {'id': 'u1', 'runId': 'r1', 'role': 'user', 'text': '检查项目'},
        {'id': 'a1', 'runId': 'r1', 'role': 'assistant', 'text': '第一条进度'},
        {'id': 'a2', 'runId': 'r1', 'role': 'assistant', 'text': '第二条进度'},
        {'id': 'a3', 'runId': 'r1', 'role': 'assistant', 'text': '最终回复'},
      ];
      c.reasoning = [
        {'id': 'b1', 'runId': 'r1', 'text': '不应参与播报的思考摘要', 'complete': 1},
      ];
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
      await tester.pumpWidget(XonApp(controller: c));
      expect(find.byTooltip('复制回答'), findsOneWidget);
      expect(find.byTooltip('播报回复'), findsOneWidget);
      expect(find.text('执行过程'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('第二条进度')).dy -
            tester.getBottomLeft(find.text('第一条进度')).dy,
        lessThanOrEqualTo(16),
      );
      await tester.tap(find.byTooltip('播报回复'));
      await tester.pump();
      expect(c.spoken, {'runId': 'r1', 'text': '第一条进度\n\n第二条进度\n\n最终回复'});
      await tester.tap(find.byTooltip('复制回答'));
      await tester.pumpAndSettle();
      expect(copied, '第一条进度\n\n第二条进度\n\n最终回复');
      c.messages.last['text'] = '最终回复已更新';
      c.messages.add({
        'id': 'a4',
        'runId': 'r1',
        'role': 'assistant',
        'text': '补充完成',
      });
      c.setDraft('');
      await tester.pump();
      expect(find.byTooltip('复制回答'), findsOneWidget);
      expect(find.byTooltip('播报回复'), findsOneWidget);
      expect(find.text('最终回复已更新'), findsOneWidget);
      expect(find.text('补充完成'), findsOneWidget);
      // Reconnection replaces records with a restored snapshot rather than
      // retaining the same Dart objects. It must keep the same visual grouping.
      c.messages = c.messages.map((message) => Json.of(message)).toList();
      c.setDraft('');
      await tester.pump();
      expect(find.byTooltip('复制回答'), findsOneWidget);
      expect(find.byTooltip('播报回复'), findsOneWidget);
      expect(c.messages.length, 5);
      await tester.tap(find.byTooltip('复制回答'));
      await tester.pump();
      expect(copied, '第一条进度\n\n第二条进度\n\n最终回复已更新\n\n补充完成');
      expect(
        tester.getTopLeft(find.byTooltip('复制回答')).dy,
        greaterThan(tester.getBottomLeft(find.text('补充完成')).dy),
      );
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(milliseconds: 300));
    },
  );

  testWidgets(
    'different turns and unknown run IDs stay separate and Markdown cannot bleed across messages',
    (tester) async {
      tester.view.physicalSize = const Size(600, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = RecordingReplyController();
      addTearDown(c.dispose);
      c.voiceConfigured = true;
      c.messages = [
        {'id': 'u1', 'runId': 'r1', 'role': 'user', 'text': '问题一'},
        {
          'id': 'a1',
          'runId': 'r1',
          'role': 'assistant',
          'text': '```text\n未闭合代码',
        },
        {'id': 'a2', 'runId': 'r1', 'role': 'assistant', 'text': '正常段落'},
        {'id': 'u2', 'runId': 'r2', 'role': 'user', 'text': '问题二'},
        {'id': 'a3', 'runId': 'r2', 'role': 'assistant', 'text': '另一轮回答'},
        {'id': 'a4', 'role': 'assistant', 'text': '无轮次历史一'},
        {'id': 'a5', 'role': 'assistant', 'text': '无轮次历史二'},
      ];
      await tester.pumpWidget(XonApp(controller: c));
      expect(find.byTooltip('复制回答'), findsNWidgets(4));
      expect(find.byTooltip('播报回复'), findsNWidgets(4));
      expect(find.byType(MarkdownBody), findsNWidgets(5));
      expect(find.text('正常段落'), findsOneWidget);
      expect(find.text('另一轮回答'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
