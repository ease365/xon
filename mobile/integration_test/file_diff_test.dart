import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:xon/data.dart';
import 'package:xon/main.dart';

import '../test/support/chat_presentation.dart';

class _FixtureController extends PresentationController {
  bool connected = true;
  final longLine = List.filled(120, 'long text ').join();
  final requests = <(String, String, int)>[];

  @override
  Future<String> loadFileDiff(
    String conversation,
    String runId,
    int index,
  ) async {
    requests.add((conversation, runId, index));
    if (!connected) throw ApiFailure('file_diff_offline');
    return '--- a/file\n+++ b/file\n@@ -1 +1 @@\n-before\n+$longLine\n';
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Android opens a diff, scrolls long lines and keeps offline lists',
    (tester) async {
      final controller = _FixtureController()
        ..conversationId = 'demo'
        ..messages = [
          {'id': 'q', 'runId': 'run', 'role': 'user', 'text': '查看文件变化'},
          {'id': 'a', 'runId': 'run', 'role': 'assistant', 'text': '已完成修改。'},
        ]
        ..runs = [
          {
            'id': 'run',
            'status': 'completed',
            'fileChanges': {
              'state': 'available',
              'total': 2,
              'modified': 2,
              'files': [
                {
                  'path': 'demo/current.dart',
                  'kind': 'modified',
                  'diff': {'state': 'available', 'added': 1, 'deleted': 1},
                },
                {'path': 'demo/legacy.dart', 'kind': 'modified'},
              ],
            },
          },
        ];
      try {
        await tester.pumpWidget(XonApp(controller: controller));
        await tester.pumpAndSettle();
        final summary = find.byKey(const ValueKey('file-changes-summary:run'));
        await tester.ensureVisible(summary);
        await tester.tap(summary);
        await tester.pumpAndSettle();
        expect(find.text('demo/legacy.dart'), findsOneWidget);
        final row = find.byKey(const ValueKey('open-file-diff:run:0'));
        await tester.ensureVisible(row);
        await tester.tap(row);
        await tester.pumpAndSettle();
        expect(controller.requests, [('demo', 'run', 0)]);
        expect(find.text('-before'), findsOneWidget);
        expect(find.text('+${controller.longLine}'), findsOneWidget);
        final scroll = find.byKey(const ValueKey('file-diff-horizontal'));
        final position = tester
            .state<ScrollableState>(
              find
                  .descendant(of: scroll, matching: find.byType(Scrollable))
                  .first,
            )
            .position;
        await tester.drag(scroll, const Offset(-250, 0));
        await tester.pumpAndSettle();
        expect(position.pixels, greaterThan(0));
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        controller.connected = false;
        expect(find.text('demo/legacy.dart'), findsOneWidget);
        await tester.ensureVisible(row);
        await tester.tap(row);
        await tester.pumpAndSettle();
        expect(find.text('连接电脑后可查看文件差异'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    },
  );
}
