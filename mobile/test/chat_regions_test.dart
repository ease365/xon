import 'package:xon/main.dart';
import 'package:xon/answer_markdown.dart';
import 'package:xon/features/chat/presentation/chat_timeline.dart';
import 'package:xon/features/chat/presentation/chat_turns.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/chat_presentation.dart';

void main() {
  testWidgets(
    'typing and voice transcription leave existing answers and header widgets intact',
    (tester) async {
      final c = setup();
      addTearDown(c.dispose);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pumpAndSettle();
      final answer = find.byKey(const ValueKey('assistant-text:a1'));
      final heading = find.byKey(const ValueKey('conversation-heading'));
      final originalAnswer = tester.widget(answer),
          originalHeading = tester.widget(heading);
      final field = find.descendant(
        of: find.byKey(const ValueKey('message-composer')),
        matching: find.byType(TextField),
      );
      final editing = tester.widget<TextField>(field).controller;
      await tester.enterText(field, '保留光标的草稿');
      await tester.pump();
      expect(c.draft, '保留光标的草稿');
      expect(tester.widget(answer), same(originalAnswer));
      expect(tester.widget(heading), same(originalHeading));
      expect(tester.widget<TextField>(field).controller, same(editing));
      c.voice.state = 'recording';
      c.voice.transcript = '第一段转写';
      c.refresh();
      await tester.pump();
      final duringRecording = tester.widget(answer);
      c.voice.transcript = '第二段转写';
      c.refresh();
      await tester.pump();
      expect(find.text('第二段转写'), findsOneWidget);
      expect(tester.widget(answer), same(duringRecording));
      expect(tester.widget(heading), same(originalHeading));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'mutable streamed text updates the answer without replacing the composer',
    (tester) async {
      final c = setup();
      addTearDown(c.dispose);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pumpAndSettle();
      final field = find.descendant(
        of: find.byKey(const ValueKey('message-composer')),
        matching: find.byType(TextField),
      );
      final original = tester.widget(field),
          answer = find.byKey(const ValueKey('assistant-text:a1'));
      c.messages[1]['text'] = '流式增量后的完整内容';
      c.refresh();
      await tester.pump();
      expect(tester.widget<AnswerMarkdown>(answer).data, '流式增量后的完整内容');
      expect(tester.widget(field), same(original));
      c.conversationId = 'c2';
      c.messages = [
        {'id': 'next-user', 'runId': 'next', 'role': 'user', 'text': '新会话'},
        {
          'id': 'next-answer',
          'runId': 'next',
          'role': 'assistant',
          'text': '新回答',
        },
      ];
      c.draft = '独立草稿';
      c.refresh();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, '独立草稿');
      expect(find.byKey(const ValueKey('assistant-text:a1')), findsNothing);
      expect(
        find.byKey(const ValueKey('assistant-text:next-answer')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'draft updates and streamed tails preserve a reader away from the bottom',
    (tester) async {
      final c = setup();
      addTearDown(c.dispose);
      c.messages = [
        {'id': 'u', 'runId': 'r', 'role': 'user', 'text': '查看长回答'},
        {
          'id': 'a',
          'runId': 'r',
          'role': 'assistant',
          'text': List.generate(80, (i) => '第 $i 段内容，继续阅读。').join('\n\n'),
        },
      ];
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pumpAndSettle();
      final list = find.descendant(
        of: find.byType(ChatTimeline),
        matching: find.byType(ListView),
      );
      final scroll = tester.widget<ListView>(list).controller!;
      scroll.jumpTo(200);
      await tester.pump();
      final before = scroll.offset;
      c.setDraft('不会拉回底部');
      await tester.pumpAndSettle();
      expect(scroll.offset, before);
      c.messages.last['text'] = '${c.messages.last['text']}\n\n新增结尾';
      c.refresh();
      await tester.pumpAndSettle();
      expect(scroll.offset, before);
      expect(tester.takeException(), isNull);
    },
  );

  test('reply grouping respects user boundaries, run changes and unknown historical runs', () {
    final input = [
      {'id': 'u', 'role': 'user', 'runId': 'r'},
      {'id': 'a1', 'role': 'assistant', 'runId': 'r'},
      {'id': 'a2', 'role': 'assistant', 'runId': 'r'},
      {'id': 'b', 'role': 'assistant', 'runId': 'other'},
      {'id': 'legacy1', 'role': 'assistant'},
      {'id': 'legacy2', 'role': 'assistant'},
      {'id': 'u2', 'role': 'user', 'runId': 'r'},
      {'id': 'a3', 'role': 'assistant', 'runId': 'r'},
    ];
    final grouped = groupChatMessages(input).toList();
    expect(grouped.map((g) => g.parts.map((m) => m['id']).join(',')), [
      'u',
      'a1,a2',
      'b',
      'legacy1',
      'legacy2',
      'u2',
      'a3',
    ]);
    expect(grouped.map((g) => g.endIndex), [0, 2, 3, 4, 5, 6, 7]);
    expect(grouped[1].parts.first, same(input[1]));
  });
}
