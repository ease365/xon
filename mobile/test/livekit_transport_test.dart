// ignore_for_file: implementation_imports, invalid_use_of_internal_member
import 'dart:io';

import 'package:xon/data.dart';
import 'package:xon/features/voice/livekit_transport.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart';
import 'package:livekit_client/src/core/signal_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('actual LiveKit signaling pins initial and reconnect TLS before any token bytes, including SDK HTTPS validation', () async {
    final originalOverrides = HttpOverrides.current;
    final directory = await Directory.systemTemp.createTemp('xon-livekit-pin-');
    final key = '${directory.path}/key.pem',
        cert = '${directory.path}/cert.pem',
        der = '${directory.path}/cert.der';
    final generated = await Process.run('openssl', [
      'req',
      '-x509',
      '-newkey',
      'rsa:2048',
      '-nodes',
      '-keyout',
      key,
      '-out',
      cert,
      '-days',
      '1',
      '-subj',
      '/CN=not-the-LAN-address',
    ]);
    expect(generated.exitCode, 0);
    expect(
      (await Process.run('openssl', [
        'x509',
        '-in',
        cert,
        '-outform',
        'der',
        '-out',
        der,
      ])).exitCode,
      0,
    );
    final fingerprint = sha256
        .convert(await File(der).readAsBytes())
        .toString()
        .toUpperCase();
    final context = SecurityContext()
      ..useCertificateChain(cert)
      ..usePrivateKey(key);
    final server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      context,
    );
    var requests = 0;
    final sockets = <WebSocket>[];
    server.listen((request) async {
      requests++;
      if (WebSocketTransformer.isUpgradeRequest(request)) {
        final socket = await WebSocketTransformer.upgrade(request);
        sockets.add(socket);
      } else {
        request.response.statusCode = 200;
        await request.response.close();
      }
    });
    final url = Uri.parse('https://127.0.0.1:${server.port}');
    final good = ServerIdentity(url, fingerprint),
        bad = ServerIdentity(url, '0' * 64);
    Future<void> connect(
      ServerIdentity identity, {
      bool reconnect = false,
    }) async {
      final client = SignalClient(pinnedLiveKitConnector(identity));
      try {
        await withLiveKitPin(
          identity,
          () => client.connect(
            url.replace(scheme: 'wss', path: '/v1/livekit').toString(),
            'isolated-token',
            connectOptions: const ConnectOptions(),
            roomOptions: const RoomOptions(),
            reconnect: reconnect,
          ),
        );
      } finally {
        await client.dispose();
      }
    }

    try {
      await connect(good);
      await connect(good, reconnect: true);
      expect(requests, 2);
      await expectLater(connect(bad), throwsA(anything));
      await expectLater(connect(bad, reconnect: true), throwsA(anything));
      expect(
        requests,
        2,
        reason:
            'neither WSS nor validation HTTPS may send tokens to a wrong pin',
      );
      expect(HttpOverrides.current, same(originalOverrides));
    } finally {
      for (final socket in sockets) {
        await socket.close();
      }
      await server.close(force: true);
      await directory.delete(recursive: true);
    }
  });
}
