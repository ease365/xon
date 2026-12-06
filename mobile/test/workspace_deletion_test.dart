import 'dart:async';

import 'package:xon/data.dart';
import 'package:xon/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/server_api.dart' show Api, create;

class DeleteWorkspaceApi extends Api {
  final projects = <Json>[
    {'id': 'project', 'name': 'Project', 'path': '/home/test/project'},
    {'id': 'other', 'name': 'Other', 'path': '/home/test/other'},
  ];
  final chats = <Json>[
    {'id': 'c1', 'workspaceId': 'project', 'title': 'Delete me'},
    {'id': 'c2', 'workspaceId': 'other', 'title': 'Keep me'},
  ];
  int deletions = 0;
  bool lose = false;
  Completer<void>? gate;
  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (path == '/v1/host') {
      return {
        'capabilities': {
          'workspaceManagement': true,
          'workspaceDeletion': true,
        },
      };
    }
    if (path == '/v1/workspaces') {
      return {'workspaces': projects.map(Json.of).toList()};
    }
    if (path == '/v1/conversations') {
      return {'conversations': chats.map(Json.of).toList()};
    }
    if (method == 'DELETE' && path == '/v1/workspaces/project') {
      deletions++;
      await gate?.future;
      projects.removeWhere((w) => w['id'] == 'project');
      chats.removeWhere((c) => c['workspaceId'] == 'project');
      if (lose) {
        lose = false;
        throw TimeoutException('lost');
      }
      return {
        'deleted': true,
        'conversationIds': ['c1'],
      };
    }
    return super.request(method, path, body);
  }
}

void main() {
  test('project deletion clears its conversations/cache and keeps other project; a lost response can retry', () async {
    final api = DeleteWorkspaceApi(), c = create(api);
    addTearDown(c.dispose);
    await c.restore();
    final prefix = c.identity!.fingerprint;
    await c.cache.write('$prefix:draft:c1', 'draft');
    await c.cache.write('$prefix:pending:c1', {'test': true});
    api.lose = true;
    await expectLater(
      c.deleteWorkspace('project'),
      throwsA(isA<TimeoutException>()),
    );
    expect(c.workspaces.length, 2);
    expect(c.online, true);
    await c.deleteWorkspace('project');
    expect(c.workspaces.single['id'], 'other');
    expect(c.conversations.single['id'], 'c2');
    expect(c.workspaceId, 'other');
    expect(c.conversationId, isNull);
    for (final kind in ['snapshot', 'draft', 'pending']) {
      expect(await c.cache.read('$prefix:$kind:c1'), isNull);
    }
    expect(c.deletingWorkspaceId, isNull);
  });
  test('pending/current tasks block deletion; late acknowledgement cannot change forgotten pairing', () async {
    final api = DeleteWorkspaceApi(), c = create(api);
    addTearDown(c.dispose);
    await c.restore();
    c.runs = [
      {'id': 'r', 'status': 'running'},
    ];
    await expectLater(c.deleteWorkspace('project'), throwsA(isA<ApiFailure>()));
    expect(api.deletions, 0);
    c.runs = [];
    api.gate = Completer<void>();
    final deletion = c.deleteWorkspace('project');
    await c.removeComputer(c.identity!.fingerprint);
    api.gate!.complete();
    await deletion;
    expect(c.identity, isNull);
    expect(c.workspaces, isEmpty);
    expect(c.deletingWorkspaceId, isNull);
  });
  testWidgets(
    'project picker requires explicit confirmation and makes file preservation clear',
    (tester) async {
      final api = DeleteWorkspaceApi(), c = create(api);
      addTearDown(c.dispose);
      await c.restore();
      await tester.pumpWidget(XonApp(controller: c));
      Future<void> openDelete() async {
        await tester.tap(find.byKey(const ValueKey('header-project-control')));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('项目操作').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('删除项目'));
        await tester.pumpAndSettle();
      }

      await openDelete();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.textContaining('电脑上的文件夹、源码和 Agent 原生历史将保留'), findsOneWidget);
      expect(api.deletions, 0);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(api.deletions, 0);
      await openDelete();
      await tester.tap(find.text('删除项目'));
      await tester.pumpAndSettle();
      expect(api.deletions, 1);
      expect(c.workspaces.single['id'], 'other');
      expect(tester.takeException(), isNull);
    },
  );
}
