import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xon/data.dart';
import 'package:xon/features/chat/presentation/pairing_connection_dialog.dart';
import 'package:xon/features/connection/connection_messages.dart';
import 'package:xon/main.dart';
import 'package:xon/features/assistant/assistant_standby.dart';

import 'support/memory.dart';
import 'support/pairing.dart';

Future<void> flush(WidgetTester tester, [Duration? duration]) async {
  await tester.pump(duration ?? Duration.zero);
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  for (var i = 0; i < 12; i++) {
    await tester.pump();
  }
}

void main() {
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(AssistantStandby.platform, (_) async => null);
  });
  testWidgets(
    'paste and scan share persistent pairing feedback and show a durable network error',
    (tester) async {
      final backend = PairingBackend()..pairGate = Completer<void>();
      final store = MemoryIdentity();
      final c = pairingController(backend, store: store);
      addTearDown(c.dispose);
      await c.restore();
      await tester.pumpWidget(XonApp(controller: c));
      await tester.tap(find.widgetWithText(FilledButton, '连接开发主机'));
      await tester.pumpAndSettle();
      expect(find.textContaining('开发主机可以是云服务器或开发机'), findsOneWidget);
      await tester.tap(find.text('粘贴配对信息'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, backend.pairing);
      await tester.tap(find.text('连接'));
      await flush(tester, const Duration(milliseconds: 400));
      expect(find.byType(PairingConnectionDialog), findsOneWidget);
      await flush(tester, const Duration(seconds: 10));
      expect(find.text('正在连接开发主机'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.textContaining('仍在等待响应'), findsOneWidget);
      backend.pairFailure = TimeoutException('fixture private error');
      backend.pairGate!.complete();
      await flush(tester);
      expect(find.text('连接未完成'), findsOneWidget);
      expect(find.textContaining('同一局域网'), findsOneWidget);
      expect(find.textContaining('Xon 中继'), findsOneWidget);
      expect(find.textContaining('fixture private error'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      await flush(tester, const Duration(minutes: 1));
      expect(find.text('连接未完成'), findsOneWidget);
      expect(store.pairings.computers, isEmpty);
      expect(backend.pairCalls, 1);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(find.byType(PairingConnectionDialog), findsNothing);
    },
  );

  testWidgets(
    'pairing waits for the host and explicitly confirms connection success',
    (tester) async {
      final backend = PairingBackend()..hostGate = Completer<void>();
      final c = pairingController(backend);
      addTearDown(c.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: PairingConnectionDialog(
            controller: c,
            payload: backend.pairing,
            transport: 'lan',
          ),
        ),
      );
      await flush(tester);
      expect(
        c.identity,
        isNotNull,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data)
            .join('\n'),
      );
      expect(find.text('连接成功'), findsNothing);
      await flush(tester, const Duration(seconds: 5));
      expect(find.text('正在连接开发主机'), findsOneWidget);
      backend.hostGate!.complete();
      await flush(tester);
      expect(find.text('连接成功'), findsOneWidget);
      expect(find.textContaining('接下来请选择 Agent'), findsOneWidget);
      expect(find.text('开始使用'), findsOneWidget);
      expect(c.online, isTrue);
      expect(backend.pairCalls, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'connection retries remain visible and manual retry reuses saved pairing',
    (tester) async {
      final backend = PairingBackend()..hostOffline = true;
      final c = pairingController(backend);
      addTearDown(c.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: PairingConnectionDialog(
            controller: c,
            payload: backend.pairing,
            transport: 'lan',
          ),
        ),
      );
      await flush(tester);
      expect(
        find.textContaining('等待重试 1/3'),
        findsOneWidget,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data)
            .join('\n'),
      );
      for (final seconds in [1, 2, 4]) {
        await flush(tester, Duration(seconds: seconds));
      }
      expect(backend.hostCalls, 4);
      expect(find.text('连接未完成'), findsOneWidget);
      expect(find.textContaining('同一局域网'), findsOneWidget);
      expect(find.text('重试连接'), findsOneWidget);
      backend.hostOffline = false;
      await tester.tap(find.text('重试连接'));
      await flush(tester);
      expect(find.text('连接成功'), findsOneWidget);
      expect(backend.pairCalls, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'restored conversations wait for the event subscription before reporting success',
    (tester) async {
      final backend = PairingBackend()..eventsGate = Completer<void>();
      final cache = MemoryCache();
      await cache.write('${backend.prefix}:agent', 'claude');
      final c = pairingController(backend, cache: cache);
      addTearDown(c.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: PairingConnectionDialog(
            controller: c,
            payload: backend.pairing,
            transport: 'lan',
          ),
        ),
      );
      await flush(tester);
      expect(c.online, isTrue);
      expect(c.taskStateConfirmed, isFalse);
      expect(find.text('连接成功'), findsNothing);
      expect(find.textContaining('正在确认会话连接'), findsOneWidget);
      backend.eventsGate!.complete();
      await flush(tester);
      expect(c.taskStateConfirmed, isTrue);
      expect(find.text('连接成功'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'failed pairing does not mistake an existing online host for success',
    (tester) async {
      final backend = PairingBackend()
        ..pairFailure = const SocketException('fixture');
      final previous = ServerIdentity(
        Uri.parse('https://other.example.com'),
        'B' * 64,
        token: 'fake-old-token',
      );
      final store = MemoryIdentity()..value = previous;
      final c = pairingController(backend, store: store)
        ..identity = previous
        ..online = true;
      addTearDown(c.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: PairingConnectionDialog(
            controller: c,
            payload: backend.pairing,
            transport: 'lan',
          ),
        ),
      );
      await flush(tester);
      expect(find.text('连接未完成'), findsOneWidget);
      expect(find.text('连接成功'), findsNothing);
      expect(c.online, isTrue);
      expect(store.value, previous);
      expect(c.identity, previous);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('long connection guidance fits a narrow phone with large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final backend = PairingBackend()..pairFailure = TimeoutException('fixture');
    final c = pairingController(backend);
    addTearDown(c.dispose);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.8)),
          child: child!,
        ),
        home: PairingConnectionDialog(
          controller: c,
          payload: backend.pairing,
          transport: 'lan',
        ),
      ),
    );
    await flush(tester);
    expect(find.text('连接未完成'), findsOneWidget);
    expect(find.text('关闭'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  test('network guidance follows the selected transport and never guesses a single cause', () {
    final local = ServerIdentity(Uri.parse('https://192.168.20.2'), 'A' * 64);
    final remote = ServerIdentity(Uri.parse('https://example.com'), 'A' * 64);
    final relay = local.withTransport(
      'relay',
      relay: RelayIdentity(
        Uri.parse('https://relay.example.com'),
        'a' * 64,
        'b' * 43,
      ),
    );
    expect(
      pairingFailureMessage(TimeoutException('private'), local),
      contains('同一局域网'),
    );
    expect(
      pairingFailureMessage(const SocketException('private'), local),
      contains('防火墙'),
    );
    expect(
      pairingFailureMessage(TimeoutException('private'), remote),
      contains('安全组'),
    );
    expect(
      pairingFailureMessage(TimeoutException('private'), remote),
      isNot(contains('同一局域网')),
    );
    expect(
      pairingFailureMessage(TimeoutException('private'), relay),
      contains('中继连接'),
    );
    for (final failure in [
      const HandshakeException('private'),
      ApiFailure('invalid_pairing_secret'),
    ]) {
      final message = pairingFailureMessage(failure, local);
      expect(message, isNot(contains('同一局域网')));
      expect(message, isNot(contains('private')));
    }
    expect(
      pairingFailureMessage(
        const FormatException('private', 'secret-json'),
        local,
      ),
      isNot(contains('secret-json')),
    );
    expect(
      pairingFailureMessage(
        const StorageFailure(FailureSource.identity, StorageOperation.write),
        local,
      ),
      contains('手机上的配对'),
    );
  });
}
