import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:xon/main.dart';

import '../test/support/pairing.dart';

Future<void> startPairing(WidgetTester tester, String payload) async {
  await tester.tap(find.widgetWithText(FilledButton, '连接开发主机'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('粘贴配对信息'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField).last, payload);
  await tester.tap(find.text('连接'));
  await tester.pump();
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 500)),
  );
  await tester.pump();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native pairing keeps waiting visible, explains an unreachable private host and confirms success',
    (tester) async {
      final backend = PairingBackend()..pairGate = Completer<void>();
      final c = pairingController(backend);
      try {
        await c.restore();
        await tester.pumpWidget(XonApp(controller: c));
        await tester.pumpAndSettle();
        await startPairing(tester, backend.pairing);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 9)),
        );
        await tester.pump();
        expect(find.text('正在连接开发主机'), findsOneWidget);
        expect(find.textContaining('仍在等待响应'), findsOneWidget);
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        backend.pairFailure = TimeoutException('isolated network fixture');
        backend.pairGate!.complete();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 500)),
        );
        await tester.pumpAndSettle();
        expect(find.text('连接未完成'), findsOneWidget);
        expect(find.textContaining('同一局域网'), findsOneWidget);
        expect(find.textContaining('Xon 中继'), findsOneWidget);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 5)),
        );
        await tester.pump();
        expect(find.text('连接未完成'), findsOneWidget);
        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();
        backend.pairGate = null;
        backend.pairFailure = null;
        await startPairing(tester, backend.pairing);
        await tester.pumpAndSettle();
        expect(find.text('连接成功'), findsOneWidget);
        expect(c.online, isTrue);
        await tester.tap(find.text('开始使用'));
        await tester.pumpAndSettle();
        expect(find.text('连接成功'), findsNothing);
        expect(c.agentSelectionRequired, isTrue);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      } finally {
        c.dispose();
      }
    },
  );
}
