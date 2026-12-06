import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xon/main.dart';
import 'package:xon/features/chat/presentation/chat_palette.dart';
import 'package:xon/xon_bottom_sheet.dart';

import 'support/history_api.dart';
import 'support/server_api.dart' show create;

void main() {
  testWidgets(
    'project menu starts sync, refreshes ordinary history, preserves draft and caches offline without synthetic runs',
    (tester) async {
      final api = ProjectHistoryApi(), c = create(api);
      addTearDown(c.dispose);
      await tester.runAsync(() async {
        await c.restore();
        await c.select('c1');
      });
      c.setDraft('保留这份草稿');
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pumpAndSettle();
      tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
      await tester.pumpAndSettle();
      await tester.longPress(find.text('Project').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('同步历史对话'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(api.syncRequests.single['provider'], 'claude');
      expect(find.text('正在同步历史'), findsOneWidget);
      expect(find.widgetWithText(XonSheetHeader, '同步历史对话'), findsOneWidget);
      expect(find.text('取消同步'), findsOneWidget);
      final progress = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(progress.color, ink);
      expect(progress.backgroundColor, soft);
      api.status = 'completed';
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('同步完成'), findsOneWidget);
      expect(find.textContaining('新增 1'), findsOneWidget);
      expect(
        c.messages.map((m) => m['text']),
        api.nativeMessages.map((m) => m['text']),
      );
      expect(c.runs, isEmpty);
      expect(c.draft, '保留这份草稿');
      await tester.tap(find.byTooltip('关闭历史同步'));
      await tester.pumpAndSettle();
      tester.state<ScaffoldState>(find.byType(Scaffold).first).closeDrawer();
      await tester.pumpAndSettle();
      expect(find.textContaining('在项目长按菜单中选择同步历史对话。'), findsOneWidget);
      expect(find.textContaining('任务已完成'), findsNothing);
      c.connection.setStateForTesting(online: false);
      await tester.runAsync(() => c.select('c1'));
      await tester.pumpAndSettle();
      expect(c.messages.length, 2);
      expect(c.runs, isEmpty);
      expect(c.messages.first['id'], 'native:user');
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'old server without explicit Agent capability hides history sync entry',
    (tester) async {
      final api = ProjectHistoryApi()..supported = false, c = create(api);
      addTearDown(c.dispose);
      await c.restore();
      expect(c.historySyncAvailable, false);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pumpAndSettle();
      tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
      await tester.pumpAndSettle();
      await tester.longPress(find.text('Project').last);
      await tester.pumpAndSettle();
      expect(find.text('同步历史对话'), findsNothing);
      expect(api.syncRequests, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
