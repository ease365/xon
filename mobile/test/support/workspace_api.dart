import 'dart:async';

import 'package:xon/controller.dart';
import 'package:xon/data.dart';
import 'package:xon/main.dart';
import 'package:xon/workspace_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'memory.dart';

class WorkspaceApi implements ServerApi {
  final workspaces = <Json>[], requests = <Json>[], folderRequests = <Json>[];
  final existing = <String>{'/', '/home', '/home/test', '/home/test/existing'};
  bool loseResponse = false,
      loseFolderResponse = false,
      directoryCreation = true;

  String parentOf(String path) => path.substring(0, path.lastIndexOf('/'));

  Json listing(String path) {
    if (!existing.contains(path)) throw ApiFailure('directory_not_found');
    return {
      'path': path,
      'parent': path == '/'
          ? null
          : (parentOf(path).isEmpty ? '/' : parentOf(path)),
      'directories': [
        for (final child in existing)
          if (child != '/' && parentOf(child) == (path == '/' ? '' : path))
            {'name': child.split('/').last, 'path': child},
      ],
    };
  }

  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (path == '/v1/host') {
      return {
        'capabilities': {
          'workspaceManagement': true,
          'directoryCreation': directoryCreation,
        },
      };
    }
    if (path == '/v1/conversations') return {'conversations': <Json>[]};
    if (path == '/v1/workspaces' && method == 'GET') {
      return {'workspaces': List.of(workspaces)};
    }
    if (Uri.parse(path).path == '/v1/directories' && method == 'GET') {
      return listing(Uri.parse(path).queryParameters['path'] ?? '/home/test');
    }
    if (path == '/v1/directories' && method == 'POST') {
      folderRequests.add(Map.of(body!));
      final parent = body['parent'] as String, name = body['name'] as String;
      final child = parent == '/' ? '/$name' : '$parent/$name';
      if (!existing.add(child)) throw ApiFailure('directory_exists');
      if (loseFolderResponse) {
        loseFolderResponse = false;
        throw TimeoutException('Lost folder response');
      }
      return {'name': name, 'path': child};
    }
    if (path == '/v1/workspaces' && method == 'POST') {
      requests.add(Map.of(body!));
      if (!existing.contains(body['path'])) {
        throw ApiFailure('directory_not_found');
      }
      final previous = workspaces
          .where((w) => w['id'] == body['id'])
          .firstOrNull;
      final workspace =
          previous ??
          {'id': body['id'], 'name': body['name'], 'path': body['path']};
      if (previous == null) workspaces.add(workspace);
      if (loseResponse) {
        loseResponse = false;
        throw TimeoutException('Lost response');
      }
      return {'workspace': workspace};
    }
    throw StateError('Unexpected request: $method $path');
  }

  @override
  Stream<Json> events(String conversationId, int afterSeq) =>
      const Stream.empty();
  @override
  void close() {}
}

ChatController controller(WorkspaceApi api) => ChatController(
  cache: MemoryCache(),
  identities: MemoryIdentity()
    ..value = ServerIdentity(
      Uri.parse('https://192.168.0.1:8765'),
      'A' * 64,
      token: 'test',
    ),
  apiFactory: (_) => api,
);

Future<void> openEditor(WidgetTester tester, ChatController c) async {
  await tester.pumpWidget(XonApp(controller: c));
  await tester.pumpAndSettle();
  final navigator = tester.state<NavigatorState>(find.byType(Navigator).first);
  unawaited(
    navigator.push(
      MaterialPageRoute<void>(builder: (_) => WorkspaceScreen(controller: c)),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> openCreateFolder(WidgetTester tester) async {
  final button = find.byKey(const ValueKey('workspace-new-folder'));
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
}

Future<void> submitFolderName(WidgetTester tester, String name) async {
  await tester.enterText(
    find.byKey(const ValueKey('workspace-folder-name')),
    name,
  );
  await tester.tap(find.byKey(const ValueKey('workspace-confirm-folder')));
  await tester.pumpAndSettle();
}
