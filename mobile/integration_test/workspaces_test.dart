import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:xon/main.dart';

import '../test/support/workspace_api.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('create a project folder from the Android sidebar', (
    tester,
  ) async {
    final api = WorkspaceApi(), c = controller(api);
    try {
      await c.restore();
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pumpAndSettle();
      tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('sidebar-new-project')));
      await tester.pumpAndSettle();
      await openCreateFolder(tester);
      await submitFolderName(tester, 'notes-app');

      expect(api.existing, contains('/home/test/notes-app'));
      expect(api.requests, isEmpty);
      expect(find.text('当前浏览：/home/test'), findsOneWidget);
      expect(find.text('/home/test/notes-app'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('workspace-save')));
      await tester.pumpAndSettle();
      expect(api.requests.single['path'], '/home/test/notes-app');
      expect(api.requests.single['create'], isFalse);
      expect(api.folderRequests, hasLength(1));
      expect(c.workspaceId, api.requests.single['id']);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
    }
  });
}
