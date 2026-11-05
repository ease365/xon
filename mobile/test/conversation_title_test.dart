import 'dart:async';

import 'package:xon/data.dart';
import 'package:xon/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/conversation_api.dart' show create;
import 'support/memory.dart';

import 'support/title_api.dart';

void main() {
  testWidgets(
    'title event updates header/cache; stale titles and other-conversation notices preserve the selected run',
    (tester) async {
      final api = TitleApi(), c = create(api, MemoryCache());
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      await tester.pumpWidget(XonApp(controller: c));
      api.stream.add({
        'type': 'conversation.title_changed',
        'conversationId': 'c1',
        'runId': 'r-c1',
        'seq': 1,
        'payload': {
          'title': '聊天布局优化',
          'titleRevision': 1,
          'titleSource': 'generated',
        },
      });
      await tester.pump(const Duration(milliseconds: 250));
      expect(c.title, '聊天布局优化');
      expect(find.text('聊天布局优化'), findsOneWidget);
      expect(c.activeRun, isNull);
      expect(c.messages.single['text'], '回复 c1');
      expect(
        (await c.cache.read(
          '${'A' * 64}:conversations',
        ) as List).first['title'],
        '聊天布局优化',
      );
      api.snapshotSeq = 1;
      api.snapshotOverride = {
        'id': 'c1',
        'workspaceId': 'project',
        'title': '旧缓存',
        'titleRevision': 0,
      };
      await tester.runAsync(() => c.select('c1'));
      expect(c.title, '聊天布局优化');
      api.stream.add({
        'type': 'conversation.title_notice',
        'conversation': {'id': 'c2', 'title': '另一个标题', 'titleRevision': 2},
      });
      await tester.pump();
      expect(c.title, '聊天布局优化');
      expect(c.conversations.last['title'], '另一个标题');
      expect(c.runs, isEmpty);
    },
  );

  testWidgets(
    'manual rename supports lost-response retry and conflict refresh without disconnecting chat',
    (tester) async {
      final api = TitleApi(), c = create(api, MemoryCache());
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      api.loseReply = true;
      await expectLater(
        c.renameConversation('c1', '  自定义名称  ', 0),
        throwsA(isA<TimeoutException>()),
      );
      expect(c.title, '对话一');
      expect(c.online, true);
      await tester.runAsync(() => c.renameConversation('c1', '自定义名称', 0));
      expect(c.title, '自定义名称');
      expect(c.conversations.first['titleRevision'], 1);
      api.conversations.first['title'] = '其他设备的新名称';
      api.conversations.first['titleRevision'] = 2;
      api.conflict = true;
      await expectLater(
        c.renameConversation('c1', '过期编辑', 1),
        throwsA(isA<ApiFailure>()),
      );
      expect(c.title, '其他设备的新名称');
      expect(c.online, true);
      expect(c.renamingConversationId, isNull);
    },
  );

  testWidgets(
    'sidebar and current conversation menu rename; cancel/blank do not save and old Servers keep chatting',
    (tester) async {
      tester.view.physicalSize = const Size(393, 873);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final api = TitleApi(), c = create(api, MemoryCache());
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      await tester.pumpWidget(XonApp(controller: c));
      tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
      await tester.pumpAndSettle();
      await tester.longPress(
        find.byKey(const ValueKey('sidebar-conversation:c1')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('重命名对话'));
      await tester.pumpAndSettle();
      final input = find.byKey(const ValueKey('conversation-title-input'));
      await tester.enterText(input, '   ');
      await tester.tap(find.text('保存'));
      await tester.pump();
      expect(find.text('请输入 1–80 个字符的名称'), findsOneWidget);
      expect(api.renames, isEmpty);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(api.renames, isEmpty);
      tester.state<ScaffoldState>(find.byType(Scaffold).first).closeDrawer();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('对话操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重命名对话'));
      await tester.pumpAndSettle();
      await tester.enterText(input, '我的项目讨论');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(c.title, '我的项目讨论');
      expect(find.text('对话已重命名'), findsOneWidget);
      c.conversationTitles = false;
      await expectLater(
        c.renameConversation('c1', '不支持', 1),
        throwsA(isA<ApiFailure>()),
      );
      expect(c.online, true);
    },
  );

  testWidgets(
    'new conversations request automatic titles only with Server support',
    (tester) async {
      for (final supported in [true, false]) {
        final api = TitleApi()..supported = supported;
        final c = create(api, MemoryCache());
        addTearDown(c.dispose);
        await tester.runAsync(c.restore);
        await tester.runAsync(c.newConversation);
        c.setDraft('第一条问题');
        expect(await tester.runAsync(c.send), true);
        expect(api.creations.single['title'], '第一条问题');
        expect(api.creations.single['autoTitle'], supported ? true : isNull);
      }
    },
  );

  testWidgets(
    'opening sidebar refreshes missed titles without rewriting unchanged or deleted conversations',
    (tester) async {
      final api = TitleApi(), c = create(api, MemoryCache());
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      var notifications = 0;
      c.addListener(() => notifications++);
      await c.refreshConversationTitles();
      expect(notifications, 0);
      api.conversations.last['title'] = '后台完成后生成';
      api.conversations.last['titleRevision'] = 1;
      await c.refreshConversationTitles();
      expect(notifications, 1);
      expect(c.conversations.last['title'], '后台完成后生成');
      expect(c.title, '对话一');
      c.conversations.removeLast();
      await c.refreshConversationTitles();
      expect(c.conversations.length, 1);
    },
  );
}
