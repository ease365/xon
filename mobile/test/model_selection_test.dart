import 'dart:async';

import 'package:xon/controller.dart';
import 'package:xon/data.dart';
import 'package:xon/main.dart';
import 'package:xon/model_picker.dart';
import 'package:xon/xon_bottom_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/server_api.dart' show Api;
import 'support/memory.dart';

class ModelsApi extends Api {
  String model = 'default';
  bool reject = false, rejectList = false;
  Completer<void>? gate;
  List<Json>? catalog;
  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (path == '/v1/host') {
      return {
        'capabilities': {'modelSelection': true, 'approvalModes': true},
      };
    }
    if (path == '/v1/models') {
      if (rejectList) throw ApiFailure('models_unavailable');
      return {
        'models':
            catalog ??
            [
              {
                'value': 'default',
                'displayName': 'Default',
                'resolvedModel': 'claude-test',
              },
              {
                'value': 'sonnet',
                'displayName': 'Sonnet',
                'resolvedModel': 'deepseek-test',
                'description': 'Test model',
              },
              {
                'value': 'opus',
                'displayName': 'Opus',
                'description': 'Test model',
              },
            ],
      };
    }
    if (path.endsWith('/model')) {
      await gate?.future;
      if (reject) throw ApiFailure('invalid_request');
      model = body!['model'] as String;
      return {'model': model};
    }
    if (path == '/v1/conversations' && method == 'POST') {
      model = body!['model'] as String;
      return {'id': 'c1', 'workspaceId': 'project', 'model': model};
    }
    final result = await super.request(method, path, body);
    if (path.endsWith('/snapshot')) {
      (result['conversation'] as Json)['model'] = model;
    }
    return result;
  }
}

ChatController controller(ModelsApi api, [MemoryCache? cache]) =>
    ChatController(
      cache: cache ?? MemoryCache(),
      identities: MemoryIdentity()
        ..value = ServerIdentity(
          Uri.parse('https://host.test'),
          'A' * 64,
          token: 'test',
          deviceId: 'phone',
        ),
      apiFactory: (_) => api,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'switching conversations closes the picker and its open details',
    (tester) async {
      final c = controller(ModelsApi());
      addTearDown(c.dispose);
      await c.restore();
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-model')));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(XonSheetHeader, '选择模型'), findsOneWidget);
      expect(find.byTooltip('关闭模型选择'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('model-info:default')));
      await tester.pumpAndSettle();
      expect(find.byTooltip('关闭详情'), findsOneWidget);
      // Subscription cancellation completes outside the widget fake clock.
      await tester.runAsync(() => c.select('other'));
      await tester.pumpAndSettle();
      expect(find.byType(ModelPicker), findsNothing);
      expect(find.byTooltip('关闭详情'), findsNothing);
      expect(c.selectedModel, 'default');
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'duplicate resolved model names keep separate choices and details never change the selection',
    (tester) async {
      const description =
          'Original provider details with pricing and context window';
      final api = ModelsApi()
        ..catalog = [
          {
            'value': 'default',
            'resolvedModel': 'same-model',
            'description': description,
          },
          {
            'value': 'opus',
            'resolvedModel': 'same-model',
            'description': description,
          },
          {
            'value': 'sonnet',
            'resolvedModel': 'same-model',
            'description': description,
          },
        ];
      final c = controller(api);
      addTearDown(c.dispose);
      await c.restore();
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pumpAndSettle();
      await tester.tap(find.text('same-model'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('model-option:opus')), findsOneWidget);
      expect(find.byKey(const ValueKey('model-option:sonnet')), findsOneWidget);
      expect(find.text(description), findsNothing);
      await tester.tap(find.byKey(const ValueKey('model-info:opus')));
      await tester.pumpAndSettle();
      expect(find.text('选项：opus\n\n$description'), findsOneWidget);
      expect(c.selectedModel, 'default');
      await tester.tap(find.byTooltip('关闭详情'));
      await tester.pumpAndSettle();
      expect(c.selectedModel, 'default');
      await tester.tap(find.byKey(const ValueKey('model-option:sonnet')));
      await tester.pumpAndSettle();
      expect(c.selectedModel, 'sonnet');
      expect(find.text('选择模型'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'large text model sheet scrolls long names while keeping header actions reachable',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.7;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final api = ModelsApi()
        ..catalog = List.generate(
          18,
          (i) => {
            'value': 'model$i',
            'resolvedModel':
                'very-long-actual-model-name-$i-with-context-window',
            'description': 'Provider original description $i',
          },
        );
      final c = controller(api);
      addTearDown(c.dispose);
      await c.restore();
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-model')));
      await tester.pumpAndSettle();
      final picker = find.byType(ModelPicker);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('model-option:model17')),
        250,
        maxScrolls: 40,
        scrollable: find
            .descendant(of: picker, matching: find.byType(Scrollable))
            .first,
      );
      expect(find.byTooltip('关闭模型选择').hitTestable(), findsOneWidget);
      expect(find.byTooltip('刷新模型列表').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('关闭模型选择'));
      await tester.pumpAndSettle();
      expect(c.selectedModel, 'default');
      expect(picker, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  test('model changes await acknowledgement and lost sends retain the original model/request', () async {
    final api = ModelsApi(), cache = MemoryCache();
    final c = controller(api, cache);
    addTearDown(c.dispose);
    await c.restore();
    await c.loadModels();
    expect(c.modelLabel, 'claude-test');
    api.gate = Completer<void>();
    final change = c.setModel('sonnet');
    expect(c.selectedModel, 'default');
    expect(c.changingModel, true);
    c.setDraft('Test');
    expect(await c.send(), false);
    api.gate!.complete();
    await change;
    expect(c.selectedModel, 'sonnet');
    expect(c.modelLabel, 'deepseek-test');
    api.reject = true;
    await expectLater(c.setModel('opus'), throwsA(isA<ApiFailure>()));
    expect(c.selectedModel, 'sonnet');
    api.reject = false;
    api.timeoutNext = true;
    expect(await c.send(), false);
    expect(c.pending?['model'], 'sonnet');
    await expectLater(c.setModel('opus'), throwsA(isA<ApiFailure>()));
    c.connection.setStateForTesting(online: true);
    await c.retryPending();
    expect(api.submissions.length, 2);
    expect(api.submissions[1]['model'], 'sonnet');
    expect(
      api.submissions[1]['clientRequestId'],
      api.submissions[0]['clientRequestId'],
    );
    expect(c.pending, null);
    await c.select('c1');
    expect(c.selectedModel, 'sonnet');
    await c.newConversation();
    expect(c.selectedModel, 'default');
    expect(api.model, 'sonnet');
  });

  test('a model response arriving after switching conversations cannot change the new selection', () async {
    final api = ModelsApi(), c = controller(api);
    addTearDown(c.dispose);
    await c.restore();
    await c.loadModels();
    api.gate = Completer<void>();
    final change = c.setModel('opus');
    await c.select('other');
    api.gate!.complete();
    await change;
    expect(c.selectedModel, 'default');
  });

  testWidgets(
    'small composer opens model picker, keeps permissions accessible and shows retry errors locally',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final api = ModelsApi(), c = controller(api);
      addTearDown(c.dispose);
      await c.restore();
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pumpAndSettle();
      expect(find.text('默认模型'), findsNothing);
      await tester.tap(find.text('claude-test'));
      await tester.pumpAndSettle();
      expect(find.text('选择模型'), findsOneWidget);
      expect(find.textContaining('跟随电脑配置'), findsOneWidget);
      expect(find.text('选择项：sonnet'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('model-option:sonnet')));
      await tester.pumpAndSettle();
      expect(c.selectedModel, 'sonnet');
      expect(find.text('deepseek-test'), findsOneWidget);
      expect(find.byTooltip('当前对话权限：帮我审批'), findsOneWidget);
      await tester.tap(find.text('deepseek-test'));
      await tester.pumpAndSettle();
      api.rejectList = true;
      await tester.tap(find.byTooltip('刷新模型列表'));
      await tester.pumpAndSettle();
      expect(find.text('暂时无法获取模型列表，请检查电脑连接后重试。'), findsOneWidget);
      expect(c.online, true);
      expect(tester.takeException(), isNull);
    },
  );
}
