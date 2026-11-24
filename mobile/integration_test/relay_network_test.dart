import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:xon/data.dart';
import 'package:xon/speech.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native TLS and WSS relay transport with isolated host and speech fixtures',
    (tester) async {
      final identity = ServerIdentity.fromJson(
        jsonDecode(const String.fromEnvironment('XON_RELAY_IDENTITY')) as Json,
      );
      final api = PinnedServerApi(identity);
      addTearDown(api.close);
      final host = await api.request('GET', '/v1/host');
      expect(host['name'], 'Xon fixture');
      final payload = {'text': '正文😀' * 20000};
      final echoed = await api.request('POST', '/v1/echo', payload);
      expect(echoed['text'] == payload['text'], true);
      final event = await api.events('fixture-conversation', 41).first;
      expect(event['afterSeq'], 41);
      final socket = await api.connectSocket('/v1/echo-ws');
      final binary = socket.first;
      socket.add(Uint8List.fromList([0, 255, 17]));
      expect(await binary, [0, 255, 17]);
      await socket.close();
      final wrong = PinnedServerApi(
        ServerIdentity(
          identity.url,
          '0' * 64,
          token: identity.token,
          deviceId: identity.deviceId,
          relay: identity.relay,
          transport: 'relay',
        ),
      );
      addTearDown(wrong.close);
      await expectLater(
        wrong.request('POST', '/v1/pair', {'secret': 'fixture-only'}),
        throwsA(isA<HandshakeException>()),
      );
      final speech = PinnedSpeechTransport();
      expect(
        await speech.synthesize(identity, '测试'),
        utf8.encode('fixture-audio'),
      );
    },
  );
}
