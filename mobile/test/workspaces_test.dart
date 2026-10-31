import 'dart:async';

import 'package:xon/data.dart';
import 'package:xon/main.dart';
import 'package:xon/workspace_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/workspace_api.dart';

void main() {
  testWidgets('a preview from another paired computer cannot be submitted', (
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
      expect(api.requests.single['ensure'], true);
      expect(c.workspaceId, api.requests.single['id']);
      expect(find.byType(WorkspaceScreen), findsNothing);
    },
  );

  testWidgets(
    'missing suffix is highlighted only after inspection; nested path and custom display name are submitted independently',
    (tester) async {
      final api = WorkspaceApi(), c = controller(api);
      addTearDown(c.dispose);
      await c.restore();
      await openEditor(tester, c);
      await editPath(tester, '/home/test/new/nested/app');
      final preview =
          tester
                  .widget<Text>(
                    find.byKey(const ValueKey('workspace-path-preview')),
                  )
                  .textSpan!
              as TextSpan;
      expect((preview.children!.first as TextSpan).text, '/home/test/');
      expect((preview.children!.last as TextSpan).text, 'new/nested/app');
      expect(
        (preview.children!.last as TextSpan).style!.backgroundColor,
        isNotNull,
      );
      expect(find.text('高亮部分将新建（3 级文件夹）'), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('workspace-name')))
            .controller!
            .text,
        'app',
      );
      expect(api.requests, isEmpty);
      await tester.enterText(
        find.byKey(const ValueKey('workspace-name')),
        '我的应用',
      );
      await tester.tap(find.byKey(const ValueKey('workspace-save')));
      await tester.pumpAndSettle();
      expect(api.requests.single['path'], '/home/test/new/nested/app');
      expect(api.requests.single['create'], true);
      expect(api.requests.single['planKey'], '/home/test/new/nested/app:3');
    },
  );

  testWidgets(
    'late path previews cannot replace current input and invalid paths are not treated as missing',
    (tester) async {
      final api = WorkspaceApi(), c = controller(api);
      addTearDown(c.dispose);
      await c.restore();
      await openEditor(tester, c);
      final gate = api.gates['/home/test/new/slow'] = Completer<Json>();
      await tester.tap(find.byTooltip('输入路径'));
      await tester.pumpAndSettle();
      final field = find.byKey(const ValueKey('workspace-path'));
      await tester.enterText(field, '/home/test/new/slow');
      await tester.pump(const Duration(milliseconds: 351));
      await tester.enterText(field, '/home/test/existing');
      await tester.pump(const Duration(milliseconds: 351));
      await tester.pumpAndSettle();
      gate.complete(api.plan('/home/test/new/slow'));
      await tester.pumpAndSettle();
      expect(find.text('将使用已有文件夹，原文件保持不变'), findsOneWidget);
      expect(
        tester.widget<TextField>(field).controller!.text,
        '/home/test/existing',
      );
      await tester.enterText(field, 'relative/path');
      await tester.pump(const Duration(milliseconds: 351));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('workspace-path-preview')),
        findsNothing,
      );
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('workspace-save')))
            .onPressed,
        isNull,
      );
      expect(api.requests, isEmpty);
    },
  );

  testWidgets(
    'unknown response retries the exact same request and prevents editing or leaving',
    (tester) async {
      final api = WorkspaceApi()..loseResponse = true, c = controller(api);
      addTearDown(c.dispose);
      await c.restore();
      await openEditor(tester, c);
      await editPath(tester, '/home/test/new/app');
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
    },
  );

  testWidgets(
    'a changed path refreshes the preview and requires a second explicit confirmation',
    (tester) async {
      final api = WorkspaceApi()..changePath = true, c = controller(api);
      addTearDown(c.dispose);
      await c.restore();
      await openEditor(tester, c);
      await editPath(tester, '/home/test/new/app');
      await tester.tap(find.byKey(const ValueKey('workspace-save')));
      await tester.pumpAndSettle();
      expect(api.requests, hasLength(1));
      expect(find.text('将使用已有文件夹，原文件保持不变'), findsOneWidget);
      expect(find.textContaining('文件夹状态发生变化'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('workspace-save')));
      await tester.pumpAndSettle();
      expect(api.requests.last['create'], false);
      expect(api.requests.last['id'], isNot(api.requests.first['id']));
    },
  );

  testWidgets(
    'path editing explicitly takes focus from name and can reopen after keyboard dismissal',
    (tester) async {
      final api = WorkspaceApi(), c = controller(api);
      addTearDown(c.dispose);
      await c.restore();
      await openEditor(tester, c);
      await tester.enterText(
        find.byKey(const ValueKey('workspace-name')),
        '保留名称',
      );
      tester.testTextInput.hide();
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.byTooltip('输入路径'));
        await tester.pumpAndSettle();
        final editable = find.descendant(
          of: find.byKey(const ValueKey('workspace-path')),
          matching: find.byType(EditableText),
        );
        expect(tester.widget<EditableText>(editable).focusNode.hasFocus, true);
        expect(tester.testTextInput.isVisible, true);
        await tester.tap(find.text('收起编辑'));
        await tester.pumpAndSettle();
        expect(tester.testTextInput.isVisible, false);
      }
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('workspace-name')))
            .controller!
            .text,
        '保留名称',
      );
    },
  );

  testWidgets(
    'small large-text form scrolls above keyboard and old Servers show an update requirement',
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
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byTooltip('输入路径'),
        120,
        scrollable: find
            .descendant(
              of: find.byType(WorkspaceScreen),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('workspace-save')).hitTestable(),
        findsOneWidget,
      );
      Navigator.of(tester.element(find.byType(WorkspaceScreen))).pop();
      await tester.pumpAndSettle();
      c.workspacePathPlanning = false;
      tester.view.viewInsets = const FakeViewPadding();
      await openEditor(tester, c);
      expect(find.textContaining('请更新电脑端服务'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('workspace-save')))
            .onPressed,
        isNull,
      );
    },
  );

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
