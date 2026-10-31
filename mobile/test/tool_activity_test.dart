import 'package:xon/controller.dart';
import 'package:xon/answer_markdown.dart';
import 'package:xon/data.dart';
import 'package:xon/main.dart';
import 'package:xon/execution_process.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory.dart';

class ActivityController extends ChatController {
  ActivityController()
    : super(cache: MemoryCache(), identities: MemoryIdentity());
  void refresh() => notifyListeners();
}

Json started(String run, String id, String path) => {
  'runId': run,
  'type': 'tool.started',
  'payload': {
    'toolUseId': id,
    'toolName': 'Read',
    'input': {'file_path': path},
  },
};
Json completed(String run, String id, {bool error = false}) => {
  'runId': run,
  'type': 'tool.completed',
  'payload': {'toolUseId': id, 'isError': error, 'content': 'RESULT-$run-$id'},
};
Finder entry(String run) => find.byKey(ValueKey('execution-process:$run'));
Finder detail(String text) => find.byWidgetPredicate(
  (w) => w is AnswerCodeBlock && w.code.contains(text),
);

void main() {
  testWidgets(
    'unified process entries belong above each reply; repeated tool IDs cannot mix outcomes',
    (tester) async {
      tester.view.physicalSize = const Size(600, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = ActivityController();
      addTearDown(c.dispose);
      c.conversationId = 'c1';
      c.messages = [
        {'id': 'u1', 'runId': 'r1', 'role': 'user', 'text': '第一问'},
        {'id': 'a1', 'runId': 'r1', 'role': 'assistant', 'text': '第一轮完成'},
        {'id': 'u2', 'runId': 'r2', 'role': 'user', 'text': '第二问'},
        {'id': 'a2', 'runId': 'r2', 'role': 'assistant', 'text': '第二轮完成'},
      ];
      c.tools = [
        started('r1', 'shared', '/first.dart'),
        completed('r1', 'shared', error: true),
        started('r2', 'shared', '/second.dart'),
      ];
      await tester.pumpWidget(XonApp(controller: c));
      expect(find.text('执行过程'), findsNWidgets(2));
      expect(
        tester.getTopLeft(entry('r1')).dy,
        lessThan(tester.getTopLeft(find.text('第一轮完成')).dy),
      );
      expect(
        tester.getBottomLeft(entry('r1')).dy,
        lessThan(tester.getTopLeft(find.text('第二问')).dy),
      );
      await tester.tap(entry('r1'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('工具调用 · Read'));
      await tester.pumpAndSettle();
      expect(detail('/first.dart'), findsOneWidget);
      expect(detail('/second.dart'), findsNothing);
      expect(find.textContaining('执行失败'), findsOneWidget);
      expect(detail('RESULT-r1-shared'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭执行过程'));
      await tester.pumpAndSettle();
      await tester.tap(entry('r2'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('工具调用 · Read'));
      await tester.pumpAndSettle();
      expect(detail('/second.dart'), findsOneWidget);
      expect(detail('/first.dart'), findsNothing);
      expect(find.textContaining('执行失败'), findsNothing);
      expect(detail('结果未记录'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'open process follows streamed tool results and snapshot replacement',
    (tester) async {
      tester.view.physicalSize = const Size(600, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = ActivityController();
      addTearDown(c.dispose);
      c.conversationId = 'c1';
      c.messages = [
        {'id': 'u1', 'runId': 'r1', 'role': 'user', 'text': '检查项目'},
      ];
      c.tools = [started('r1', 't1', '/one.dart')];
      await tester.pumpWidget(XonApp(controller: c));
      await tester.tap(entry('r1'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('工具调用 · Read'));
      await tester.pumpAndSettle();
      c.messages.add({
        'id': 'a1',
        'runId': 'r1',
        'role': 'assistant',
        'text': '结果已返回',
      });
      c.tools.addAll([completed('r1', 't1'), started('r1', 't2', '/two.dart')]);
      c.refresh();
      await tester.pumpAndSettle();
      expect(find.textContaining('工具调用 · Read'), findsNWidgets(2));
      expect(detail('RESULT-r1-t1'), findsOneWidget);
      c.messages = c.messages.map(Json.of).toList();
      c.tools = c.tools.map(Json.of).toList();
      c.refresh();
      await tester.pumpAndSettle();
      expect(find.byType(ExecutionProcessSheet), findsOneWidget);
      expect(detail('/one.dart'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭执行过程'));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(entry('r1')).dy,
        lessThan(tester.getTopLeft(find.text('结果已返回')).dy),
      );
      expect(tester.takeException(), isNull);
    },
  );
}
