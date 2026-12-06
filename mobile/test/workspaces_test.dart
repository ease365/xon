import 'package:xon/data.dart';
import 'package:xon/main.dart';
import 'package:xon/workspace_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/workspace_api.dart';

void main() {
  testWidgets('a folder from another paired computer cannot be registered', (
    tester,
  ) async {
    final api = WorkspaceApi(), c = controller(api);
    addTearDown(c.dispose);
    await c.restore();
    await openEditor(tester, c);
    c.identity = ServerIdentity(
      Uri.parse('https://192.168.0.2:8765'),
      'B' * 64,
      token: 'another',
    );
    await tester.tap(find.byKey(const ValueKey('workspace-save')));
    await tester.pumpAndSettle();
    expect(api.requests, isEmpty);
    expect(find.text('电脑连接已切换，请在项目列表中确认。'), findsOneWidget);
  });

  testWidgets(
    'existing selection fills both fields, independent display name does not change folder',
    (tester) async {
      final api = WorkspaceApi(), c = controller(api);
      addTearDown(c.dispose);
      await c.restore();
      await openEditor(tester, c);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('workspace-name')))
            .controller!
            .text,
        'test',
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('workspace-folder:/home/test/existing')),
      );
      await tester.tap(
        find.byKey(const ValueKey('workspace-folder:/home/test/existing')),
      );
      await tester.pumpAndSettle();
      final name = find.byKey(const ValueKey('workspace-name'));
      await tester.ensureVisible(name);
      expect(tester.widget<TextField>(name).controller!.text, 'existing');
      await tester.enterText(name, '股票 / 分析');
      expect(api.requests, isEmpty);
      await tester.tap(find.byKey(const ValueKey('workspace-save')));
      await tester.pumpAndSettle();
      expect(api.requests.single['path'], '/home/test/existing');
      expect(api.requests.single['name'], '股票 / 分析');
      expect(api.requests.single['create'], false);
      expect(api.requests.single.containsKey('ensure'), isFalse);
      expect(api.folderRequests, isEmpty);
      expect(c.workspaceId, api.requests.single['id']);
      expect(find.byType(WorkspaceScreen), findsNothing);
    },
  );

  testWidgets(
    'creating a folder selects it without entering it and saves only its project',
    (tester) async {
      final api = WorkspaceApi(), c = controller(api);
      addTearDown(c.dispose);
      await c.restore();
      await openEditor(tester, c);
      expect(find.byType(TextField), findsOneWidget);
      expect(find.byTooltip('输入路径'), findsNothing);
      await openCreateFolder(tester);
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText).last)
            .focusNode
            .hasFocus,
        isTrue,
      );
      await submitFolderName(tester, ' notes-app ');
      expect(api.folderRequests.single, {
        'parent': '/home/test',
        'name': 'notes-app',
      });
      expect(api.existing, contains('/home/test/notes-app'));
      expect(api.requests, isEmpty);
      expect(c.workspaceId, isNull);
      expect(find.text('当前浏览：/home/test'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('workspace-folder:/home/test/notes-app')),
        findsOneWidget,
      );
      final path = tester.widget<Text>(
        find.byKey(const ValueKey('workspace-selected-folder')),
      );
      expect(path.data, '/home/test/notes-app');
      expect(path.textSpan, isNull);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('workspace-name')))
            .controller!
            .text,
        'notes-app',
      );
      await tester.tap(find.byKey(const ValueKey('workspace-save')));
      await tester.pumpAndSettle();
      expect(api.folderRequests, hasLength(1));
      expect(api.requests.single, {
        'id': api.requests.single['id'],
        'name': 'notes-app',
        'path': '/home/test/notes-app',
        'create': false,
      });
      expect(c.workspaceId, api.requests.single['id']);
    },
  );

  testWidgets(
    'duplicate stays in the dialog and leaving an unsaved project keeps a created folder',
    (tester) async {
      final api = WorkspaceApi(), c = controller(api);
      addTearDown(c.dispose);
      await c.restore();
      await openEditor(tester, c);
      await tester.enterText(
        find.byKey(const ValueKey('workspace-name')),
        '保留名称',
      );
      await openCreateFolder(tester);
      await submitFolderName(tester, 'existing');
      expect(find.textContaining('同名文件或文件夹已存在'), findsOneWidget);
      await submitFolderName(tester, 'draft');
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('保留名称'), findsOneWidget);
      Navigator.of(tester.element(find.byType(WorkspaceScreen))).pop();
      await tester.pumpAndSettle();
      expect(api.existing, contains('/home/test/draft'));
      expect(api.requests, isEmpty);
    },
  );

  testWidgets(
    'closing a dialog with an unknown result refreshes the parent without changing its project selection',
    (tester) async {
      final api = WorkspaceApi()..loseFolderResponse = true,
          c = controller(api);
      addTearDown(c.dispose);
      await c.restore();
      await openEditor(tester, c);
      await openCreateFolder(tester);
      await submitFolderName(tester, 'recover');
      expect(find.textContaining('尚未确认创建结果'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('当前浏览：/home/test'), findsOneWidget);
      expect(find.text('/home/test'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('workspace-folder:/home/test/recover')),
        findsOneWidget,
      );
      expect(api.folderRequests, hasLength(1));
      expect(api.requests, isEmpty);
    },
  );

  testWidgets(
    'unknown registration response retries the same request without another folder creation',
    (tester) async {
      final api = WorkspaceApi()..loseResponse = true, c = controller(api);
      addTearDown(c.dispose);
      await c.restore();
      await openEditor(tester, c);
      await openCreateFolder(tester);
      await submitFolderName(tester, 'app');
      await tester.tap(find.byKey(const ValueKey('workspace-save')));
      await tester.pumpAndSettle();
      expect(find.text('重试并核对结果'), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('workspace-name')))
            .enabled,
        false,
      );
      expect(
        tester.widget<PopScope>(find.byType(PopScope).first).canPop,
        false,
      );
      await tester.tap(find.byKey(const ValueKey('workspace-save')));
      await tester.pumpAndSettle();
      expect(api.requests, hasLength(2));
      expect(api.requests.first, api.requests.last);
      expect(api.workspaces, hasLength(1));
      expect(api.folderRequests, hasLength(1));
    },
  );

  testWidgets(
    'folder dialog fits a small large-text screen above the keyboard',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.7;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      addTearDown(tester.view.resetViewInsets);
      final api = WorkspaceApi(), c = controller(api);
      addTearDown(c.dispose);
      await c.restore();
      await openEditor(tester, c);
      await openCreateFolder(tester);
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('workspace-confirm-folder')).hitTestable(),
        findsOneWidget,
      );
    },
  );

  testWidgets('older Servers still register existing folders', (tester) async {
    final api = WorkspaceApi()..directoryCreation = false, c = controller(api);
    addTearDown(c.dispose);
    await c.restore();
    await openEditor(tester, c);
    expect(find.byKey(const ValueKey('workspace-new-folder')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('workspace-save')));
    await tester.pumpAndSettle();
    expect(api.requests.single['path'], '/home/test');
    expect(api.folderRequests, isEmpty);
  });

  testWidgets(
    'project menu has one unified entry and keeps existing project selection',
    (tester) async {
      final api = WorkspaceApi(), c = controller(api);
      addTearDown(c.dispose);
      await c.restore();
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pumpAndSettle();
      tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('管理项目'));
      await tester.pumpAndSettle();
      expect(find.text('新建项目'), findsOneWidget);
      expect(find.text('添加已有项目'), findsNothing);
      expect(api.requests, isEmpty);
    },
  );
}
