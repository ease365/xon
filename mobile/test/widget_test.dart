import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xon/controller.dart';

import 'support/memory.dart';
import 'support/chat_presentation.dart' show presentationIdentity;

import 'package:xon/main.dart';
import 'package:xon/screens.dart';
import 'package:xon/task_status.dart';

void main() {
  testWidgets(
    'long reply ends with one completion status without a duplicate fixed strip',
    (tester) async {
      tester.view.physicalSize = const Size(393, 873);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = ChatController(
        cache: MemoryCache(),
        identities: MemoryIdentity(),
      )..identity = presentationIdentity;
      addTearDown(c.dispose);
      c.conversationId = 'long';
      c.runs = [
        {
          'id': 'r1',
          'status': 'completed',
          'createdAt': '2026-10-20T00:00:00Z',
          'endedAt': '2026-10-20T00:01:23Z',
        },
      ];
      c.messages = [
        {'id': 'u1', 'runId': 'r1', 'role': 'user', 'text': '检查项目'},
        {'id': 'a1', 'runId': 'r1', 'role': 'assistant', 'text': '检查结果。' * 600},
      ];
      await tester.pumpWidget(XonApp(controller: c));
      final strip = find.byType(RunStatusBar);
      await tester.scrollUntilVisible(
        strip,
        600,
        maxScrolls: 80,
        scrollable: find
            .descendant(
              of: find.byType(ListView).first,
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(strip, findsOneWidget);
      expect(tester.widget<RunStatusBar>(strip).compact, isFalse);
      expect(
        find.descendant(of: strip, matching: find.text('已完成 · 用时 1分23秒')),
        findsOneWidget,
      );
      expect(
        tester.getBottomLeft(strip).dy,
        lessThan(
          tester.getTopLeft(find.byKey(const ValueKey('message-composer'))).dy,
        ),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'composer starts with assist and exposes all three modes before a chat',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c =
          ChatController(cache: MemoryCache(), identities: MemoryIdentity())
            ..identity = presentationIdentity
            ..approvalModesAvailable = true
            ..connection.setStateForTesting(online: true);
      addTearDown(c.dispose);
      await tester.pumpWidget(XonApp(controller: c));
      expect(find.byTooltip('当前对话权限：帮我审批'), findsOneWidget);
      await tester.tap(find.byTooltip('当前对话权限：帮我审批'));
      await tester.pumpAndSettle();
      expect(find.text('请求审批'), findsOneWidget);
      expect(find.text('完全访问权限'), findsOneWidget);
      await tester.tap(find.text('完全访问权限'));
      await tester.pumpAndSettle();
      expect(c.approvalMode, 'full');
      expect(find.byTooltip('当前对话权限：完全访问权限'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'conversation permission displays its rule and requires an explicit choice',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      String? selected;
      int once = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: InteractionCard(
                interaction: {
                  'id': 'a1',
                  'kind': 'approval',
                  'toolName': 'Bash',
                  'input': {'command': 'npm test'},
                  'permissionOptions': [
                    {'id': 'rule-id', 'label': 'Bash(npm test *)'},
                  ],
                },
                onRespond: (_, allow, [answers]) async {
                  once++;
                },
                onRemember: (_, id) async {
                  selected = id;
                },
              ),
            ),
          ),
        ),
      );
      expect(find.text('Bash(npm test *)'), findsOneWidget);
      expect(selected, isNull);
      expect(once, 0);
      await tester.tap(find.text('允许并在当前对话记住'));
      await tester.pump();
      expect(selected, 'rule-id');
      expect(once, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'recent conversations are grouped by project and open the selected conversation',
    (tester) async {
      final cache = MemoryCache();
      final c = ChatController(cache: cache, identities: MemoryIdentity());
      c.identity = presentationIdentity;
      addTearDown(c.dispose);
      c.workspaces = [
        {'id': 'a', 'name': 'Alpha'},
        {'id': 'b', 'name': 'Beta'},
      ];
      c.conversations = [
        {
          'id': 'a-old',
          'workspaceId': 'a',
          'title': 'Alpha old',
          'updatedAt': '2026-01-01',
        },
        {
          'id': 'b-new',
          'workspaceId': 'b',
          'title': 'Beta recent',
          'updatedAt': '2026-02-01',
        },
        {
          'id': 'a-new',
          'workspaceId': 'a',
          'title': 'Alpha recent',
          'updatedAt': '2026-03-01',
        },
      ];
      await cache.write('${presentationIdentity.fingerprint}:snapshot:b-new', {
        'conversation': {'id': 'b-new', 'workspaceId': 'b'},
        'messages': [],
        'interactions': [],
        'toolEvents': [],
        'runs': [],
        'seq': 0,
      });
      await tester.pumpWidget(XonApp(controller: c));
      tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
      await tester.pumpAndSettle();
      final alpha = find.widgetWithText(ExpansionTile, 'Alpha');
      final beta = find.widgetWithText(ExpansionTile, 'Beta');
      expect(
        find.descendant(of: alpha, matching: find.text('Alpha recent')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: alpha, matching: find.text('Alpha old')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: alpha, matching: find.text('Beta recent')),
        findsNothing,
      );
      expect(
        find.descendant(of: beta, matching: find.text('Beta recent')),
        findsOneWidget,
      );
      expect(
        tester.getTopLeft(find.text('Alpha recent')).dy,
        lessThan(tester.getTopLeft(find.text('Alpha old')).dy),
      );
      await tester.ensureVisible(find.text('Beta recent'));
      await tester.tap(find.text('Beta recent'));
      await tester.pumpAndSettle();
      expect(c.conversationId, 'b-new');
      expect(c.workspaceId, 'b');
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'onboarding shows connection and settings without chat controls',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = ChatController(
        cache: MemoryCache(),
        identities: MemoryIdentity(),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(XonApp(controller: controller));
      expect(find.text('今天想做点什么？'), findsOneWidget);
      expect(find.text('连接开发主机'), findsOneWidget);
      expect(
        tester
            .getCenter(
              find.ancestor(
                of: find.text('连接开发主机'),
                matching: find.byWidgetPredicate(
                  (widget) => widget is FilledButton,
                ),
              ),
            )
            .dx,
        closeTo(195, 1),
      );
      expect(find.text('尚未配对'), findsOneWidget);
      expect(find.byKey(const ValueKey('message-composer')), findsNothing);
      expect(find.byTooltip('新对话'), findsNothing);
      expect(find.byTooltip('选择项目'), findsNothing);
      tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('sidebar-settings')), findsOneWidget);
      expect(find.byKey(const ValueKey('sidebar-new-project')), findsNothing);
      expect(
        find.byKey(const ValueKey('sidebar-new-conversation')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('sidebar-settings')));
      await tester.pumpAndSettle();
      expect(find.text('版本未知'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('permission card sends one explicit approval', (tester) async {
    bool? approved;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: InteractionCard(
            interaction: {
              'id': 'i1',
              'kind': 'approval',
              'toolName': 'Bash',
              'input': {'command': 'npm test'},
            },
            onRespond: (_, allow, [answers]) async {
              approved = allow;
            },
          ),
        ),
      ),
    );
    expect(find.text('npm test'), findsOneWidget);
    await tester.tap(find.text('允许本次'));
    await tester.pump();
    expect(approved, true);
    expect(tester.takeException(), isNull);
  });
  testWidgets('a structured question must be answered before submission', (
    tester,
  ) async {
    Map<String, String>? submitted;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: InteractionCard(
            interaction: {
              'id': 'q1',
              'kind': 'question',
              'input': {
                'questions': [
                  {
                    'question': '选择颜色',
                    'options': [
                      {'label': '红色'},
                      {'label': '蓝色'},
                    ],
                  },
                ],
              },
            },
            onRespond: (_, allow, [answers]) async {
              submitted = answers;
            },
          ),
        ),
      ),
    );
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '提交回答'))
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('蓝色'));
    await tester.pump();
    await tester.tap(find.text('提交回答'));
    await tester.pump();
    expect(submitted, {'选择颜色': '蓝色'});
  });
}
