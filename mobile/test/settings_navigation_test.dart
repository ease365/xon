import 'dart:async';
import 'dart:convert';

import 'package:xon/connection_diagnostics.dart';
import 'package:xon/data.dart';
import 'package:xon/main.dart';
import 'package:xon/settings_screens.dart';
import 'package:xon/connection_diagnostics_screen.dart';
import 'package:xon/xon_bottom_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/chat_presentation.dart' show setup;
import 'support/computers.dart';
import 'support/memory.dart';

void main() {
  testWidgets(
    'conversation menu keeps actions separate and preserves deletion confirmation and guards',
    (tester) async {
      final c = setup()
        ..conversations = [
          {'id': 'c1', 'title': '我的对话'},
        ]
        ..connection.setStateForTesting(online: true)
        ..conversationTitles = true
        ..conversationDeletion = true;
      addTearDown(c.dispose);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pumpAndSettle();
      final input = find.descendant(
        of: find.byKey(const ValueKey('message-composer')),
        matching: find.byType(TextField),
      );
      await tester.enterText(input, '保留草稿');
      tester.testTextInput.hide();
      await tester.tap(find.byTooltip('对话操作'));
      await tester.pumpAndSettle();
      expect(find.text('重新连接'), findsNothing);
      expect(find.text('自动播报新回复和问题'), findsNothing);
      expect(find.text('重命名对话'), findsOneWidget);
      expect(find.text('当前对话授权'), findsOneWidget);
      await tester.tap(find.text('删除对话'));
      await tester.pumpAndSettle();
      expect(find.text('删除会话？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(c.conversationId, 'c1');
      expect(c.draft, '保留草稿');
      expect(tester.testTextInput.isVisible, isFalse);
      c.runs = [
        {'id': 'running', 'status': 'running'},
      ];
      c.refresh();
      await tester.pump();
      await tester.tap(find.byTooltip('对话操作'));
      await tester.pumpAndSettle();
      final delete = tester
          .widgetList<PopupMenuItem<String>>(find.byType(PopupMenuItem<String>))
          .singleWhere((item) => item.value == 'delete');
      expect(delete.enabled, isFalse);
      await tester.tap(find.text('收起全部回答'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('assistant-text:a1')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'sidebar settings stays below the computer and voice preference updates without closing or reopening keyboard',
    (tester) async {
      final c = setup(
        diagnostics: ConnectionDiagnostics(appVersion: '1.2.3+99'),
      )..voiceConfigured = true;
      addTearDown(c.dispose);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pumpAndSettle();
      final input = find.descendant(
        of: find.byKey(const ValueKey('message-composer')),
        matching: find.byType(TextField),
      );
      await tester.enterText(input, '保留草稿');
      tester.testTextInput.hide();
      tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
      await tester.pumpAndSettle();
      final settings = find.byKey(const ValueKey('sidebar-settings'));
      expect(
        tester.getTopLeft(settings).dy,
        greaterThanOrEqualTo(
          tester
              .getBottomLeft(find.byKey(const ValueKey('sidebar-connection')))
              .dy,
        ),
      );
      await tester.tap(settings);
      await tester.pumpAndSettle();
      expect(find.byType(AppSettingsScreen), findsOneWidget);
      expect(find.text('重新连接'), findsNothing);
      expect(find.text('火山引擎 · 电脑已配置\n录音将发送到火山引擎'), findsOneWidget);
      c.voiceProvider = 'mimo';
      c.refresh();
      await tester.pump();
      expect(find.text('小米 MiMo · 电脑已配置\n录音将发送到小米 MiMo'), findsOneWidget);
      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();
      expect(c.autoRead, isTrue);
      expect(await c.cache.read('voice:autoRead'), isTrue);
      expect(find.byType(AppSettingsScreen), findsOneWidget);
      c.voiceConfigured = false;
      c.refresh();
      await tester.pump();
      expect(find.text('请在电脑上配置语音服务 API Key'), findsOneWidget);
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).onChanged,
        isNull,
      );
      expect(find.text('1.2.3+99'), findsOneWidget);
      expect(jsonDecode(c.diagnostics.export())['appVersion'], '1.2.3+99');
      Navigator.of(tester.element(find.byType(AppSettingsScreen))).pop();
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isFalse);
      expect(c.draft, '保留草稿');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'connection sheet reflects live connection and diagnostics remain available offline on a narrow large-text phone',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.7;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final c = setup()
        ..identity = ServerIdentity(
          Uri.parse('https://192.168.0.103:8765'),
          'A' * 64,
        )
        ..connection.setStateForTesting(online: true);
      addTearDown(c.dispose);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('header-connection')));
      await tester.pumpAndSettle();
      expect(find.byType(ComputerConnectionSheet), findsOneWidget);
      expect(find.widgetWithText(XonSheetHeader, '主机连接'), findsOneWidget);
      expect(find.byTooltip('关闭主机连接'), findsOneWidget);
      for (final label in ['局域网/VPN', 'Xon 中继']) {
        final text = tester.widget<Text>(find.text(label));
        expect(text.maxLines, 1);
        expect(
          find.ancestor(of: find.text(label), matching: find.byType(FittedBox)),
          findsOneWidget,
        );
      }
      expect(find.text('重命名对话'), findsNothing);
      expect(find.text('自动播报新回复和问题'), findsNothing);
      c.connection.setStateForTesting(online: false);
      c.connection.setStateForTesting(failed: true);
      c.refresh();
      await tester.pump();
      expect(
        find.descendant(
          of: find.byType(ComputerConnectionSheet),
          matching: find.text('直连失败'),
        ),
        findsOneWidget,
      );
      await tester.ensureVisible(find.text('连接诊断'));
      await tester.tap(find.text('连接诊断'));
      await tester.pumpAndSettle();
      expect(find.byType(ConnectionDiagnosticsScreen), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.byType(ComputerConnectionSheet), findsOneWidget);
      expect(c.online, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('relay retry shows progress and result in the same sheet', (
    tester,
  ) async {
    final host = ComputerBackend(
      'work.test',
      'A' * 64,
      '开发机',
      relay: RelayIdentity(Uri.https('relay.example.test'), 'a' * 64, 'r' * 43),
    );
    final cache = MemoryCache();
    await cache.write('${host.prefix}:agent', 'claude');
    final store = MemoryIdentity()
      ..value = host.identity.withTransport('relay');
    final c = computerController(cache, store, [host]);
    addTearDown(c.dispose);
    host.offline = true;
    await c.restore();
    c.connection.stop();
    c.voiceConfigured = true;
    host.offline = false;
    host.hostGate = Completer<void>();

    await tester.pumpWidget(XonApp(controller: c));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('header-connection')));
    await tester.pumpAndSettle();
    final sheet = find.byType(ComputerConnectionSheet);
    expect(find.text('Xon 中继连接失败'), findsOneWidget);
    expect(find.textContaining('普通听写和播报可用'), findsNothing);
    final retry = find.widgetWithText(FilledButton, '重试中继');
    expect(
      tester.getTopLeft(retry).dy,
      lessThan(tester.getTopLeft(find.text('连接方式')).dy),
    );
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget);
    expect(find.text('正在连接'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '连接中…'))
          .onPressed,
      isNull,
    );

    host.hostGate!.complete();
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget);
    expect(find.text('Xon 中继已连接'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
