import 'package:xon/controller.dart';
import 'package:xon/data.dart';
import 'package:xon/main.dart';
import 'package:xon/answer_markdown.dart';
import 'package:xon/screens.dart';
import 'package:xon/workspace_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory.dart';
import 'support/workspace_api.dart'
    as workspace_test
    show WorkspaceApi, controller;

class SidebarController extends ChatController {
  int newChats = 0;
  String? selected;
  DateTime clock = DateTime(2026, 10, 22, 21, 30);
  SidebarController()
    : super(cache: MemoryCache(), identities: MemoryIdentity());
  @override
  DateTime get serverNow => clock;
  @override
  Future<void> select(
    String id, {
    bool afterSubmit = false,
    bool preserveDialogue = false,
  }) async {
    selected = conversationId = id;
    notifyListeners();
  }

  @override
  Future<void> newConversation([String? workspace]) async => newChats++;
  void refresh() => notifyListeners();
}

SidebarController setup() => SidebarController()
  ..identity = ServerIdentity(Uri.parse('https://192.168.0.103:8765'), 'A' * 64)
  ..connection.setStateForTesting(online: true)
  ..workspaceManagement = true
  ..workspaceId = 'p1'
  ..conversationId = 'c1'
  ..workspaces = [
    {'id': 'p2', 'name': 'Other'},
    {'id': 'p1', 'name': 'Stock'},
    {'id': 'empty', 'name': 'Empty'},
  ]
  ..conversations = [
    {
      'id': 'c3',
      'workspaceId': 'p1',
      'title': '较早的提问',
      'updatedAt': DateTime(2026, 10, 21, 10).toIso8601String(),
    },
    {
      'id': 'c2',
      'workspaceId': 'p2',
      'title': '另一个项目的对话',
      'updatedAt': DateTime(2026, 10, 22, 20).toIso8601String(),
    },
    {
      'id': 'c1',
      'workspaceId': 'p1',
      'title': '当前对话',
      'updatedAt': DateTime(2026, 10, 22, 21).toIso8601String(),
    },
  ];

Future<void> open(WidgetTester tester) async {
  tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'new project shortcut opens the existing create form without creating a folder or changing the conversation',
    (tester) async {
      final api = workspace_test.WorkspaceApi();
      final c = workspace_test.controller(api);
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pumpAndSettle();
      final originalConversation = c.conversationId;
      await open(tester);
      await tester.tap(find.byKey(const ValueKey('sidebar-new-project')));
      await tester.pumpAndSettle();
      expect(find.byType(WorkspaceScreen), findsOneWidget);
      expect(find.text('选择项目'), findsNothing);
      expect(find.byKey(const ValueKey('workspace-name')), findsOneWidget);
      expect(api.requests, isEmpty);
      Navigator.of(tester.element(find.byType(WorkspaceScreen))).pop();
      await tester.pumpAndSettle();
      expect(c.conversationId, originalConversation);
      expect(api.requests, isEmpty);
      expect(tester.testTextInput.isVisible, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'new project shortcut keeps offline, unsupported Server and sending guards',
    (tester) async {
      final c = setup();
      addTearDown(c.dispose);
      await tester.pumpWidget(XonApp(controller: c));
      await open(tester);
      final shortcut = find.byKey(const ValueKey('sidebar-new-project'));
      for (final state in ['offline', 'unsupported', 'sending', 'ready']) {
        c.connection.setStateForTesting(online: state != 'offline');
        c.workspaceManagement = state != 'unsupported';
        c.sending = state == 'sending';
        c.refresh();
        await tester.pump();
        expect(
          tester.widget<IconButton>(shortcut).onPressed == null,
          state != 'ready',
        );
      }
      expect(find.byType(WorkspaceScreen), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'opening and closing use mirrored intermediate frames without rebuilding the answer, including after midnight',
    (tester) async {
      tester.view.physicalSize = const Size(390, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = setup();
      addTearDown(c.dispose);
      c.messages = [
        {
          'id': 'a1',
          'runId': 'r1',
          'role': 'assistant',
          'text': '## 标题\n\n```sh\necho test\n```\n\n| A | B |\n| --- | --- |\n| value | another |',
        },
      ];
      await tester.pumpWidget(XonApp(controller: c));
      final answer = tester.widget<AnswerMarkdown>(find.byType(AnswerMarkdown));
      for (var i = 0; i < 2; i++) {
        if (i == 1) c.clock = DateTime(2026, 10, 23, 0, 1);
        await tester.tap(find.byType(DrawerButton));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        final width = tester.getSize(find.byType(Drawer)).width;
        final opening = tester.getRect(find.byType(Drawer)).right;
        expect(opening, greaterThan(0));
        expect(opening, lessThan(width));
        expect(
          identical(
            tester.widget<AnswerMarkdown>(find.byType(AnswerMarkdown)),
            answer,
          ),
          isTrue,
        );
        await tester.pumpAndSettle();
        if (i == 1) expect(find.text('昨天 21:00'), findsOneWidget);
        await tester.tap(find.byTooltip('收起侧边栏'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        final closing = tester.getRect(find.byType(Drawer)).right;
        expect(closing, greaterThan(0));
        expect(closing, lessThan(width));
        expect(width - closing, closeTo(opening, 3));
        await tester.pumpAndSettle();
        expect(
          identical(
            tester.widget<AnswerMarkdown>(find.byType(AnswerMarkdown)),
            answer,
          ),
          isTrue,
        );
      }
      expect(tester.takeException(), isNull);
    },
  );
  test('conversation dates use local calendar boundaries and omit missing timestamps', () {
    final now = DateTime(2026, 10, 22, 0, 5);
    expect(
      conversationRecency(DateTime(2026, 10, 22, 0, 1).toIso8601String(), now),
      '今天 00:01',
    );
    expect(
      conversationRecency(
        DateTime(2026, 10, 21, 23, 59).toIso8601String(),
        now,
      ),
      '昨天 23:59',
    );
    expect(
      conversationRecency(DateTime(2026, 10, 5).toIso8601String(), now),
      '10月5日',
    );
    expect(
      conversationRecency(DateTime(2025, 12, 31).toIso8601String(), now),
      '2025年12月31日',
    );
    expect(
      conversationRecency(DateTime(2026, 10, 23).toIso8601String(), now),
      '10月23日',
    );
    expect(conversationRecency(null, now), isNull);
    expect(conversationRecency('invalid', now), isNull);
  });

  testWidgets(
    'sidebar retains project and question ordering, selection and empty registered projects',
    (tester) async {
      tester.view.physicalSize = const Size(390, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = setup();
      addTearDown(c.dispose);
      await tester.pumpWidget(XonApp(controller: c));
      await open(tester);
      final current = find.byKey(const ValueKey('sidebar-conversation:c1'));
      final older = find.byKey(const ValueKey('sidebar-conversation:c3'));
      expect(tester.widget<ListTile>(current).selected, isTrue);
      expect(tester.widget<ListTile>(older).selected, isFalse);
      expect(
        tester.getTopLeft(current).dy,
        lessThan(tester.getTopLeft(older).dy),
      );
      expect(
        tester
            .getTopLeft(find.byKey(const PageStorageKey('recent-project:p1')))
            .dy,
        lessThan(
          tester
              .getTopLeft(find.byKey(const PageStorageKey('recent-project:p2')))
              .dy,
        ),
      );
      expect(find.text('今天 21:00'), findsOneWidget);
      expect(find.text('昨天 10:00'), findsOneWidget);
      expect(find.text('Empty'), findsOneWidget);
      expect(find.text('暂无对话'), findsOneWidget);
      final footer = find.byKey(const ValueKey('sidebar-connection'));
      expect(
        find.descendant(of: footer, matching: find.text('192.168.0.103')),
        findsOneWidget,
      );
      c.connection.setStateForTesting(online: false);
      c.connection.setStateForTesting(failed: true);
      c.refresh();
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: footer, matching: find.text('连接失败')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('sidebar-conversation:c1')),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('收起侧边栏'));
      await tester.pumpAndSettle();
      c.clock = DateTime(2026, 10, 23, 0, 1);
      await open(tester);
      expect(find.text('昨天 21:00'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'narrow large-text sidebar scrolls, keeps footer visible and remembers project folding across updates',
    (tester) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.7;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final c = setup();
      addTearDown(c.dispose);
      c.workspaces.firstWhere((w) => w['id'] == 'p1')['name'] =
          '很长的项目名称用于检查侧边栏窄屏布局';
      c.conversations.addAll([
        for (var i = 0; i < 20; i++)
          {
            'id': 'long-$i',
            'workspaceId': 'p1',
            'title': '很长的提问标题需要保持两行而不是挤在项目菜单旁边 $i',
          },
      ]);
      await tester.pumpWidget(XonApp(controller: c));
      await open(tester);
      expect(tester.getSize(find.byType(Drawer)).width, closeTo(272, .1));
      await tester.tap(find.byKey(const ValueKey('project-chevron:p1')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('sidebar-conversation:c1')),
        findsNothing,
      );
      c.conversations = c.conversations.map(Json.of).toList();
      c.refresh();
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('sidebar-conversation:c1')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('project-chevron:p1')));
      await tester.pumpAndSettle();
      final list = find.descendant(
        of: find.byType(Drawer),
        matching: find.byType(ListView),
      );
      final footer = find.byKey(const ValueKey('sidebar-connection'));
      final footerPosition = tester.getTopLeft(footer);
      await tester.drag(list, const Offset(0, -350));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(footer), footerPosition);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'manage projects, select conversation and new conversation retain original navigation',
    (tester) async {
      final c = setup();
      addTearDown(c.dispose);
      await tester.pumpWidget(XonApp(controller: c));
      await open(tester);
      await tester.tap(find.byTooltip('管理项目'));
      await tester.pumpAndSettle();
      expect(find.text('新建项目'), findsOneWidget);
      expect(find.text('添加已有项目'), findsNothing);
      await tester.runAsync(() => tester.binding.handlePopRoute());
      await tester.pumpAndSettle();
      await open(tester);
      await tester.tap(find.byKey(const ValueKey('sidebar-conversation:c3')));
      await tester.pumpAndSettle();
      expect(c.selected, 'c3');
      expect(
        tester.state<ScaffoldState>(find.byType(Scaffold).first).isDrawerOpen,
        isFalse,
      );
      await open(tester);
      await tester.tap(find.byKey(const ValueKey('sidebar-new-conversation')));
      await tester.pumpAndSettle();
      expect(c.newChats, 1);
      expect(
        tester.state<ScaffoldState>(find.byType(Scaffold).first).isDrawerOpen,
        isFalse,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
