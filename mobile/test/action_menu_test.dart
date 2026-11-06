import 'dart:async';

import 'package:xon/action_menu.dart';
import 'package:xon/data.dart';
import 'package:xon/main.dart';
import 'package:xon/features/chat/presentation/chat_timeline.dart';
import 'package:xon/features/chat/presentation/chat_palette.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/chat_presentation.dart' show setup;
import 'support/server_api.dart' show Api, create;

class RenameWorkspaceApi extends Api {
  String name = 'Project';
  final renames = <Json>[];
  Completer<Json>? delayedListing;
  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (path == '/v1/host') {
      return {
        'capabilities': {
          'workspaceRenaming': true,
          'workspaceDeletion': true,
          'conversationTitles': true,
          'conversationDeletion': true,
        },
      };
    }
    if (path == '/v1/workspaces') {
      if (delayedListing != null) return delayedListing!.future;
      return {
        'workspaces': [
          {'id': 'project', 'name': name, 'path': '/home/test/project'},
        ],
      };
    }
    if (path == '/v1/workspaces/project' && method == 'PATCH') {
      renames.add(Json.of(body!));
      if (name != body['previousName'] && name != body['name']) {
        throw ApiFailure('workspace_name_changed');
      }
      name = body['name'] as String;
      return {
        'workspace': {
          'id': 'project',
          'name': name,
          'path': '/home/test/project',
        },
      };
    }
    return super.request(method, path, body);
  }
}

void main() {
  testWidgets(
    'dragging the conversation through an open menu scrolls immediately and dismisses only the menu',
    (tester) async {
      final c = setup()
        ..messages = [
          for (var i = 0; i < 30; i++) ...[
            {
              'id': 'user-$i',
              'runId': 'run-$i',
              'role': 'user',
              'text': '第 $i 个问题',
            },
            {
              'id': 'answer-$i',
              'runId': 'run-$i',
              'role': 'assistant',
              'text': '用于验证滚动的回答。' * 12,
            },
          ],
        ];
      addTearDown(c.dispose);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pumpAndSettle();
      final timeline = find.byType(ChatTimeline);
      final position = tester
          .state<ScrollableState>(
            find
                .descendant(of: timeline, matching: find.byType(Scrollable))
                .first,
          )
          .position;
      final bounds = tester.getRect(timeline);
      final start = Offset(bounds.left + 12, bounds.center.dy);
      await tester.tap(find.byTooltip('对话操作'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('action-menu-surface')), findsOneWidget);
      final before = position.pixels;
      await tester.dragFrom(start, const Offset(0, -140));
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(before + 50));
      expect(find.byKey(const ValueKey('action-menu-surface')), findsNothing);
      final after = position.pixels;
      await tester.tap(find.byTooltip('对话操作'));
      await tester.pumpAndSettle();
      await tester.dragFrom(start, const Offset(0, 120));
      await tester.pumpAndSettle();
      expect(position.pixels, lessThan(after - 30));
      expect(c.conversationId, 'c1');
      await tester.tap(find.byTooltip('对话操作'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('action-menu-surface')), findsNothing);
      expect(timeline, findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'menu scales and fades as one surface with constant layout, then dismisses without an action',
    (tester) async {
      final c = setup();
      addTearDown(c.dispose);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.tap(find.byTooltip('对话操作'));
      await tester.pump();
      final scale = find.byKey(const ValueKey('action-menu-scale'));
      final surface = find.byKey(const ValueKey('action-menu-surface'));
      final initial = tester.widget<ScaleTransition>(scale).scale.value;
      final size = tester.getSize(surface);
      expect(initial, lessThan(1));
      expect(find.text('Claude Code 会话 ID'), findsOneWidget);
      expect(find.byType(PopupMenuItem<String>), findsNWidgets(6));
      expect(find.text('语音记录'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 80));
      final middle = tester.widget<ScaleTransition>(scale).scale.value;
      expect(middle, greaterThan(initial));
      expect(middle, lessThan(1));
      expect(tester.getSize(surface), size);
      expect(
        find.descendant(of: surface, matching: find.byType(FadeTransition)),
        findsNothing,
      );
      await tester.pumpAndSettle();
      expect(tester.widget<ScaleTransition>(scale).scale.value, 1);
      await tester.tapAt(const Offset(5, 450));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(scale, findsOneWidget);
      await tester.pumpAndSettle();
      expect(surface, findsNothing);
      expect(c.conversationId, 'c1');
    },
  );

  testWidgets(
    'menu stays within a narrow large-text screen and honors reduced motion',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.7;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      String? selected;
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: Scaffold(
            bottomNavigationBar: ActionMenuButton(
              tooltip: '底部菜单',
              items: () => [
                actionMenuItem('edit', '编辑一个较长名称的项目', Icons.edit_outlined),
                actionMenuItem(
                  'delete',
                  '删除项目',
                  Icons.delete_outline,
                  destructive: true,
                ),
              ],
              onSelected: (value) => selected = value,
            ),
          ),
        ),
      );
      await tester.tap(find.byTooltip('底部菜单'));
      await tester.pump();
      await tester.pump();
      final scale = tester.widget<ScaleTransition>(
        find.byKey(const ValueKey('action-menu-scale')),
      );
      expect(scale.scale.value, 1);
      final bounds = tester.getRect(
        find.byKey(const ValueKey('action-menu-surface')),
      );
      expect(bounds.left, greaterThanOrEqualTo(8));
      expect(bounds.right, lessThanOrEqualTo(312));
      expect(bounds.top, greaterThanOrEqualTo(8));
      expect(bounds.bottom, lessThanOrEqualTo(632));
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('编辑一个较长名称的项目'));
      await tester.pumpAndSettle();
      expect(selected, 'edit');
    },
  );

  testWidgets(
    'Claude ID uses the provider value, can copy it and clears when the conversation changes',
    (tester) async {
      final c = setup()
        ..conversations = [
          {
            'id': 'c1',
            'title': 'Test',
            'providerSessionId': 'claude-native-id',
          },
        ];
      addTearDown(c.dispose);
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.pumpWidget(XonApp(controller: c));
      await tester.tap(find.byTooltip('对话操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Claude Code 会话 ID'));
      await tester.pumpAndSettle();
      expect(find.text('claude-native-id'), findsOneWidget);
      await tester.tap(find.text('复制 ID'));
      await tester.pumpAndSettle();
      expect(copied, 'claude-native-id');
      c.conversationId = 'c2';
      c.refresh();
      await tester.pumpAndSettle();
      expect(find.text('claude-native-id'), findsNothing);
      expect(find.text('复制 ID'), findsNothing);
    },
  );

  testWidgets('unbound conversation shows no invented Claude ID', (
    tester,
  ) async {
    final c = setup();
    addTearDown(c.dispose);
    await tester.pumpWidget(XonApp(controller: c));
    await tester.tap(find.byTooltip('对话操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Claude Code 会话 ID'));
    await tester.pumpAndSettle();
    expect(find.textContaining('尚未生成 Claude Code 会话 ID'), findsOneWidget);
    expect(find.text('复制 ID'), findsNothing);
  });

  testWidgets(
    'sidebar long presses separate project and conversation actions; editing only changes display name',
    (tester) async {
      final api = RenameWorkspaceApi(), c = create(api);
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      c.draft = 'keep draft';
      await tester.pumpWidget(XonApp(controller: c));
      tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(Drawer),
          matching: find.byIcon(Icons.more_horiz),
        ),
        findsNothing,
      );
      expect(find.byIcon(Icons.chevron_left_rounded), findsOneWidget);
      await tester.longPress(
        find.descendant(
          of: find.byType(Drawer),
          matching: find.text('Project'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('编辑项目'), findsOneWidget);
      expect(find.text('删除项目'), findsOneWidget);
      expect(find.text('重命名对话'), findsNothing);
      await tester.tap(find.text('编辑项目'));
      await tester.pumpAndSettle();
      expect(find.text('/home/test/project'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('workspace-name-input')),
        '股票分析',
      );
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(api.renames.single, {'name': '股票分析', 'previousName': 'Project'});
      expect(c.workspaces.single['path'], '/home/test/project');
      expect(c.conversationId, 'c1');
      expect(c.draft, 'keep draft');
      await tester.longPress(
        find.byKey(const ValueKey('sidebar-conversation:c1')),
      );
      await tester.pumpAndSettle();
      expect(find.text('重命名对话'), findsOneWidget);
      expect(find.text('删除对话'), findsOneWidget);
      expect(find.text('编辑项目'), findsNothing);
      final deleteText = tester.widget<Text>(find.text('删除对话'));
      expect(deleteText.style!.color, dangerText);
      final deleteItem = find.widgetWithText(PopupMenuItem<String>, '删除对话');
      final deleteIcon = find.descendant(
        of: deleteItem,
        matching: find.byType(Icon),
      );
      expect(tester.widget<Icon>(deleteIcon).color, destructiveColor);
    },
  );

  test('late workspace listing cannot undo a successful rename; stale names refresh and fail explicitly', () async {
    final api = RenameWorkspaceApi(), c = create(api);
    addTearDown(c.dispose);
    await c.restore();
    api.delayedListing = Completer<Json>();
    final listing = c.refreshWorkspaces();
    await c.renameWorkspace('project', 'New', 'Project');
    api.delayedListing!.complete({
      'workspaces': [
        {'id': 'project', 'name': 'Old', 'path': '/home/test/project'},
      ],
    });
    await listing;
    expect(c.workspaces.single['name'], 'New');
    api.delayedListing = null;
    api.name = 'Other device';
    await expectLater(
      c.renameWorkspace('project', 'Another', 'New'),
      throwsA(isA<ApiFailure>()),
    );
    expect(c.workspaces.single['name'], 'Other device');
    expect(c.renamingWorkspaceId, isNull);
    expect(
      await c.cache.read('${c.identity!.fingerprint}:workspaces'),
      c.workspaces,
    );
  });

  test('provider ID synchronizes from a bound event and snapshot into conversation cache', () async {
    final api = Api(), c = create(api);
    addTearDown(c.dispose);
    await c.restore();
    api.stream.add({
      'conversationId': 'c1',
      'seq': 1,
      'type': 'session.bound',
      'runId': 'r',
      'payload': {'sessionId': 'native-real-id'},
    });
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(c.conversations.single['providerSessionId'], 'native-real-id');
    final cached =
        await c.cache.read('${c.identity!.fingerprint}:snapshot:c1') as Json;
    expect(
      (cached['conversation'] as Json)['providerSessionId'],
      'native-real-id',
    );
  });
}
