import 'dart:async';

import 'package:xon/controller.dart';
import 'package:xon/conversation_title_dialog.dart';
import 'package:xon/data.dart';
import 'package:xon/main.dart';
import 'package:xon/settings_screens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/title_api.dart' show TitleApi;
import 'support/conversation_api.dart' show create;
import 'support/memory.dart';

class SuggestionApi extends TitleApi {
  String? account = 'yangan', system;

  bool suggestions = true, loseSuggestion = false;
  final suggestionsSent = <Json>[];
  Completer<Json>? suggestionGate;
  bool unavailable = false;
  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (unavailable) throw TimeoutException('offline');
    if (path == '/v1/host') {
      final value = await super.request(method, path, body);
      (value['capabilities'] as Json)['titleSuggestions'] = suggestions;
      value['computer'] = {'accountName': account, 'systemName': system};
      return value;
    }
    if (path.endsWith('/title-suggestion')) {
      suggestionsSent.add(Json.of(body!));
      if (loseSuggestion) {
        loseSuggestion = false;
        throw TimeoutException('lost');
      }
      return suggestionGate == null
          ? {'title': '优化项目管理', 'revision': body['revision']}
          : suggestionGate!.future;
    }
    return super.request(method, path, body);
  }
}

Future<void> openRename(WidgetTester tester) async {
  await tester.tap(find.byTooltip('对话操作'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('重命名对话'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'AI candidate fills the editable field and is only applied by explicit save using the current model',
    (tester) async {
      final api = SuggestionApi(), c = create(api, MemoryCache());
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      c.selectedModel = 'opus';
      final original = c.title;
      await tester.pumpWidget(XonApp(controller: c));
      await openRename(tester);
      await tester.tap(
        find.byKey(const ValueKey('generate-conversation-title')),
      );
      await tester.pumpAndSettle();
      expect(api.suggestionsSent.single['model'], 'opus');
      expect(c.title, original);
      expect(api.renames, isEmpty);
      final input = find.byKey(const ValueKey('conversation-title-input'));
      expect(tester.widget<TextField>(input).controller!.text, '优化项目管理');
      await tester.enterText(input, '我修改的标题');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(api.renames.single['title'], '我修改的标题');
      expect(c.title, '我修改的标题');
    },
  );

  testWidgets(
    'editing during generation retains user input; cancel and late results never rename',
    (tester) async {
      final gate = Completer<String>();
      final saved = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConversationTitleDialog(
              title: '原名称',
              onSave: (value) async {
                saved.add(value);
              },
              onGenerate: (_) => gate.future,
            ),
          ),
        ),
      );
      await tester.tap(
        find.byKey(const ValueKey('generate-conversation-title')),
      );
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('conversation-title-input')),
        '手动输入',
      );
      gate.complete('迟到建议');
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('conversation-title-input')),
            )
            .controller!
            .text,
        '手动输入',
      );
      expect(find.text('已保留你刚输入的名称，可再次生成。'), findsOneWidget);
      expect(saved, isEmpty);
      final late = Completer<String>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConversationTitleDialog(
              key: const ValueKey('late'),
              title: '原名称',
              onSave: (value) async {
                saved.add(value);
              },
              onGenerate: (_) => late.future,
            ),
          ),
        ),
      );
      await tester.tap(
        find.byKey(const ValueKey('generate-conversation-title')),
      );
      await tester.pump();
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      late.complete('取消后返回');
      await tester.pumpAndSettle();
      expect(saved, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'unknown response retries the same ID, success allows another explicit generation and manual save need not wait',
    (tester) async {
      final ids = <String>[];
      var calls = 0;
      final gate = Completer<String>();
      final saved = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConversationTitleDialog(
              title: '原名称',
              onSave: (value) async {
                saved.add(value);
              },
              onGenerate: (id) async {
                ids.add(id);
                calls++;
                if (calls == 1) throw TimeoutException('lost');
                if (calls == 2) return '生成建议';
                return gate.future;
              },
            ),
          ),
        ),
      );
      final button = find.byKey(const ValueKey('generate-conversation-title'));
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.text('重试生成'), findsOneWidget);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(ids[1], ids[0]);
      await tester.tap(button);
      await tester.pump();
      expect(ids[2], isNot(ids[1]));
      await tester.enterText(
        find.byKey(const ValueKey('conversation-title-input')),
        '直接手动保存',
      );
      // Test a save callback without a modal route: it must still run while AI waits.
      await tester.tap(find.text('保存'));
      await tester.pump();
      expect(saved, ['直接手动保存']);
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      gate.complete('稍后结果');
      await tester.pumpAndSettle();
    },
  );

  test('a response for a previous conversation or forgotten computer cannot become a current candidate', () async {
    final api = SuggestionApi(), c = create(api, MemoryCache());
    addTearDown(c.dispose);
    await c.restore();
    api.suggestionGate = Completer<Json>();
    final pending = c.suggestConversationTitle('c1', 'request', 0, 'sonnet');
    final rejected = expectLater(pending, throwsA(isA<ApiFailure>()));
    await c.select('c2');
    await c.select('c1'); // Returning must not revive an earlier request.
    api.suggestionGate!.complete({'title': '旧建议', 'revision': 0});
    await rejected;
    api.suggestionGate = Completer<Json>();
    final pending2 = c.suggestConversationTitle('c1', 'request2', 0, 'sonnet');
    final rejected2 = expectLater(pending2, throwsA(isA<ApiFailure>()));
    await c.removeComputer(c.identity!.fingerprint);
    api.suggestionGate!.complete({'title': '旧电脑建议', 'revision': 0});
    await rejected2;
    expect(c.computerAccountName, isNull);
    expect(c.identity, isNull);
  });

  testWidgets('old Server keeps manual rename and hides AI generation', (
    tester,
  ) async {
    final api = SuggestionApi()..suggestions = false,
        c = create(api, MemoryCache());
    addTearDown(c.dispose);
    await tester.runAsync(c.restore);
    await tester.pumpWidget(XonApp(controller: c));
    await openRename(tester);
    expect(
      find.byKey(const ValueKey('generate-conversation-title')),
      findsNothing,
    );
    expect(find.text('保存'), findsOneWidget);
    expect(api.suggestionsSent, isEmpty);
  });

  test('computer account is cached per paired fingerprint and an older Server clears obsolete account metadata', () async {
    final api = SuggestionApi()..system = 'Debian',
        cache = MemoryCache(),
        c = create(api, cache);
    addTearDown(c.dispose);
    await c.restore();
    expect(c.computerName, 'yangan');
    expect(c.computerLabel, 'yangan · Debian');
    expect(
      await cache.read('${c.identity!.fingerprint}:computerAccountName'),
      'yangan',
    );
    api.unavailable = true;
    final offline = ChatController(
      cache: cache,
      identities: MemoryIdentity()..value = c.identity,
      apiFactory: (_) => api,
    );
    addTearDown(offline.dispose);
    await offline.restore();
    expect(offline.computerName, 'yangan');
    expect(offline.computerLabel, 'yangan · Debian');
    final other = ChatController(
      cache: cache,
      identities: MemoryIdentity()
        ..value = ServerIdentity(
          Uri.parse('https://192.168.0.9:8765'),
          'B' * 64,
        ),
      apiFactory: (_) => api,
    );
    addTearDown(other.dispose);
    await other.restore();
    expect(other.computerAccountName, isNull);
    expect(other.computerName, '开发主机');
    api.unavailable = false;
    api.account = null;
    api.system = null;
    await c.reconnect();
    expect(c.computerAccountName, isNull);
    expect(c.computerName, '开发主机');
    expect(c.computerSystemName, isNull);
    expect(c.computerLabel, '开发主机');
  });

  testWidgets(
    'account name and real address remain readable in sidebar and connection sheet at narrow large text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.7;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final api = SuggestionApi()
            ..account = '这是一台有较长账户名称的电脑'
            ..system = 'Debian',
          c = create(api, MemoryCache());
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      await tester.pumpWidget(XonApp(controller: c));
      tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
      await tester.pumpAndSettle();
      final footer = find.byKey(const ValueKey('sidebar-connection'));
      expect(
        find.descendant(of: footer, matching: find.text(c.computerLabel)),
        findsOneWidget,
      );
      await tester.tap(footer);
      await tester.pumpAndSettle();
      expect(find.byType(ComputerConnectionSheet), findsOneWidget);
      expect(find.text(c.computerLabel), findsOneWidget);
      expect(find.text(c.identity!.url.origin), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
