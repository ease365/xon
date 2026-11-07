import 'package:xon/data.dart';
import 'package:xon/file_changes.dart';
import 'package:xon/task_status.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Json changes() => {
    'state': 'available',
    'method': 'metadata',
    'total': 3,
    'added': 1,
    'modified': 1,
    'deleted': 1,
    'truncated': false,
    'files': [
      {'path': 'src/新增.dart', 'kind': 'added'},
      {'path': 'src/modified.dart', 'kind': 'modified'},
      {'path': 'src/deleted.dart', 'kind': 'deleted'},
    ],
  };
  test(
    'incomplete scan cannot be presented as no changes, truncation keeps total',
    () {
      expect(
        fileChangesLabel({'state': 'available', 'total': 0}),
        startsWith('未检测到文件变化'),
      );
      expect(fileChangesLabel({'state': 'partial', 'total': 0}), '文件变化未完整核对');
      expect(
        fileChangesLabel({'state': 'unavailable', 'total': 0}),
        '无法核对文件变化',
      );
      expect(
        fileChangesLabel({'state': 'partial', 'total': 300}),
        startsWith('至少 300'),
      );
    },
  );
  testWidgets(
    'completed and cancelled status open their own persistent file lists on a phone',
    (tester) async {
      tester.view.physicalSize = const Size(393, 873);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      for (final status in ['completed', 'cancelled', 'failed']) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: RunStatusBar(
                key: ValueKey(status),
                confirmed: false,
                now: DateTime.now,
                run: {'id': status, 'status': status, 'fileChanges': changes()},
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(ValueKey('file-changes-summary:$status')));
        await tester.pumpAndSettle();
        expect(find.text('src/新增.dart'), findsOneWidget);
        expect(find.text('src/modified.dart'), findsOneWidget);
        expect(find.text('src/deleted.dart'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(FileChangesDetails),
            matching: find.text('新增 1 · 修改 1 · 删除 1'),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byType(DraggableScrollableSheet), findsOneWidget);
        await tester.tap(find.byTooltip('关闭任务详情'));
        await tester.pumpAndSettle();
      }
    },
  );
  testWidgets(
    'summary remains accurate for zero, incomplete and unavailable scans at large text sizes',
    (tester) async {
      tester.view.physicalSize = const Size(320, 1000);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.7;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      for (final (state, total, label) in [
        ('available', 0, '未检测到文件变化'),
        ('partial', 0, '文件变化未完整核对'),
        ('partial', 250, '至少 250 个文件变化 · 核对不完整'),
        ('unavailable', 0, '无法核对文件变化'),
      ]) {
        var opened = false;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(20),
                child: FileChangesSummary(
                  changes: changes()..addAll({'state': state, 'total': total}),
                  onTap: () => opened = true,
                ),
              ),
            ),
          ),
        );
        expect(find.text(label), findsOneWidget);
        if (state != 'available') {
          expect(find.text('未检测到文件变化'), findsNothing);
        }
        if (total == 0) {
          expect(find.textContaining('新增 1'), findsNothing);
        }
        await tester.tap(find.byType(FileChangesSummary));
        expect(opened, isTrue);
        expect(tester.takeException(), isNull);
      }
    },
  );
  testWidgets(
    'file summary appears only after terminal confirmation and stays below result',
    (tester) async {
      final r = {'id': 'r1', 'status': 'running', 'fileChanges': changes()};
      Future<void> show() => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RunStatusBar(
              run: Map.of(r),
              confirmed: true,
              now: DateTime.now,
            ),
          ),
        ),
      );
      await show();
      expect(find.byType(FileChangesSummary), findsNothing);
      r['status'] = 'completed';
      await show();
      expect(find.text('已完成'), findsOneWidget);
      expect(find.byType(FileChangesSummary), findsOneWidget);
      expect(
        tester.getTopLeft(find.byType(FileChangesSummary)).dy,
        greaterThan(tester.getBottomLeft(find.text('已完成')).dy),
      );
      expect(find.text('新增 1 · 修改 1 · 删除 1'), findsOneWidget);
      r['fileChanges'] = changes()
        ..addAll({
          'total': 0,
          'added': 0,
          'modified': 0,
          'deleted': 0,
          'files': [],
        });
      for (final status in [
        'completed',
        'cancelled',
        'failed',
        'interrupted',
      ]) {
        r['status'] = status;
        await show();
        expect(find.byType(FileChangesSummary), findsNothing);
        expect(find.text('未检测到文件变化'), findsNothing);
      }
      (r['fileChanges'] as Json)['state'] = 'partial';
      await show();
      expect(find.text('文件变化未完整核对'), findsOneWidget);
      (r['fileChanges'] as Json)['state'] = 'unavailable';
      await show();
      expect(find.text('无法核对文件变化'), findsOneWidget);
      r['status'] = 'completed';
      r['fileChanges'] = changes();
      await show();
      await tester.tap(find.text('已完成'));
      await tester.pumpAndSettle();
      expect(find.byType(DraggableScrollableSheet), findsNothing);
      await tester.tap(find.byType(FileChangesSummary));
      await tester.pumpAndSettle();
      expect(find.byType(DraggableScrollableSheet), findsOneWidget);
      expect(find.text('src/新增.dart'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'partial list shows scope and truncation instead of claiming completeness',
    (tester) async {
      final result = changes()
        ..['state'] = 'partial'
        ..['truncated'] = true
        ..['total'] = 250;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: FileChangesDetails(changes: result),
            ),
          ),
        ),
      );
      expect(find.textContaining('结果可能不完整'), findsOneWidget);
      expect(find.text('仅展示前 3 个路径，共检测到 250 个文件变化。'), findsOneWidget);
      expect(find.textContaining('不读取文件内容'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('opens one patch on demand and distinguishes offline and expiry', (
    tester,
  ) async {
    final result = changes();
    final files = (result['files'] as List)
        .map((file) => Map<String, dynamic>.from(file as Map))
        .toList();
    result['files'] = files;
    files[1]['diff'] = {'state': 'available', 'added': 1, 'deleted': 1};
    files[2]['diff'] = {'state': 'excluded'};
    final requests = <int>[];
    String? error = 'file_diff_offline';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RunStatusBar(
            run: {'id': 'r1', 'status': 'completed', 'fileChanges': result},
            confirmed: true,
            now: DateTime.now,
            loadFileDiff: (index) async {
              requests.add(index);
              if (error case final code?) throw ApiFailure(code);
              return '--- a/file\n+++ b/file\n@@ -4,2 +4,2 @@\n-old\n+new\n end\n';
            },
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('file-changes-summary:r1')));
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
    expect(find.text('+1 / −1'), findsOneWidget);
    expect(find.text('此文件仅显示路径'), findsOneWidget);
    final row = find.byKey(const ValueKey('open-file-diff:r1:1'));
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.text('连接电脑后可查看文件差异'), findsOneWidget);
    error = null;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('-old'), findsOneWidget);
    expect(find.text('+new'), findsOneWidget);
    expect(find.text('4'), findsNWidgets(2));
    expect(requests, [1, 1]);
    await tester.pageBack();
    await tester.pumpAndSettle();
    error = 'file_diff_expired';
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.text('差异正文已过期'), findsOneWidget);
    expect(find.text('+new'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
