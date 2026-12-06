import 'package:xon/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/agents.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native Agent gate, Codex create, TRAE selection and isolated drafts',
    (tester) async {
      // Memory-only pairing/cache and fake Server. No production Server, model or speech traffic.
      final backend = AgentsBackend();
      final controller = agentController(backend);
      try {
        await controller.restore();
        await tester.pumpWidget(XonApp(controller: controller));
        await tester.pumpAndSettle();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 300)),
        );
        await tester.pumpAndSettle();
        for (final raw in tester.renderObjectList<RenderImage>(
          find.byType(RawImage),
        )) {
          expect(raw.image, isNotNull);
        }
        expect(find.text('选择 Agent'), findsOneWidget);
        expect(find.text('Claude Code'), findsOneWidget);
        expect(find.text('Codex'), findsOneWidget);
        expect(find.text('OpenCode'), findsOneWidget);
        expect(find.text('Pi'), findsOneWidget);
        expect(find.text('TRAE'), findsOneWidget);
        expect(find.byKey(const ValueKey('pi-agent-logo')), findsOneWidget);
        expect(
          tester
              .widgetList<Image>(find.byType(Image))
              .map((i) => (i.image as AssetImage).assetName)
              .toSet(),
          {
            'assets/agents/claude.png',
            'assets/agents/codex.png',
            'assets/agents/opencode.png',
            'assets/agents/trae.png',
          },
        );
        expect(find.byKey(const ValueKey('message-composer')), findsNothing);
        // ignore: avoid_print
        print('XON_SCOPE_LOGOS_PAINTED');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 8)),
        );
        await tester.tap(find.text('Codex'));
        await tester.pumpAndSettle();
        expect(controller.selectedAgent, 'codex');
        expect(controller.workspaces.map((w) => w['id']), ['codex-project']);
        expect(
          controller.conversations.every((c) => c['provider'] == 'codex'),
          isTrue,
        );
        await controller.newConversation('codex-project');
        controller.setDraft('独立的 Codex 草稿');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('header-connection')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Agent：Codex'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('关闭 Agent 选择'), findsOneWidget);
        expect(find.byTooltip('当前 Agent'), findsOneWidget);
        if (const bool.fromEnvironment('XON_CAPTURE_AGENT_PICKER')) {
          // ignore: avoid_print
          print('XON_AGENT_PICKER_SHEET_READY');
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(seconds: 5)),
          );
        }
        await tester.tap(find.text('OpenCode'));
        await tester.pumpAndSettle();
        expect(controller.selectedAgent, 'opencode');
        expect(controller.workspaces.map((w) => w['id']), ['opencode-project']);
        expect(controller.draft, isEmpty);
        expect(controller.approvalModesAvailable, isFalse);
        await tester.tap(find.byKey(const ValueKey('header-connection')));
        await tester.pumpAndSettle();
        expect(find.text('Agent：OpenCode'), findsOneWidget);
        // ignore: avoid_print
        print('XON_AGENT_CONNECTION_VISIBLE');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 8)),
        );
        await tester.tap(find.byTooltip('关闭主机连接'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('header-connection')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Agent：OpenCode'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Pi'));
        await tester.tap(find.text('Pi'));
        await tester.pumpAndSettle();
        expect(controller.selectedAgent, 'pi');
        expect(controller.workspaces.map((w) => w['id']), ['pi-project']);
        expect(controller.approvalModesAvailable, isFalse);
        await tester.tap(find.byKey(const ValueKey('header-connection')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Agent：Pi'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('TRAE'));
        await tester.tap(find.text('TRAE'));
        await tester.pumpAndSettle();
        expect(controller.selectedAgent, 'trae');
        expect(controller.agentName, 'TRAE');
        expect(controller.workspaces.map((w) => w['id']), ['trae-project']);
        expect(controller.approvalModesAvailable, isFalse);
        expect(controller.modelSelectionAvailable, isFalse);
        await controller.newConversation('trae-project');
        controller.setDraft('独立的 TRAE 草稿');
        await tester.pumpAndSettle();
        await controller.selectAgent('codex');
        await controller.newConversation('codex-project');
        expect(controller.draft, '独立的 Codex 草稿');
        expect(await controller.send(), isTrue);
        expect(backend.created.single['provider'], 'codex');
        expect(backend.calls.any((c) => c.endsWith('/cancel')), isFalse);
        expect(tester.takeException(), isNull);
        // ignore: avoid_print
        print('XON_MULTI_AGENT_NATIVE_VERIFIED');
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    },
  );
}
