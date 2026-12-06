import 'package:xon/controller.dart';
import 'package:xon/data.dart';
import 'package:xon/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory.dart';
import 'support/chat_presentation.dart' show presentationIdentity;

class ComposerController extends ChatController {
  int sent = 0, stopped = 0, dialogues = 0;
  ComposerController()
    : super(cache: MemoryCache(), identities: MemoryIdentity()) {
    identity = presentationIdentity;
  }
  @override
  Future<bool> send() async {
    sent++;
    return true;
  }

  @override
  Future<void> stop() async => stopped++;
  @override
  Future<void> startVoiceConversation() async => dialogues++;
  void refresh() => notifyListeners();
}

void main() {
  testWidgets(
    'bottom toolbar retains permission and actual model controls on narrow screens with large text',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final c = ComposerController()
        ..modelSelectionAvailable = true
        ..models = [
          {'value': 'default', 'resolvedModel': 'deepseek-flash[1m]'},
        ];
      addTearDown(c.dispose);
      for (final width in [320.0, 390.0]) {
        for (final scale in [1.0, 1.7]) {
          tester.view.physicalSize = Size(width, 700);
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          await tester.pumpWidget(XonApp(controller: c));
          await tester.pumpAndSettle();
          final controls = [
            find.byTooltip('添加附件'),
            find.byKey(const ValueKey('composer-approval')),
            find.byKey(const ValueKey('composer-model')),
            find.byTooltip('语音输入'),
            find.byTooltip('语音对话'),
          ];
          for (var i = 0; i < controls.length - 1; i++) {
            expect(
              tester.getCenter(controls[i]).dx,
              lessThan(tester.getCenter(controls[i + 1]).dx),
            );
            expect(
              tester.getCenter(controls[i]).dy,
              closeTo(tester.getCenter(controls.last).dy, 1),
            );
          }
          expect(find.text('deepseek-flash[1m]'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('composer-preferences')),
            findsNothing,
          );
          expect(tester.takeException(), isNull);
        }
      }
    },
  );

  testWidgets(
    'composer has full width text above its actions and retains send/stop',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = ComposerController()
        ..connection.setStateForTesting(online: true)
        ..workspaceId = 'w1';
      addTearDown(c.dispose);
      await tester.pumpWidget(XonApp(controller: c));
      final box = find.byKey(const ValueKey('message-composer'));
      final actions = find.byKey(const ValueKey('composer-actions'));
      final text = find.descendant(of: box, matching: find.byType(TextField));
      final emptyHeight = tester.getSize(box).height;
      expect(emptyHeight, lessThanOrEqualTo(92));
      for (final control in [
        find.byTooltip('添加附件'),
        find.byKey(const ValueKey('composer-approval')),
        find.byTooltip('语音输入'),
        find.byTooltip('语音对话'),
      ]) {
        expect(tester.getSize(control).width, greaterThanOrEqualTo(48));
        expect(tester.getSize(control).height, greaterThanOrEqualTo(48));
      }
      expect(
        tester.getBottomLeft(text).dy,
        lessThanOrEqualTo(tester.getTopLeft(actions).dy),
      );
      expect(tester.getSize(text).width, greaterThan(280));
      expect(
        find.descendant(of: actions, matching: find.byTooltip('当前对话权限：帮我审批')),
        findsOneWidget,
      );
      expect(
        tester.getCenter(find.byTooltip('添加附件')).dx,
        lessThan(tester.getCenter(find.byTooltip('语音输入')).dx),
      );
      expect(find.byTooltip('语音对话'), findsOneWidget);
      expect(find.byTooltip('发送'), findsNothing);
      await tester.enterText(text, '第一行\n第二行');
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.getSize(box).height, greaterThan(emptyHeight));
      await tester.tap(find.byTooltip('发送'));
      expect(c.sent, 1);
      c.runs = [
        {'id': 'r1', 'status': 'running'},
      ];
      c.refresh();
      await tester.pump();
      await tester.tap(find.byTooltip('停止任务'));
      expect(c.stopped, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'empty composer starts voice only on an explicit tap; text and attachments switch to send',
    (tester) async {
      final c = ComposerController()
        ..identity = ServerIdentity(Uri.parse('https://host.test'), 'A' * 64)
        ..connection.setStateForTesting(online: true)
        ..voiceConfigured = true
        ..workspaceId = 'p';
      addTearDown(c.dispose);
      await tester.pumpWidget(XonApp(controller: c));
      expect(c.dialogues, 0);
      await tester.tap(find.byTooltip('语音对话'));
      expect(c.dialogues, 1);
      await tester.enterText(find.byType(TextField), '问题');
      await tester.pump();
      expect(find.byTooltip('语音对话'), findsNothing);
      expect(find.byTooltip('发送'), findsOneWidget);
      c.setDraft('');
      c.draftAttachments = [
        {'id': 'a', 'name': 'file.txt', 'size': 10},
      ];
      c.refresh();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byTooltip('发送'), findsOneWidget);
      expect(c.dialogues, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'stale voice notes and the static footer do not occupy reading space; new voice notes expire',
    (tester) async {
      final c = ComposerController()..dialogueNote = 'App 已进入后台，语音对话已停止。';
      addTearDown(c.dispose);
      await tester.pumpWidget(XonApp(controller: c));
      expect(find.text(c.dialogueNote), findsNothing);
      expect(find.text('Xon 在你的电脑上执行任务'), findsNothing);
      c.dialogueNote = '语音连接中断，请重试。';
      c.refresh();
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('voice-notice')), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      expect(find.text(c.dialogueNote), findsOneWidget);
      await tester.pump(const Duration(seconds: 7));
      await tester.pumpAndSettle();
      expect(find.text(c.dialogueNote), findsNothing);
      expect(find.byTooltip('语音对话'), findsOneWidget);
    },
  );

  testWidgets(
    'multiline composer fits a small phone with keyboard and large text',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      tester.view.viewInsets = const FakeViewPadding(bottom: 220);
      tester.platformDispatcher.textScaleFactorTestValue = 1.7;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final c = ComposerController()
        ..approvalMode = 'full'
        ..approvalModesAvailable = true
        ..connection.setStateForTesting(online: true)
        ..modelSelectionAvailable = true
        ..models = [
          {'value': 'default', 'resolvedModel': 'deepseek-flash[1m]'},
        ];
      addTearDown(c.dispose);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.enterText(
        find.byType(TextField),
        List.generate(7, (i) => '第 $i 行长文字输入').join('\n'),
      );
      await tester.pump(const Duration(milliseconds: 300));
      final actions = find.byKey(const ValueKey('composer-actions'));
      expect(
        find.descendant(of: actions, matching: find.text('deepseek-flash[1m]')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: actions, matching: find.byTooltip('当前对话权限：完全访问权限')),
        findsOneWidget,
      );
      expect(
        tester.getTopLeft(find.text('deepseek-flash[1m]')).dx,
        greaterThan(
          tester.getCenter(find.byKey(const ValueKey('composer-approval'))).dx,
        ),
      );
      expect(
        find.descendant(of: actions, matching: find.text('deepseek-flash[1m]')),
        findsOneWidget,
      );
      expect(tester.getBottomLeft(actions).dy, lessThanOrEqualTo(420));
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('当前对话权限：完全访问权限'));
      await tester.pumpAndSettle();
      expect(find.text('当前对话权限'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
