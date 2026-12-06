import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:xon/main.dart';

import '../test/support/history_api.dart';
import '../test/support/server_api.dart' show create;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native project history menu, progress, ordinary messages and offline cache',
    (tester) async {
      final api = ProjectHistoryApi(), c = create(api);
      try {
        await c.restore();
        await c.select('c1');
        c.setDraft('保留草稿');
        await tester.pumpWidget(XonApp(controller: c));
        await tester.pumpAndSettle();
        tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
        await tester.pumpAndSettle();
        await tester.longPress(find.text('Project').last);
        await tester.pumpAndSettle();
        await tester.tap(find.text('同步历史对话'));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 400)),
        );
        await tester.pump();
        expect(api.syncRequests.length, 1);
        expect(find.text('正在同步历史'), findsOneWidget);
        // ignore: avoid_print
        print('XON_HISTORY_SYNC_PROGRESS_VISIBLE');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 3)),
        );
        api.status = 'completed';
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 2)),
        );
        await tester.pumpAndSettle();
        expect(find.text('同步完成'), findsOneWidget);
        expect(c.draft, '保留草稿');
        expect(c.runs, isEmpty);
        await tester.tap(find.byTooltip('关闭历史同步'));
        await tester.pumpAndSettle();
        tester.state<ScaffoldState>(find.byType(Scaffold).first).closeDrawer();
        await tester.pumpAndSettle();
        expect(find.textContaining('在项目长按菜单中选择同步历史对话。'), findsOneWidget);
        c.connection.setStateForTesting(online: false);
        await c.select('c1');
        await tester.pumpAndSettle();
        expect(c.messages.length, 2);
        expect(c.runs, isEmpty);
        expect(c.messages.first['id'], 'native:user');
        // ignore: avoid_print
        print('XON_HISTORY_NATIVE_FLOW_VERIFIED');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 5)),
        );
        await tester.pumpWidget(const SizedBox());
      } finally {
        c.dispose();
      }
    },
  );
}
