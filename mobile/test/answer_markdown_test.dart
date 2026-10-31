import 'package:xon/answer_markdown.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Widget reader(String data) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: AnswerMarkdown(data: data, storageId: 'c1:m1'),
      ),
    ),
  ),
);

void main() {
  testWidgets(
    'table card copies only its Markdown and expands rich cells without losing reading position',
    (tester) async {
      tester.view.physicalSize = const Size(360, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const source =
          '| Name | Meaning | Example |\n| :--- | :---: | ---: |\n| **bold** | [reference][r] | `a\\|b` |\n| next | 中文 & 内容 | last column |';
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.pumpWidget(
        reader('前文\n\n$source\n\n后文\n\n[r]: https://example.test/ "标题"'),
      );
      await tester.pumpAndSettle();
      expect(find.text('表格'), findsOneWidget);
      expect(find.text('reference'), findsOneWidget);
      expect(find.text('a|b'), findsOneWidget);
      final scroll = find.byKey(
        const PageStorageKey('answer-table-scroll:c1:m1:0'),
      );
      await tester.drag(scroll, const Offset(-120, 0));
      await tester.pumpAndSettle();
      final offset = tester
          .widget<SingleChildScrollView>(scroll)
          .controller!
          .offset;
      expect(offset, greaterThan(0));
      await tester.tap(find.byTooltip('复制表格'));
      await tester.pumpAndSettle();
      expect(copied, source);
      await tester.tap(find.byTooltip('放大表格'));
      await tester.pumpAndSettle();
      expect(find.byType(AppBar), findsOneWidget);
      expect(find.text('reference'), findsOneWidget);
      expect(find.text('前文'), findsNothing);
      await tester.tap(find.byTooltip('复制表格'));
      await tester.pumpAndSettle();
      expect(copied, source);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(
        tester.widget<SingleChildScrollView>(scroll).controller!.offset,
        closeTo(offset, .1),
      );
      await tester.pumpWidget(
        reader(
          '前文\n\n$source\n| streamed | 新内容 | tail |\n\n[r]: https://example.test/',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('新内容'), findsOneWidget);
      expect(
        tester.widget<SingleChildScrollView>(scroll).controller!.offset,
        closeTo(offset, .1),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'tables in quotes retain formatting while fenced table text stays code',
    (tester) async {
      await tester.pumpWidget(
        reader(
          '> | A | B |\n> | --- | --- |\n> | **bold** | cell |\n\n```text\n| A | B |\n| --- | --- |\n| code | cell |\n```',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Table), findsOneWidget);
      expect(find.byTooltip('复制表格'), findsOneWidget);
      expect(find.byType(AnswerCodeBlock), findsOneWidget);
      expect(
        tester.widget<AnswerCodeBlock>(find.byType(AnswerCodeBlock)).code,
        contains('| code | cell |'),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'code copying preserves parsed whitespace and symbols, excluding the fence and surrounding prose',
    (tester) async {
      const code = 'if (a < b && c > 1) {\n\n  print("中文 & \$HOME");  \n}\n';
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.pumpWidget(reader('说明\n\n```dart\n$code```\n\n正文'));
      expect(
        tester.widget<AnswerCodeBlock>(find.byType(AnswerCodeBlock)).code,
        code,
      );
      expect(find.text('dart'), findsOneWidget);
      await tester.tap(find.byTooltip('复制代码'));
      await tester.pumpAndSettle();
      expect(copied, code);
      expect(find.text('代码已复制'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'code scroll survives streamed updates, closing the fence and recreation without sharing selectable text storage',
    (tester) async {
      tester.view.physicalSize = const Size(360, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final line = 'very_long_variable_' * 35;
      await tester.pumpWidget(reader('```sh\n$line'));
      final scroll = find.byKey(
        const PageStorageKey('answer-code-scroll:c1:m1:0'),
      );
      final initial = tester.widget<SingleChildScrollView>(scroll).controller!;
      expect(initial.position.maxScrollExtent, greaterThan(500));
      expect(tester.getSize(scroll).width, closeTo(320, .1));
      await tester.pumpAndSettle();
      await tester.drag(scroll, const Offset(-220, 0));
      await tester.pumpAndSettle();
      final controller = tester
          .widget<SingleChildScrollView>(scroll)
          .controller!;
      final offset = controller.offset;
      expect(offset, greaterThan(0));
      await tester.pumpWidget(
        reader('```sh\n$line\nnext_line\n```\n\n```\nx\n```'),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<SingleChildScrollView>(scroll).controller!.offset,
        closeTo(offset, .1),
      );
      expect(find.byType(AnswerCodeBlock), findsNWidgets(2));
      expect(find.text('代码'), findsOneWidget);
      final firstWidth = tester
          .getSize(find.byType(AnswerCodeBlock).first)
          .width;
      expect(
        tester.getSize(find.byType(AnswerCodeBlock).last).width,
        closeTo(firstWidth, .1),
      );
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: Text('collapsed'))),
      );
      await tester.pumpWidget(reader('```sh\n$line\n```'));
      await tester.pumpAndSettle();
      await tester.drag(
        find.byKey(const PageStorageKey('answer-code-scroll:c1:m1:0')),
        const Offset(-220, 0),
      );
      await tester.pumpAndSettle();
      await tester.longPressAt(
        tester.getTopLeft(scroll) + const Offset(60, 20),
      );
      await tester.pumpAndSettle();
      expect(find.text('Copy'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'wide tables keep readable columns, preserve rich cells and scroll horizontally on a small phone',
    (tester) async {
      tester.view.physicalSize = const Size(320, 1200);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.7;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        reader(
          '# Heading\n\n> quote\n\n- list item\n\n| Name | Meaning | Example |\n| --- | --- | --- |\n| **bold** | column text | `inline` |\n| next | description | last column |',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Table), findsOneWidget);
      final horizontal = find.byWidgetPredicate(
        (w) =>
            w is SingleChildScrollView && w.scrollDirection == Axis.horizontal,
      );
      final scroll = tester
          .widget<SingleChildScrollView>(horizontal)
          .controller!;
      expect(scroll.position.maxScrollExtent, greaterThan(300));
      expect(find.text('column text'), findsOneWidget);
      await tester.drag(horizontal, const Offset(-300, 0));
      await tester.pumpAndSettle();
      expect(scroll.offset, greaterThan(0));
      expect(find.text('last column'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
