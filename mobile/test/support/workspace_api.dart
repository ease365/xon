import 'dart:async';

import 'package:xon/controller.dart';
import 'package:xon/data.dart';
import 'package:xon/main.dart';
import 'package:xon/workspace_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'memory.dart';

class WorkspaceApi implements ServerApi {
  final workspaces = <Json>[], requests = <Json>[];
  final existing = <String>{'/', '/home', '/home/test', '/home/test/existing'};
  final gates = <String, Completer<Json>>{};
  bool loseResponse = false, changePath = false, supported = true;
  Json plan(String path) {
    if (!path.startsWith('/')) throw ApiFailure('invalid_directory');
    var prefix = path;
    final missing = <String>[];
    while (!existing.contains(prefix)) {
      final parts = prefix.split('/');
      missing.insert(0, parts.removeLast());
      prefix = parts.join('/');
      if (prefix.isEmpty) prefix = '/';
    }
    return {
      'path': path,
      'existingPath': prefix,
      'missingSegments': missing,
      'exists': missing.isEmpty,
      'planKey': '$path:${missing.length}',
      'directory': {
        'path': prefix,
        'parent': prefix == '/' ? null : '/home',
        'directories': prefix == '/home/test'
            ? [
                {'name': 'existing', 'path': '/home/test/existing'},
              ]
            : <Json>[],
      },
    };
  }

  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (path == '/v1/host') {
      return {
        'capabilities': {
          'workspaceManagement': true,
          'workspacePathPlanning': supported,
        },
      };
    }
    if (path == '/v1/conversations') return {'conversations': <Json>[]};
    if (path == '/v1/workspaces' && method == 'GET') {
      return {'workspaces': List.of(workspaces)};
    }
    if (path.startsWith('/v1/workspace-path')) {
      final selected = Uri.parse(path).queryParameters['path'] ?? '/home/test';
      if (gates.containsKey(selected)) return gates[selected]!.future;
      return plan(selected);
    }
    if (path == '/v1/workspaces' && method == 'POST') {
      requests.add(Map.of(body!));
      if (changePath) {
        changePath = false;
        existing.add(body['path'] as String);
        throw ApiFailure('workspace_path_changed');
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

Future<void> editPath(WidgetTester tester, String path) async {
  await tester.tap(find.byTooltip('输入路径'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byKey(const ValueKey('workspace-path')), path);
  await tester.pump(const Duration(milliseconds: 351));
  await tester.pumpAndSettle();
}
