import 'dart:convert';
import 'dart:io';

import 'package:xon/background_tasks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/background_conversation.dart';
import 'support/chat_presentation.dart';

class BackgroundController extends PresentationController {
  bool confirmed = true;
  @override
  bool get taskStateConfirmed => confirmed;
}

void main() {
  testWidgets(
    'service list preserves focus, follows live state and never shows another conversation',
    (tester) async {
      final api = BackgroundApi();
      addTearDown(api.close);
      final fixture = jsonDecode(
        File('../test/shared/background-v1.json').readAsStringSync(),
      );
      expect(api.background, fixture);
      final c = BackgroundController()
        ..conversationId = 'c1'
        ..backgroundTasks = Map.of(api.background);
      addTearDown(c.dispose);
      final focus = FocusNode();
      addTearDown(focus.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AnimatedBuilder(
              animation: c,
              builder: (context, _) => Column(
                children: [
                  TextField(focusNode: focus),
                  BackgroundTaskNotice(controller: c),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.showKeyboard(find.byType(TextField));
      await tester.tap(find.byKey(const ValueKey('open-background-tasks')));
      await tester.pumpAndSettle();
      expect(focus.hasFocus, isFalse);
      expect(find.text('正在运行 · 4 项'), findsOneWidget);
      for (final task in api.background['tasks'] as List) {
        expect(find.text(task['name'] as String), findsOneWidget);
      }
      expect(find.text('运行中'), findsNWidgets(4));
      c.confirmed = false;
      c.refresh();
      await tester.pumpAndSettle();
      expect(find.text('状态待确认 · 上次 4 项'), findsOneWidget);
      expect(find.text('状态待确认'), findsNWidgets(4));
      expect(find.text('运行中'), findsNothing);
      c.conversationId = 'other';
      c.backgroundTasks = {
        'count': 1,
        'state': 'running',
        'tasks': [
          {'id': 'other', 'name': 'OTHER_CONVERSATION'},
        ],
      };
      c.refresh();
      await tester.pumpAndSettle();
      expect(find.text('OTHER_CONVERSATION'), findsNothing);
      expect(find.text('当前对话已切换'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭后台任务'));
      await tester.pumpAndSettle();
      expect(focus.hasFocus, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('old Server count-only data remains usable on a narrow screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.7;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final c = BackgroundController()
      ..backgroundTasks = {'count': 4, 'state': 'running'};
    addTearDown(c.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: BackgroundTaskNotice(controller: c)),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open-background-tasks')));
    await tester.pumpAndSettle();
    expect(find.text('暂未收到具体任务名称'), findsOneWidget);
    expect(find.text('正在运行 · 4 项'), findsOneWidget);
    c.backgroundTasks = {'count': 0, 'state': 'none', 'tasks': []};
    c.refresh();
    await tester.pumpAndSettle();
    expect(find.text('当前没有后台任务'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });
}
