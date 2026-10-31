import 'package:xon/main.dart';
import 'package:xon/data.dart';
import 'package:xon/task_status.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/chat_presentation.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native historical failure has a full-width reason card and readable details',
    (tester) async {
      final run = <String, dynamic>{
        'id': 'failure-demo',
        'status': 'failed',
        'error': 'claude_run_failed',
        'failureReason': 'claude_budget_exceeded',
        'createdAt': '2026-10-27T13:00:00Z',
        'endedAt': '2026-10-27T13:04:26Z',
        'fileChanges': {
          'state': 'available',
          'total': 1,
          'added': 0,
          'modified': 1,
          'deleted': 0,
          'files': [
            {'kind': 'modified', 'path': 'demo/example.dart'},
          ],
        },
      };
      final c = PresentationController()
        ..identity = ServerIdentity(Uri.parse('https://127.0.0.1:1'), 'A' * 64)
        ..conversationId = 'demo'
        ..workspaceId = 'p'
        ..selectedAgent = 'claude'
        ..workspaces = [
          {'id': 'p', 'name': '示例项目'},
        ]
        ..messages = [
          {
            'id': 'q',
            'runId': 'failure-demo',
            'role': 'user',
            'text': '演示失败原因',
          },
          {
            'id': 'a',
            'runId': 'failure-demo',
            'role': 'assistant',
            'text': '这是一段独立验证用的未完成回复。',
          },
        ]
        ..runs = [run];
      try {
        await tester.pumpWidget(XonApp(controller: c));
        await tester.pumpAndSettle();
        final card = find.byKey(const ValueKey('task-result:failure-demo'));
        await tester.ensureVisible(card);
        expect(
          tester.getSize(card).width,
          greaterThan(MediaQuery.sizeOf(tester.element(card)).width * .8),
        );
        expect(find.text(taskFailure(run)), findsOneWidget);
        // ignore: avoid_print
        print('XON_FAILURE_CARD_VISIBLE');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 8)),
        );
        await tester.tap(card);
        await tester.pumpAndSettle();
        expect(find.text(taskFailure(run)), findsNWidgets(2));
        expect(find.text('demo/example.dart'), findsOneWidget);
        // ignore: avoid_print
        print('XON_FAILURE_DETAILS_VISIBLE');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 8)),
        );
        await tester.tap(find.byTooltip('关闭任务详情'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        c.dispose();
      }
    },
  );
}
