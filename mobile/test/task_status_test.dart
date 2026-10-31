import 'package:xon/data.dart';
import 'package:xon/task_status.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final start = DateTime.utc(2026, 10, 20, 1);
  Json run(String status) => {
    'id': 'r1',
    'status': status,
    'createdAt': start.toIso8601String(),
    'lastActivityAt': start.add(const Duration(seconds: 60)).toIso8601String(),
    'lastActivityType': 'tool.started',
  };
  test('explicit terminal result freezes duration; missing timestamps are not guessed', () {
    final r = run('completed')
      ..['endedAt'] = start.add(const Duration(seconds: 83)).toIso8601String();
    expect(
      taskPresentation(
        r,
        confirmed: false,
        now: start.add(const Duration(days: 3)),
      ).title,
      '已完成 · 用时 1分23秒',
    );
    r['endedAt'] = null;
    expect(taskPresentation(r, confirmed: true, now: start).title, '已完成');
    r['status'] = 'interrupted';
    r['error'] = 'host_restarted';
    expect(taskPresentation(r, confirmed: true, now: start).title, '已中断');
    expect(taskFailure(r), contains('无法确定准确的中断时间'));
  });
  test('active disconnected status is unknown, never completion or a continuing timer', () {
    final p = taskPresentation(
      run('running'),
      confirmed: false,
      now: start.add(const Duration(days: 1)),
    );
    expect(p.title, '连接中断，任务状态待确认');
    expect(p.title, isNot(contains('已完成')));
    final live = taskPresentation(
      run('running'),
      confirmed: true,
      now: start.add(const Duration(seconds: 80)),
      toolName: 'Bash',
    );
    expect(live.title, '执行中 · 已用时 1分20秒');
    expect(live.detail, '正在执行命令 · 最近进展：20秒前');
    expect(taskDuration(const Duration(seconds: -10)), '0秒');
    expect(taskDuration(const Duration(seconds: 3661)), '1小时1分');
  });
  test('waiting, stopping and failure states remain distinct', () {
    for (final (status, label) in [
      ('waiting_approval', '等待你批准操作'),
      ('waiting_input', '等待你回答'),
      ('cancelling', '正在停止'),
      ('cancelled', '已停止'),
      ('failed', '执行失败'),
    ]) {
      expect(
        taskPresentation(run(status), confirmed: true, now: start).title,
        startsWith(label),
      );
    }
    expect(
      taskPresentation(
        run('running')..['lastActivityType'] = 'message.completed',
        confirmed: true,
        now: start,
      ).title,
      startsWith('执行中'),
    );
  });
  test('background waiting is explicit and never masks disconnect or a terminal result', () {
    final r = run('running')
      ..['lastActivityType'] = 'run.progress'
      ..['progress'] = {'phase': 'waiting_background', 'backgroundTasks': 3};
    var p = taskPresentation(r, confirmed: true, now: start);
    expect(p.title, startsWith('等待后台任务'));
    expect(p.detail, contains('本轮回复已结束，仍有后台任务运行（3 项）'));
    expect(
      taskPresentation(r, confirmed: false, now: start).title,
      '连接中断，任务状态待确认',
    );
    r['status'] = 'cancelling';
    expect(
      taskPresentation(r, confirmed: true, now: start).title,
      startsWith('正在停止'),
    );
    r['status'] = 'cancelled';
    expect(taskPresentation(r, confirmed: true, now: start).title, '已停止');
    r['status'] = 'running';
    r['lastActivityType'] = 'message.delta';
    p = taskPresentation(r, confirmed: true, now: start);
    expect(p.title, startsWith('执行中'));
    expect(p.detail, startsWith('正在生成回复'));
    r['lastActivityType'] = 'run.progress';
    r['progress'] = {'phase': 'finalizing', 'backgroundTasks': 0};
    expect(
      taskPresentation(r, confirmed: true, now: start).detail,
      startsWith('正在等待电脑确认任务结果'),
    );
  });
  testWidgets(
    'elapsed ticks locally, stops when complete, and failure opens its reason',
    (tester) async {
      var now = start;
      final r = run('running');
      Future<void> show() => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RunStatusBar(
              key: const ValueKey('status'),
              run: Map.of(r),
              confirmed: true,
              now: () => now,
            ),
          ),
        ),
      );
      await show();
      expect(find.text('执行中 · 已用时 0秒'), findsOneWidget);
      now = start.add(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('执行中 · 已用时 5秒'), findsOneWidget);
      r['status'] = 'completed';
      r['endedAt'] = now.toIso8601String();
      await show();
      now = start.add(const Duration(hours: 1));
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('已完成 · 用时 5秒'), findsOneWidget);
      r['status'] = 'interrupted';
      r['error'] = 'host_restarted';
      r['endedAt'] = null;
      await show();
      await tester.tap(find.text('已中断'));
      await tester.pumpAndSettle();
      expect(find.text(taskFailure(r)), findsNWidgets(2));
    },
  );

  testWidgets(
    'failure uses full footer width and explains a historical budget failure',
    (tester) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.7;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final r = run('failed')
        ..['error'] = 'claude_run_failed'
        ..['failureReason'] = 'claude_budget_exceeded'
        ..['endedAt'] = start
            .add(const Duration(seconds: 266))
            .toIso8601String();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: RunStatusBar(
                run: r,
                confirmed: true,
                now: () => start,
                compact: true,
                actions: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [Icon(Icons.copy), Icon(Icons.volume_up)],
                ),
              ),
            ),
          ),
        ),
      );
      final card = find.byKey(const ValueKey('task-result:r1'));
      expect(tester.getSize(card).width, closeTo(280, .1));
      expect(find.text(taskFailure(r)), findsOneWidget);
      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(find.text(taskFailure(r)), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    },
  );
}
