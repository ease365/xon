import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:xon/controller.dart';
import 'package:xon/core/network/relay/p2p_peer.dart';
import 'package:xon/data.dart';
import 'package:xon/settings_screens.dart';

import '../test/support/memory.dart';

ServerIdentity fixtureIdentity() => ServerIdentity.fromJson(
  jsonDecode(const String.fromEnvironment('XON_RELAY_IDENTITY')) as Json,
);

Future<void> waitFor(WidgetTester tester, bool Function() ready) async {
  final watch = Stopwatch()..start();
  while (!ready() && watch.elapsed < const Duration(seconds: 20)) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await tester.pump();
  }
  expect(ready(), isTrue);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native P2P carries pinned HTTPS and WSS over independent channels',
    (tester) async {
      final identity = fixtureIdentity();
      final relay = PinnedServerApi(identity);
      addTearDown(relay.close);
      final peer = P2pPeer(() {});
      addTearDown(peer.close);
      final host = await relay.request('GET', '/v1/host');
      expect(host['p2p'], {'v': 1});
      await peer.establish(relay, null).timeout(const Duration(seconds: 10));
      final api = PinnedServerApi(identity, tunnel: peer.tunnel);
      addTearDown(api.close);
      expect((await api.request('GET', '/v1/host'))['name'], 'Xon fixture');
      peer.finishSignaling();
      relay.close();

      final ws = await api.connectSocket('/v1/echo-ws');
      addTearDown(ws.close);
      final messages = StreamIterator<dynamic>(ws);
      addTearDown(messages.cancel);
      final bytes = Uint8List.fromList([0, 255, 17]);
      final payload = {'text': '正文😀' * 60000};
      final http = api.request('POST', '/v1/echo', payload);
      ws.add(bytes);
      expect(await messages.moveNext(), true);
      expect(messages.current, bytes);
      expect(await http, payload);

      final wrong = PinnedServerApi(
        ServerIdentity(
          identity.url,
          '0' * 64,
          token: identity.token,
          deviceId: identity.deviceId,
          relay: identity.relay,
          transport: 'relay',
        ),
        tunnel: peer.tunnel,
      );
      addTearDown(wrong.close);
      await expectLater(
        wrong.request('GET', '/v1/host'),
        throwsA(isA<HandshakeException>()),
      );
    },
  );

  testWidgets(
    'chat resumes its cursor over relay after the P2P tunnel closes',
    (tester) async {
      final identity = fixtureIdentity();
      final fixture = PinnedServerApi(identity);
      addTearDown(fixture.close);
      final store = MemoryIdentity()..value = identity;
      final controller = ChatController(
        cache: MemoryCache(),
        identities: store,
      );
      addTearDown(controller.dispose);
      await controller.restore();
      await waitFor(tester, () => controller.connectedPathLabel == 'P2P 已连接');
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ComputerConnectionSheet(controller: controller)),
        ),
      );
      expect(find.text('P2P 已连接'), findsOneWidget);
      expect(controller.taskStateConfirmed, isTrue);
      controller.setDraft('保留这条草稿');

      await fixture.request('POST', '/v1/test-event');
      await waitFor(tester, () => controller.conversationSync.seq == 1);
      await fixture.request('POST', '/v1/test-close-peer');
      await fixture.request('POST', '/v1/test-event');
      await waitFor(
        tester,
        () =>
            controller.connectedPathLabel == 'Xon 中继已连接' &&
            !controller.connecting &&
            controller.taskStateConfirmed &&
            controller.conversationSync.seq == 2,
      );
      await tester.pumpAndSettle();
      expect(find.text('Xon 中继已连接'), findsOneWidget);
      expect(controller.draft, '保留这条草稿');
      expect((await store.read()).active?.transport, 'relay');
    },
  );

  testWidgets('reachable host address takes priority over ICE', (tester) async {
    final fixture = fixtureIdentity();
    final store = MemoryIdentity()
      ..value = ServerIdentity(
        fixture.url.replace(host: '10.0.2.2'),
        fixture.fingerprint,
        token: fixture.token,
        deviceId: fixture.deviceId,
        relay: fixture.relay,
        transport: 'relay',
      );
    final controller = ChatController(cache: MemoryCache(), identities: store);
    addTearDown(controller.dispose);
    await controller.restore();
    await waitFor(tester, () => controller.connectedPathLabel == '已直连');
    expect(controller.currentConnectionAddress, store.value?.url);
    expect((await store.read()).active?.transport, 'relay');
  });
}
