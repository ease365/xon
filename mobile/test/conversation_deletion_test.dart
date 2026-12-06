import 'dart:async';

import 'package:xon/data.dart';
import 'package:xon/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory.dart';

import 'support/conversation_api.dart';

void main() {
  testWidgets(
    'deleting a previously selected conversation cancels its delayed cache writes',
    (tester) async {
      final api = DeletionApi(), cache = MemoryCache();
      final c = create(api, cache);
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      await tester.runAsync(() => c.select('c2'));
      c.setDraft('旧会话草稿');
      api.stream.add({
        'type': 'message.delta',
        'seq': 1,
        'runId': 'r-c2',
        'payload': {'messageId': 'new', 'text': '进度'},
      });
      await tester.pump();
      await tester.runAsync(() => c.select('c1'));
      await tester.runAsync(() => c.deleteConversation('c2'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(c.conversationId, 'c1');
      expect(c.messages.single['text'], '回复 c1');
      expect(await cache.read('${'A' * 64}:snapshot:c2'), isNull);
      expect(await cache.read('${'A' * 64}:draft:c2'), isNull);
    },
  );

  testWidgets(
    'deleting the current conversation clears only its cached data and ignores late events',
    (tester) async {
      final api = DeletionApi(), cache = MemoryCache();
      final c = create(api, cache);
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      final prefix = 'A' * 64;
      await cache.write('$prefix:pending:c1', {'test': true});
      await cache.write('$prefix:draft:c1', '草稿');
      await cache.write('$prefix:snapshot:c2', {'preserved': true});
      c.setDraft('待清除草稿');
      await tester.runAsync(() => c.deleteConversation('c1'));
      expect(c.conversationId, isNull);
      expect(c.workspaceId, 'project');
      expect(c.messages, isEmpty);
      expect(c.reasoning, isEmpty);
      expect(c.draft, isEmpty);
      expect(c.conversations.map((c) => c['id']), ['c2']);
      for (final kind in ['snapshot', 'pending', 'draft']) {
        expect(await cache.read('$prefix:$kind:c1'), isNull);
      }
      expect(await cache.read('$prefix:snapshot:c2'), {'preserved': true});
      api.stream.add({
        'type': 'message.delta',
        'seq': 1,
        'runId': 'r-c1',
        'payload': {'messageId': 'late', 'text': '迟到'},
      });
      await tester.pump();
      expect(c.messages, isEmpty);
      expect(c.deletingConversationId, isNull);
    },
  );

  testWidgets(
    'active, pending, offline and old Server states reject deletion without losing messages',
    (tester) async {
      final api = DeletionApi(), cache = MemoryCache();
      final c = create(api, cache);
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      c.runs = [
        {'id': 'r1', 'status': 'running'},
      ];
      await expectLater(c.deleteConversation('c1'), throwsA(isA<ApiFailure>()));
      c.runs = [];
      c.pending = {'clientRequestId': 'pending'};
      await expectLater(c.deleteConversation('c1'), throwsA(isA<ApiFailure>()));
      c.pending = null;
      c.connection.setStateForTesting(online: false);
      await expectLater(c.deleteConversation('c1'), throwsA(isA<ApiFailure>()));
      c.connection.setStateForTesting(online: true);
      c.conversationDeletion = false;
      await expectLater(c.deleteConversation('c1'), throwsA(isA<ApiFailure>()));
      expect(api.deletes, isEmpty);
      c.conversationDeletion = true;
      api.busy = true;
      await expectLater(c.deleteConversation('c2'), throwsA(isA<ApiFailure>()));
      expect(c.conversations.length, 2);
      expect(c.conversationId, 'c1');
      expect(c.messages, isNotEmpty);
      expect(c.deletingConversationId, isNull);
    },
  );

  testWidgets(
    'a lost deletion response preserves the view and retry reconciles idempotently',
    (tester) async {
      final api = DeletionApi(), cache = MemoryCache();
      final c = create(api, cache);
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      api.loseReply = true;
      await expectLater(
        c.deleteConversation('c1'),
        throwsA(isA<TimeoutException>()),
      );
      expect(c.conversationId, 'c1');
      expect(c.messages, isNotEmpty);
      await tester.runAsync(() => c.deleteConversation('c1'));
      expect(api.deletes, ['c1', 'c1']);
      expect(c.conversationId, isNull);
    },
  );

  testWidgets(
    'reconnection removes a conversation deleted elsewhere and its stale snapshot',
    (tester) async {
      final api = DeletionApi(), cache = MemoryCache();
      final c = create(api, cache);
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      api.conversations.removeWhere((c) => c['id'] == 'c1');
      await tester.runAsync(c.reconnect);
      expect(c.conversationId, 'c2');
      expect(await cache.read('${'A' * 64}:snapshot:c1'), isNull);
      expect(c.messages.single['text'], '回复 c2');
    },
  );

  testWidgets(
    'sidebar deletion requires confirmation and cancel sends no request',
    (tester) async {
      tester.view.physicalSize = const Size(393, 873);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final api = DeletionApi(), cache = MemoryCache();
      final c = create(api, cache);
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      await tester.pumpWidget(XonApp(controller: c));
      tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
      await tester.pumpAndSettle();
      await tester.longPress(
        find.byKey(const ValueKey('sidebar-conversation:c1')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除对话'));
      await tester.pumpAndSettle();
      expect(find.textContaining('项目文件和 Agent 原生记录会保留'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(api.deletes, isEmpty);
      await tester.longPress(
        find.descendant(of: find.byType(Drawer), matching: find.text('对话一')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除对话'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(api.deletes, ['c1']);
      expect(find.text('对话一'), findsNothing);
      expect(find.text('对话二'), findsOneWidget);
    },
  );
}
