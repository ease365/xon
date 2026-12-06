import 'dart:async';

import 'package:xon/data.dart';
import 'package:xon/features/chat/presentation/agent_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/agents.dart';
import 'support/memory.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final (provider, name) in [('pi', 'Pi'), ('trae', 'TRAE')]) {
    test(
      '$name selection persists and keeps drafts, projects and manual approvals separate',
      () async {
        final backend = AgentsBackend(), cache = MemoryCache();
        final c = agentController(backend, cache: cache);
        await c.restore();
        await c.selectAgent('codex');
        await c.newConversation('codex-project');
        c.setDraft('Codex draft');
        await c.selectAgent(provider);
        expect(c.agentName, name);
        expect(c.workspaces.map((w) => w['id']), ['$provider-project']);
        expect(c.approvalModesAvailable, isFalse);
        expect(c.modelSelectionAvailable, provider != 'trae');
        expect(c.titleSuggestions, isFalse);
        await c.newConversation('$provider-project');
        expect(c.draft, isEmpty);
        c.setDraft('$name draft');
        await c.foreground(false);
        c.dispose();
        final restored = agentController(backend, cache: cache);
        addTearDown(restored.dispose);
        await restored.restore();
        expect(restored.selectedAgent, provider);
        await restored.newConversation('$provider-project');
        expect(restored.draft, '$name draft');
        expect(await restored.send(), isTrue);
        expect(backend.created.single['provider'], provider);
        if (provider == 'trae') {
          expect(
            backend.calls,
            isNot(contains('GET /v1/models?provider=trae')),
          );
        }
        expect(restored.approvalMode, 'ask');
        expect(backend.created.single.containsKey('approvalMode'), isFalse);
      },
    );
  }
  test('new host requires Agent before loading projects; choice filters history and freezes provider on create', () async {
    final backend = AgentsBackend();
    final controller = agentController(backend);
    addTearDown(controller.dispose);
    await controller.restore();
    expect(controller.agentSelectionRequired, isTrue);
    expect(backend.calls, isNot(contains('GET /v1/workspaces')));
    expect(await controller.send(), isFalse);
    await controller.selectAgent('codex');
    expect(controller.agentSelectionRequired, isFalse);
    expect(
      controller.conversations.every((c) => c['provider'] == 'codex'),
      isTrue,
    );
    expect(controller.titleSuggestions, isFalse);
    await controller.newConversation('codex-project');
    controller.setDraft('Create Codex conversation');
    expect(await controller.send(), isTrue);
    expect(backend.created.single['provider'], 'codex');
    expect(backend.created.single['approvalMode'], 'assist');
    expect(backend.calls.any((c) => c.endsWith('/cancel')), isFalse);
  });
  test('Agent draft and model caches remain separate and selection survives restore', () async {
    final backend = AgentsBackend(), cache = MemoryCache();
    final c = agentController(backend, cache: cache);
    await c.restore();
    await c.selectAgent('codex');
    await c.newConversation(c.workspaces.first['id'] as String);
    c.setDraft('Codex draft');
    await c.selectAgent('opencode');
    await c.newConversation(c.workspaces.first['id'] as String);
    expect(c.draft, isEmpty);
    expect(c.approvalModesAvailable, isFalse);
    c.setDraft('OpenCode draft');
    await c.selectAgent('codex');
    await c.newConversation(c.workspaces.first['id'] as String);
    expect(c.draft, 'Codex draft');
    expect(backend.calls.any((c) => c.endsWith('/cancel')), isFalse);
    c.dispose();
    final restored = agentController(backend, cache: cache);
    addTearDown(restored.dispose);
    await restored.restore();
    expect(restored.selectedAgent, 'codex');
    expect(restored.agentSelectionRequired, isFalse);
    expect(
      restored.conversations.every((c) => c['provider'] == 'codex'),
      isTrue,
    );
  });
  test('late model response cannot overwrite another Agent catalog; unresolved sends block switching', () async {
    final backend = AgentsBackend();
    final controller = agentController(backend);
    addTearDown(controller.dispose);
    await controller.restore();
    await controller.selectAgent('codex');
    await Future<void>.delayed(Duration.zero);
    backend.codexModels = Completer<Json>();
    final models = controller.loadModels();
    final rejected = expectLater(models, throwsA(isA<ApiFailure>()));
    await controller.selectAgent('opencode');
    backend.codexModels!.complete({
      'models': [
        {'value': 'late', 'displayName': 'Late Codex'},
      ],
    });
    await rejected;
    expect(controller.models.any((m) => m['value'] == 'late'), isFalse);
    controller.pending = {'clientRequestId': 'unknown'};
    await expectLater(
      controller.selectAgent('claude'),
      throwsA(isA<ApiFailure>()),
    );
    expect(controller.selectedAgent, 'opencode');
  });
  test(
    'project listing, registration and deletion stay within the selected Agent',
    () async {
      final backend = AgentsBackend();
      final controller = agentController(backend);
      addTearDown(controller.dispose);
      await controller.restore();
      await controller.selectAgent('codex');
      expect(controller.workspaces.map((w) => w['id']), ['codex-project']);
      await controller.registerWorkspace({
        'id': 'new-codex',
        'name': 'New',
        'path': '/tmp/new',
        'create': false,
      });
      expect(backend.createdProjects.single['provider'], 'codex');
      expect(controller.workspaceId, 'new-codex');
      await controller.selectAgent('claude');
      expect(controller.workspaces.map((w) => w['id']), ['project']);
      await controller.selectAgent('codex');
      expect(controller.workspaces.map((w) => w['id']), contains('new-codex'));
      await controller.deleteWorkspace('new-codex');
      expect(
        backend.calls,
        contains('DELETE /v1/workspaces/new-codex?provider=codex'),
      );
      expect(backend.projects.any((w) => w['id'] == 'project'), isTrue);
    },
  );
  testWidgets(
    'Agent picker exposes all choices and leaves the selection gate after choosing Codex',
    (tester) async {
      final c = agentController(AgentsBackend());
      await c.restore();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: AgentPicker(controller: c)),
        ),
      );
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
      await tester.tap(find.text('Codex'));
      await tester.pumpAndSettle();
      expect(c.selectedAgent, 'codex');
      expect(c.agentSelectionRequired, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
    },
  );
  testWidgets('Agent choices use two columns and stack at large text sizes', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 750);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final c = agentController(AgentsBackend());
    await c.restore();
    await c.selectAgent('codex');
    c.agents = [
      for (final agent in c.agents)
        if (agent['id'] == 'opencode')
          {...agent, 'available': false}
        else
          agent,
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AgentPicker(controller: c)),
      ),
    );
    final claude = find.byKey(const ValueKey('agent-choice:claude'));
    final codex = find.byKey(const ValueKey('agent-choice:codex'));
    expect(tester.getTopLeft(claude).dy, tester.getTopLeft(codex).dy);
    expect(
      find.descendant(of: codex, matching: find.byTooltip('当前 Agent')),
      findsOneWidget,
    );
    expect(find.text('不可用'), findsOneWidget);
    await tester.tap(find.text('OpenCode'));
    await tester.pumpAndSettle();
    expect(c.selectedAgent, 'codex');

    tester.view.physicalSize = const Size(320, 420);
    tester.platformDispatcher.textScaleFactorTestValue = 1.7;
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(claude).dx, tester.getTopLeft(codex).dx);
    expect(tester.getTopLeft(claude).dy, lessThan(tester.getTopLeft(codex).dy));
    await tester.ensureVisible(find.text('TRAE'));
    await tester.tap(find.text('TRAE'));
    await tester.pumpAndSettle();
    expect(c.selectedAgent, 'trae');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    c.dispose();
  });
}
