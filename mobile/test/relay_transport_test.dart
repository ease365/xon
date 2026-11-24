import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xon/data.dart';
import 'package:xon/speech.dart';

void main() {
  test('relay carries pinned HTTPS, replay subscriptions, binary streams and ordinary speech', () async {
    final process = await Process.start('node', [
      'scripts/relay-fixture.mjs',
    ], workingDirectory: Directory.current.parent.path);
    unawaited(process.stderr.drain<void>());
    addTearDown(() async {
      process.kill(ProcessSignal.sigterm);
      await process.exitCode.timeout(
        const Duration(seconds: 10),
        onTimeout: () {
          process.kill(ProcessSignal.sigkill);
          return -1;
        },
      );
    });
    final line = await process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first
        .timeout(const Duration(seconds: 15));
    final fixture = jsonDecode(line) as Json;
    final identity = ServerIdentity.fromJson({
      ...fixture['identity'] as Json,
      'url': 'https://fixture.invalid',
    });
    final api = PinnedServerApi(identity);
    addTearDown(api.close);
    expect(await api.request('GET', '/v1/host'), {
      'name': 'Xon fixture',
      'protocolVersion': 1,
    });
    final ipv6 = PinnedServerApi(
      ServerIdentity(
        Uri.parse('https://[::1]'),
        identity.fingerprint,
        token: identity.token,
        deviceId: identity.deviceId,
        relay: identity.relay,
        transport: 'relay',
      ),
    );
    addTearDown(ipv6.close);
    expect((await ipv6.request('GET', '/v1/host'))['name'], 'Xon fixture');
    final payload = {'text': '正文' * 100000};
    final echoed = await api.request('POST', '/v1/echo', payload);
    expect(echoed['text'] == payload['text'], true);
    final events = await api
        .events('fixture-conversation', 37)
        .first
        .timeout(const Duration(seconds: 5));
    expect(events['afterSeq'], 37);
    final socket = await api.connectSocket('/v1/echo-ws');
    final binary = socket.first;
    final bytes = Uint8List.fromList(
      List.generate(200000, (index) => index % 256),
    );
    socket.add(bytes);
    expect(await binary, bytes);
    await socket.close();

    final before = (await api.request('GET', '/v1/metrics'))['requests'] as int;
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
      wrong.request('POST', '/v1/pair', {'secret': 'must-not-leave-tls'}),
      throwsA(isA<HandshakeException>()),
    );
    expect((await api.request('GET', '/v1/metrics'))['requests'], before + 1);

    final speech = PinnedSpeechTransport();
    expect(
      await speech.synthesize(identity, '测试'),
      utf8.encode('fixture-audio'),
    );
    final recognition = await speech.recognize(identity);
    final finalText = recognition.events.firstWhere(
      (event) => event['type'] == 'final',
    );
    recognition.write(Uint8List(6400));
    recognition.finish();
    expect(
      (await finalText.timeout(const Duration(seconds: 5)))['text'],
      '测试听写',
    );
    await recognition.close();

    final target = ServerIdentity.fromJson(fixture['pairing'] as Json);
    final pairingApi = PinnedServerApi(target);
    addTearDown(pairingApi.close);
    final paired = await pairingApi.request('POST', '/v1/pair', {
      'secret': (fixture['pairing'] as Json)['secret'],
    });
    expect(paired['relay'], isA<Map>());
    expect(
      (paired['relay'] as Json)['credential'],
      isNot(target.relay!.credential),
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('legacy computer identity defaults to LAN and relay settings remain separate from its cache identity', () {
    final legacy = ServerIdentity.fromJson({
      'url': 'https://192.168.1.2:8765',
      'fingerprint': 'A' * 64,
      'token': 'fixture',
      'deviceId': 'phone',
    });
    expect(legacy.transport, 'lan');
    final relay = RelayIdentity.fromJson({
      'url': 'https://relay.example.test',
      'hostId': 'a' * 64,
      'credential': 'r' * 43,
    });
    final remote = legacy.withTransport('relay', relay: relay);
    expect(remote.fingerprint, legacy.fingerprint);
    expect(remote.localNetwork, false);
    expect(
      ServerIdentity.fromJson(remote.toJson()).relay!.credential,
      relay.credential,
    );
    expect(remote.withTransport('lan').localNetwork, true);
    expect(
      () => RelayIdentity.fromJson({
        'url': 'http://relay.example.test',
        'hostId': 'a' * 64,
        'credential': 'r' * 43,
      }),
      throwsFormatException,
    );
  });
}
