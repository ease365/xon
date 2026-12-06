import 'package:xon/data.dart';
import 'package:xon/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';

import 'support/chat_presentation.dart';

void main() {
  testWidgets(
    'closing connection settings does not restore composer focus or reopen the keyboard',
    (tester) async {
      final c = setup();
      addTearDown(c.dispose);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pumpAndSettle();
      final input = find.descendant(
        of: find.byKey(const ValueKey('message-composer')),
        matching: find.byType(TextField),
      );
      final editable = find.descendant(
        of: input,
        matching: find.byType(EditableText),
      );
      for (final keyboardHidden in [true, false]) {
        await tester.enterText(input, '保留未发送的草稿');
        expect(
          tester.widget<EditableText>(editable).focusNode.hasFocus,
          isTrue,
        );
        if (keyboardHidden) tester.testTextInput.hide();
        await tester.tap(find.byKey(const ValueKey('header-connection')));
        await tester.pumpAndSettle();
        tester.testTextInput.log.clear();
        // The sheet can be dismissed by Back, the scrim or a downward drag;
        // all remove the same modal route and restore its previous focus.
        Navigator.of(tester.element(find.text('主机连接'))).pop();
        await tester.pumpAndSettle();
        expect(
          tester.widget<EditableText>(editable).focusNode.hasFocus,
          isFalse,
        );
        expect(tester.testTextInput.isVisible, isFalse);
        expect(
          tester.testTextInput.log.where(
            (call) => call.method == 'TextInput.show',
          ),
          isEmpty,
        );
        expect(tester.widget<TextField>(input).controller!.text, '保留未发送的草稿');
        // An explicit tap must still reopen the keyboard normally.
        await tester.tap(input);
        await tester.pumpAndSettle();
        expect(tester.testTextInput.isVisible, isTrue);
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'keyboard animation updates the composer without recreating answers, including under another route',
    (tester) async {
      final c = setup();
      addTearDown(c.dispose);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pumpAndSettle();
      final answer = find.byKey(
        const ValueKey('assistant-text:a1'),
        skipOffstage: false,
      );
      final original = tester.widget(answer);
      for (final covered in [false, true]) {
        if (covered) {
          Navigator.of(tester.element(answer)).push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: TextField()),
            ),
          );
          await tester.pumpAndSettle();
        }
        for (final inset in [40.0, 100.0, 180.0, 280.0, 0.0]) {
          tester.view.viewInsets = FakeViewPadding(bottom: inset);
          await tester.pump();
          expect(tester.widget(answer), same(original));
          final composer = find.descendant(
            of: find.byKey(
              const ValueKey('message-composer'),
              skipOffstage: false,
            ),
            matching: find.byType(TextField, skipOffstage: false),
            skipOffstage: false,
          );
          expect(
            tester.widget<TextField>(composer).maxLines,
            inset > 0 ? 3 : 5,
          );
          expect(tester.takeException(), isNull);
        }
      }
    },
  );

  testWidgets('header keeps title and project across connection states', (
    tester,
  ) async {
    final c = setup()
      ..workspaceId = 'p1'
      ..workspaces = [
        {'id': 'p1', 'name': 'stock'},
      ]
      ..conversations = [
        {'id': 'c1', 'workspaceId': 'p1', 'title': '查看股票行情'},
      ]
      ..connection.setStateForTesting(online: true);
    c.setDraft('离线仍保留');
    addTearDown(c.dispose);
    await tester.pumpWidget(XonApp(controller: c));
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('conversation-heading')))
          .data,
      '查看股票行情',
    );
    final status = find.descendant(
      of: find.byKey(const ValueKey('header-connection')),
      matching: find.byType(Text),
    );
    final heading = find.byKey(const ValueKey('conversation-heading'));
    final folder = find.byKey(const ValueKey('header-project-icon'));
    final projectName = find.byKey(const ValueKey('header-project'));
    final visibleCenter =
        (tester.getTopLeft(heading).dy + tester.getBottomLeft(projectName).dy) /
        2;
    for (final control in [
      find.byType(DrawerButton),
      find.byTooltip('新对话'),
      find.byKey(const ValueKey('conversation-actions')),
    ]) {
      expect(tester.getCenter(control).dy, closeTo(visibleCenter, 2));
    }
    expect(
      tester.getTopLeft(folder).dy - tester.getBottomLeft(heading).dy,
      inInclusiveRange(0, 6),
    );
    expect(
      tester.getTopLeft(status).dx - tester.getTopRight(projectName).dx,
      inInclusiveRange(0, 24),
    );
    for (final state in ['已连接', '连接中', '连接失败', '离线']) {
      c.connection.setStateForTesting(online: state == '已连接');
      c.connection.setStateForTesting(connecting: state == '连接中');
      c.connection.setStateForTesting(failed: state == '连接失败');
      c.refresh();
      await tester.pump();
      expect(tester.widget<Text>(status).data, state);
      expect(find.text('离线仍保留'), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('header-project'))).data,
        'stock',
      );
    }
    await tester.tap(find.byKey(const ValueKey('header-connection')));
    await tester.pumpAndSettle();
    expect(find.text('主机连接'), findsOneWidget);
    Navigator.of(tester.element(find.text('主机连接'))).pop();
    await tester.pumpAndSettle();
    c.conversationId = null;
    c.refresh();
    await tester.pump();
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('conversation-heading')))
          .data,
      '新对话',
    );
  });
  testWidgets(
    'first Agent selection stays gated while the computer is offline',
    (tester) async {
      final c = setup()
        ..agentSelectionAvailable = true
        ..agents = [
          {'id': 'codex', 'name': 'Codex', 'available': true},
        ];
      addTearDown(c.dispose);
      await tester.pumpWidget(XonApp(controller: c));
      final choice = find.descendant(
        of: find.byKey(const ValueKey('agent-choice:codex')),
        matching: find.byType(InkWell),
      );
      expect(find.text('连接开发主机后即可选择 Agent。'), findsOneWidget);
      expect(tester.widget<InkWell>(choice).onTap, isNull);
      expect(find.byTooltip('新对话'), findsNothing);
      expect(find.byKey(const ValueKey('message-composer')), findsNothing);
      expect(find.byKey(const ValueKey('header-connection')), findsOneWidget);
      c.connection.setStateForTesting(online: true);
      c.refresh();
      await tester.pump();
      expect(find.text('沿用电脑上的登录和配置。'), findsOneWidget);
      expect(tester.widget<InkWell>(choice).onTap, isNotNull);
    },
  );
  testWidgets('compact header fits narrow screens', (tester) async {
    final semantics = tester.ensureSemantics();
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final c = setup()
      ..workspaceId = 'p1'
      ..workspaces = [
        {'id': 'p1', 'name': '很长的项目名称用于验证顶部可用空间'},
      ]
      ..conversations = [
        {'id': 'c1', 'workspaceId': 'p1', 'title': '很长的对话标题用于验证小屏大字体的布局'},
      ]
      ..connection.setStateForTesting(failed: true);
    addTearDown(c.dispose);
    try {
      for (final (width, scale, accessible, hitHeight) in [
        (320.0, 1.0, false, 36.0),
        (320.0, 1.7, false, 48.0),
        (360.0, 1.7, false, 48.0),
        (360.0, 1.0, true, 48.0),
      ]) {
        tester.view.physicalSize = Size(width, 1600);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            FakeAccessibilityFeatures(accessibleNavigation: accessible);
        await tester.pumpWidget(XonApp(controller: c));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final title = find.byKey(const ValueKey('conversation-heading'));
        final context = find.byKey(const ValueKey('conversation-context'));
        final projectName = find.byKey(const ValueKey('header-project'));
        final visibleCenter =
            (tester.getTopLeft(title).dy +
                tester.getBottomLeft(projectName).dy) /
            2;
        expect(
          tester.getCenter(find.byType(DrawerButton)).dy,
          closeTo(visibleCenter, 3),
        );
        final connectionStatus = find.descendant(
          of: find.byKey(const ValueKey('header-connection')),
          matching: find.text('连接失败'),
        );
        expect(
          tester
              .renderObject<RenderParagraph>(connectionStatus)
              .didExceedMaxLines,
          isFalse,
        );
        expect(
          tester.getBottomLeft(title).dy,
          lessThan(tester.getTopLeft(context).dy),
        );
        expect(tester.getSize(title).width, greaterThan(0));
        final toolbar = tester.widget<AppBar>(find.byType(AppBar));
        expect(
          toolbar.toolbarHeight,
          closeTo(18 * 1.2 * scale + 8 + hitHeight, 1),
        );
        for (final key in ['header-project-control', 'header-connection']) {
          final hitArea = tester.getSize(find.byKey(ValueKey(key)));
          expect(hitArea.width, greaterThanOrEqualTo(48));
          expect(hitArea.height, closeTo(hitHeight, 1));
        }
        expect(find.byTooltip('选择项目 · 很长的项目名称用于验证顶部可用空间'), findsOneWidget);
        expect(
          find.bySemanticsLabel('选择项目 · 很长的项目名称用于验证顶部可用空间'),
          findsOneWidget,
        );
        expect(find.bySemanticsLabel('连接失败，点击查看连接设置'), findsOneWidget);
        expect(find.byKey(const ValueKey('toggle-all-answers')), findsNothing);
        expect(find.byTooltip('收起全部回答'), findsNothing);
        expect(find.byTooltip('新对话'), findsOneWidget);
      }
    } finally {
      semantics.dispose();
    }
  });
  testWidgets(
    'execution precedes the reply and completion follows its last segment',
    (tester) async {
      tester.view.physicalSize = const Size(600, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = setup();
      addTearDown(c.dispose);
      c.runs = [
        {'id': 'r1', 'status': 'completed'},
      ];
      await tester.pumpWidget(XonApp(controller: c));
      final process = find.byKey(const ValueKey('execution-process:r1'));
      expect(
        tester.getTopLeft(process).dy,
        greaterThan(tester.getBottomLeft(find.text('第一问')).dy),
      );
      expect(
        tester.getBottomLeft(process).dy,
        lessThan(tester.getTopLeft(find.text('第一段回答')).dy),
      );
      expect(
        tester
            .getTopLeft(find.byKey(const ValueKey('run-status:c1:r1:false')))
            .dy,
        greaterThan(tester.getBottomLeft(find.text('最后一段回答')).dy),
      );
      expect(find.text('已完成'), findsOneWidget);
      expect(find.textContaining('已完成'), findsOneWidget);
      expect(find.byKey(const ValueKey('run-status:c1:r1:true')), findsNothing);
      expect(
        find.descendant(
          of: process,
          matching: find.byIcon(Icons.expand_more_rounded),
        ),
        findsOneWidget,
      );
    },
  );
  testWidgets(
    'collapse all retains questions and permits one answer to expand across streaming updates',
    (tester) async {
      tester.view.physicalSize = const Size(600, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = setup();
      addTearDown(c.dispose);
      await tester.pumpWidget(XonApp(controller: c));
      c.runs = [
        {'id': 'r1', 'status': 'completed'},
        {'id': 'r2', 'status': 'completed'},
      ];
      c.refresh();
      await tester.pump();
      await tester.tap(find.byTooltip('对话操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('收起全部回答'));
      await tester.pumpAndSettle();
      expect(find.text('第一问'), findsOneWidget);
      expect(find.text('第二问'), findsOneWidget);
      expect(find.text('第一段回答'), findsNothing);
      expect(find.text('第二轮回答'), findsNothing);
      expect(find.text('执行过程'), findsNothing);
      expect(find.text('已完成'), findsNothing);
      expect(
        find.text('Xon'),
        findsNothing,
      ); // No assistant headers when all answers are collapsed.
      expect(find.text('回答已收起'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('expand-question:r1')));
      await tester.pumpAndSettle();
      expect(find.text('第一段回答'), findsOneWidget);
      expect(find.text('第二轮回答'), findsNothing);
      expect(find.text('执行过程'), findsOneWidget);
      expect(find.text('已完成'), findsOneWidget);
      c.messages = c.messages.map(Json.of).toList();
      c.messages.last['text'] = '新的流式回答';
      c.refresh();
      await tester.pumpAndSettle();
      expect(find.text('第一段回答'), findsOneWidget);
      expect(find.text('新的流式回答'), findsNothing);
      await tester.tap(find.byTooltip('对话操作'));
      await tester.pumpAndSettle();
      expect(find.text('展开全部回答'), findsOneWidget);
      await tester.tap(find.text('展开全部回答'));
      await tester.pumpAndSettle();
      expect(find.text('新的流式回答'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('toggle-answer:r1')));
      await tester.pumpAndSettle();
      expect(find.text('第一段回答'), findsNothing);
      expect(find.byKey(const ValueKey('execution-process:r1')), findsNothing);
      expect(
        find.byKey(const ValueKey('run-status:c1:r1:false')),
        findsNothing,
      );
      expect(find.text('第一问'), findsOneWidget);
      c.conversationId = 'c2';
      c.messages = [
        {'id': 'a4', 'runId': 'r3', 'role': 'assistant', 'text': '新对话回答'},
      ];
      c.refresh();
      await tester.pumpAndSettle();
      expect(find.text('新对话回答'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'project count and disclosure remain aligned without a menu button',
    (tester) async {
      tester.view.physicalSize = const Size(360, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = setup();
      addTearDown(c.dispose);
      c.workspaces = [
        {'id': 'p1', 'name': '很长的项目名称用于检查窄屏布局'},
      ];
      c.conversations = [
        {'id': 'c1', 'workspaceId': 'p1', 'title': '历史对话'},
      ];
      await tester.pumpWidget(XonApp(controller: c));
      tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
      await tester.pumpAndSettle();
      final header = find.byKey(const PageStorageKey('recent-project:p1'));
      final count = find.byKey(const ValueKey('project-count:p1'));
      expect(
        find.descendant(of: header, matching: find.byTooltip('项目操作')),
        findsNothing,
      );
      final arrow = find.byKey(const ValueKey('project-chevron:p1'));
      for (var i = 0; i < 2; i++) {
        expect(
          tester.getCenter(count).dy,
          closeTo(tester.getCenter(arrow).dy, .1),
        );
        expect(
          tester.widget<Icon>(arrow).icon,
          i == 0 ? Icons.expand_more : Icons.chevron_right_rounded,
        );
        await tester.tap(arrow);
        await tester.pumpAndSettle();
      }
      expect(
        find.descendant(of: find.byType(Drawer), matching: find.text('历史对话')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'short and long fenced code blocks have the same available width across reply segments',
    (tester) async {
      tester.view.physicalSize = const Size(360, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = setup();
      addTearDown(c.dispose);
      c.messages = [
        {'id': 'u1', 'runId': 'r1', 'role': 'user', 'text': '代码示例'},
        {
          'id': 'a1',
          'runId': 'r1',
          'role': 'assistant',
          'text': '```sh\nx\n```\n\n说明\n\n```dart\n${'longValue' * 30}\n```',
        },
        {
          'id': 'a2',
          'runId': 'r1',
          'role': 'assistant',
          'text': '```txt\nmedium code\n```',
        },
      ];
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pumpAndSettle();
      final boxes = find.byWidgetPredicate(
        (w) =>
            w is Container &&
            w.decoration is BoxDecoration &&
            (w.decoration as BoxDecoration).color == const Color(0xfff3f3f4) &&
            (w.decoration as BoxDecoration).borderRadius ==
                BorderRadius.circular(12),
      );
      expect(boxes, findsNWidgets(3));
      for (var i = 0; i < 3; i++) {
        expect(tester.getSize(boxes.at(i)).width, closeTo(320, .1));
      }
      expect(tester.takeException(), isNull);
    },
  );
}
