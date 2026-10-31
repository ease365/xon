import 'package:xon/task_status.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native background wait, reconnect uncertainty and stop remain distinct',
    (tester) async {
      final run = <String, dynamic>{
        'id': 'background-demo',
        'status': 'running',
        'createdAt': '2026-10-27T14:10:00Z',
        'lastActivityAt': '2026-10-27T14:11:16Z',
        'lastActivityType': 'run.progress',
        'progress': {'phase': 'waiting_background', 'backgroundTasks': 3},
      };
      Future<void> show(bool confirmed) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              appBar: AppBar(title: const Text('后台任务状态验证')),
              body: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text('服务已启动，回复已生成。'),
                    const SizedBox(height: 20),
                    RunStatusBar(
                      run: Map.of(run),
                      confirmed: confirmed,
                      now: () => DateTime.utc(2026, 10, 27, 14, 29, 48),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await show(true);
      expect(find.text('等待后台任务 · 已用时 19分48秒'), findsOneWidget);
      expect(find.textContaining('仍有后台任务运行（3 项）'), findsOneWidget);
      expect(find.textContaining('已完成'), findsNothing);
      // ignore: avoid_print
      print('XON_BACKGROUND_WAIT_VISIBLE');
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(seconds: 8)),
      );
      await show(false);
      expect(find.text('连接中断，任务状态待确认'), findsOneWidget);
      await show(true);
      expect(find.textContaining('等待后台任务'), findsOneWidget);
      run['status'] = 'cancelling';
      await show(true);
      expect(find.textContaining('正在停止'), findsOneWidget);
      run['status'] = 'cancelled';
      run['endedAt'] = '2026-10-27T14:30:00Z';
      await show(true);
      expect(find.text('已停止 · 用时 20分0秒'), findsOneWidget);
      expect(find.textContaining('仍有后台任务'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
