import 'package:xon/main.dart';
import 'package:xon/connection_diagnostics.dart';
import 'package:xon/data.dart';
import 'package:xon/execution_process.dart';
import 'package:xon/file_changes.dart';
import 'package:xon/features/chat/presentation/chat_sidebar.dart';
import 'package:xon/settings_screens.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/chat_presentation.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native chat regions retain draft, collapse and bottom sheets with isolated data',
    (tester) async {
      final installedVersion = await readInstalledAppVersion();
      expect(installedVersion, matches(RegExp(r'^.+\+[0-9]+$')));
      const projectName = '示例项目：核对窄屏上的长项目名称和连接状态';
      Future<void> preview(String stage) async {
        if (!const bool.fromEnvironment('XON_CAPTURE_UI')) return;
        // ignore: avoid_print
        print('XON_CHAT_LAYOUT_$stage');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 5)),
        );
      }

      // No identity store, socket, model or speech provider is connected by this fixture.
      final c =
          PresentationController(
              diagnostics: ConnectionDiagnostics(appVersion: installedVersion),
            )
            ..identity = ServerIdentity(
              Uri.parse('https://127.0.0.1:1'),
              'A' * 64,
            )
            ..conversationId = 'demo'
            ..workspaceId = 'demo-project'
            ..workspaces = [
              {'id': 'demo-project', 'name': projectName},
            ]
            ..conversations = [
              {
                'id': 'demo',
                'workspaceId': 'demo-project',
                'title': '验证阅读交互与窄屏上的长对话标题',
              },
            ]
            ..messages = [
              {'id': 'q', 'runId': 'r', 'role': 'user', 'text': '展示代码与表格'},
              {
                'id': 'a',
                'runId': 'r',
                'role': 'assistant',
                'text': '验证用的独立回答。\n\n```bash\nprintf "hello"\n```\n\n|项目|结果|\n|---|---|\n|界面拆分|已验证|',
              },
            ]
            ..runs = [
              {
                'id': 'r',
                'status': 'completed',
                'fileChanges': {
                  'state': 'available',
                  'total': 1,
                  'added': 0,
                  'modified': 1,
                  'deleted': 0,
                  'files': [
                    {'kind': 'modified', 'path': 'demo/example.dart'},
                  ],
                },
              },
            ];
      c.executionLoaded.add('r');
      c.executionEvents['r'] = [
        {
          'seq': 1,
          'runId': 'r',
          'type': 'model.request',
          'payload': {'callId': 'demo-call', 'model': 'demo', 'body': '演示请求'},
        },
        {
          'seq': 2,
          'runId': 'r',
          'type': 'model.response',
          'payload': {'callId': 'demo-call', 'body': '演示返回'},
        },
      ];
      try {
        await tester.pumpWidget(XonApp(controller: c));
        await tester.pumpAndSettle();
        for (final key in ['header-project-control', 'header-connection']) {
          final size = tester.getSize(find.byKey(ValueKey(key)));
          expect(size.width, greaterThanOrEqualTo(48));
          expect(size.height, closeTo(36, 1));
        }
        if (const bool.fromEnvironment('XON_CAPTURE_UI')) {
          final originalTitle = c.conversations.single['title'];
          c.conversations.single['title'] = '整理登录模块';
          c.workspaces.single['name'] = 'stock';
          c.connection.setStateForTesting(online: true);
          c.refresh();
          await tester.pumpAndSettle();
          await preview('HEADER_SHORT');
          c.connection.setStateForTesting(online: false);
          c.connection.setStateForTesting(failed: true);
          c.refresh();
          await tester.pumpAndSettle();
          await preview('HEADER_FAILED');
          c.conversations.single['title'] = originalTitle;
          c.workspaces.single['name'] = projectName;
          c.connection.setStateForTesting(failed: false);
          c.refresh();
          await tester.pumpAndSettle();
        }
        await preview('CHAT');
        final input = find.descendant(
          of: find.byKey(const ValueKey('message-composer')),
          matching: find.byType(TextField),
        );
        await tester.tap(input);
        for (
          var attempt = 0;
          attempt < 40 && tester.view.viewInsets.bottom == 0;
          attempt++
        ) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.pumpAndSettle();
        expect(tester.view.viewInsets.bottom, greaterThan(0));
        await tester.enterText(input, '独立验证草稿');
        await tester.pumpAndSettle();
        expect(c.draft, '独立验证草稿');
        await preview('KEYBOARD');
        FocusManager.instance.primaryFocus?.unfocus();
        await SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('conversation-actions')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('收起全部回答'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('question-index-heading')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('assistant-text:a')), findsNothing);
        expect(find.byType(ExecutionProcessButton), findsNothing);
        await tester.tap(find.byKey(const ValueKey('expand-question:r')));
        await tester.pumpAndSettle();
        final originalChanges = c.runs.single['fileChanges'];
        c.runs.single['fileChanges'] = {
          'state': 'available',
          'total': 0,
          'files': [],
        };
        c.refresh();
        await tester.pumpAndSettle();
        expect(find.byType(FileChangesSummary), findsNothing);
        expect(find.text('未检测到文件变化'), findsNothing);
        // ignore: avoid_print
        print('XON_EMPTY_FILE_SUMMARY_HIDDEN');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 5)),
        );
        c.runs.single['fileChanges'] = originalChanges;
        c.refresh();
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byType(ExecutionProcessButton));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(ExecutionProcessButton));
        await tester.pumpAndSettle();
        expect(find.byType(ExecutionProcessSheet), findsOneWidget);
        Navigator.of(tester.element(find.byType(ExecutionProcessSheet))).pop();
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byType(FileChangesSummary));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(FileChangesSummary).hitTestable());
        await tester.pumpAndSettle();
        final filePath = find.byKey(
          const PageStorageKey('file-change-text:r:demo/example.dart'),
        );
        expect(
          tester.widget<SelectableText>(filePath).data,
          'demo/example.dart',
        );
        Navigator.of(tester.element(find.byType(FileChangesDetails))).pop();
        await tester.pumpAndSettle();
        tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
        await tester.pumpAndSettle();
        expect(find.byType(ChatSidebar), findsOneWidget);
        expect(find.text(projectName), findsWidgets);
        await tester.tap(find.byKey(const ValueKey('sidebar-settings')));
        await tester.pumpAndSettle();
        expect(find.text(installedVersion!), findsOneWidget);
        await preview('SETTINGS');
        Navigator.of(tester.element(find.byType(AppSettingsScreen))).pop();
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(input).controller!.text, '独立验证草稿');
        expect(tester.takeException(), isNull);
        // ignore: avoid_print
        print('XON_CHAT_REGIONS_NATIVE_VERIFIED');
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        c.dispose();
      }
    },
  );
}
