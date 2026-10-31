import 'package:xon/controller.dart';
import 'package:xon/data.dart';
import 'package:xon/execution_process.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';

import 'memory.dart';

class SummaryController extends ChatController {
  bool confirmed = true;
  @override
  bool get taskStateConfirmed => confirmed;
  SummaryController()
    : super(cache: MemoryCache(), identities: MemoryIdentity());
  void refresh() => notifyListeners();
}

SummaryController setup() => SummaryController()
  ..conversationId = 'c1'
  ..messages = [
    {'id': 'u1', 'runId': 'r1', 'role': 'user', 'text': '检查项目'},
    {'id': 'a1', 'runId': 'r1', 'role': 'assistant', 'text': '正式回复'},
  ];

Json block(String id, String text, {bool complete = true, String run = 'r1'}) =>
    {'id': id, 'runId': run, 'text': text, 'complete': complete ? 1 : 0};

Future<void> open(WidgetTester tester) async {
  await tester.ensureVisible(find.byType(ExecutionProcessButton).first);
  await tester.pumpAndSettle();
  await tester.tap(find.byType(ExecutionProcessButton).first);
  await tester.pumpAndSettle();
  expect(find.byType(ExecutionProcessSheet), findsOneWidget);
  final first = find.text('01 · 思考文本');
  if (first.evaluate().isNotEmpty &&
      find
          .descendant(
            of: find.byType(ExecutionProcessSheet),
            matching: find.byType(MarkdownBody),
          )
          .evaluate()
          .isEmpty) {
    await tester.tap(first);
    await tester.pumpAndSettle();
  }
}
