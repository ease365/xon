import 'package:xon/controller.dart';
import 'package:xon/data.dart';
import 'package:xon/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory.dart';
import 'support/chat_presentation.dart' show presentationIdentity;

class IndexController extends ChatController {
  IndexController() : super(cache: MemoryCache(), identities: MemoryIdentity());
  void refresh() => notifyListeners();
}

IndexController setup(String longQuestion) => IndexController()
  ..identity = presentationIdentity
  ..conversationId = 'c1'
  ..messages = [
    {'id': 'u1', 'runId': 'r1', 'role': 'user', 'text': longQuestion},
    {'id': 'a1', 'runId': 'r1', 'role': 'assistant', 'text': '第一轮回答'},
    {
      'id': 'u2',
      'runId': 'r2',
      'role': 'user',
      'text': '',
      'attachments': [
        {'id': 'file1', 'name': 'notes.txt', 'size': 12},
        {'id': 'file2', 'name': 'data.csv', 'size': 24},
      ],
    },
    {'id': 'a2', 'runId': 'r2', 'role': 'assistant', 'text': '第二轮回答'},
    {'id': 'u3', 'runId': 'r3', 'role': 'user', 'text': '继续吧'},
    {'id': 'a3', 'runId': 'r3', 'role': 'assistant', 'text': '第三轮回答'},
  ]
  ..runs = [
    for (var i = 1; i <= 3; i++) {'id': 'r$i', 'status': 'completed'},
  ];

void main() {
  testWidgets(
    'question index bounds previews, preserves attachment counts and restores complete original content per turn',
    (tester) async {
      tester.view.physicalSize = const Size(390, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final question = '长提问需要完整保留。' * 22;
      final c = setup(question);
      addTearDown(c.dispose);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.tap(find.byTooltip('对话操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('收起全部回答'));
      await tester.pumpAndSettle();
      expect(find.text('回答已收起'), findsOneWidget);
      expect(find.text('3 个提问'), findsOneWidget);
      expect(find.text('01'), findsOneWidget);
      expect(find.text('03'), findsOneWidget);
      expect(find.text('附件提问'), findsOneWidget);
      expect(find.text('2 个附件'), findsOneWidget);
      expect(find.text('执行过程'), findsNothing);
      expect(find.text('已完成'), findsNothing);
      final preview = tester.widget<Text>(find.text(question));
      expect(preview.maxLines, 2);
      expect(preview.overflow, TextOverflow.ellipsis);
      expect(preview.data, question);
      final first = find.byKey(const ValueKey('expand-question:r1'));
      final second = find.byKey(const ValueKey('expand-question:r2'));
      expect(
        tester.getSize(first).width,
        closeTo(tester.getSize(second).width, .1),
      );
      expect(tester.getSize(first).height, lessThan(100));
      await tester.tap(first);
      await tester.pumpAndSettle();
      expect(find.text('部分回答已收起'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) => w is SelectableText && w.data == question,
        ),
        findsOneWidget,
      );
      expect(find.text('第一轮回答'), findsOneWidget);
      expect(find.text('第二轮回答'), findsNothing);
      expect(c.messages.first['text'], question);
      c.messages = c.messages.map(Json.of).toList();
      c.messages[1]['text'] = '第一轮回答已同步';
      c.refresh();
      await tester.pumpAndSettle();
      expect(find.text('第一轮回答已同步'), findsOneWidget);
      expect(find.text('第二轮回答'), findsNothing);
      await tester.tap(find.byTooltip('对话操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('展开全部回答'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('question-index-heading')),
        findsNothing,
      );
      expect(find.textContaining('notes.txt'), findsOneWidget);
      expect(find.text('第二轮回答'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'question index fits narrow large-text screens and can expand an attachment-only question',
    (tester) async {
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.7;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final c = setup('这是一段很长的提问，用来检查两行预览和展开按钮是否保持可用。' * 8);
      addTearDown(c.dispose);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.tap(find.byTooltip('对话操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('收起全部回答'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final attachment = find.byKey(const ValueKey('expand-question:r2'));
      await tester.ensureVisible(attachment);
      await tester.pumpAndSettle();
      await tester.tap(attachment);
      await tester.pumpAndSettle();
      expect(find.textContaining('notes.txt'), findsOneWidget);
      expect(find.byKey(const ValueKey('expand-question:r1')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
