import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xon/data.dart';
import 'package:xon/connection_diagnostics.dart';

void main() {
  test(
    'a wrong certificate pin blocks HTTP before the pairing secret is sent',
    () async {
      final root = await Directory.systemTemp.createTemp('xon-pin-test-');
      final key = '${root.path}/key.pem', cert = '${root.path}/cert.pem';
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
        '/CN=localhost',
      ]);
      expect(
        generated.exitCode,
        0,
        reason: 'OpenSSL is required for this isolated TLS test',
      );
      final context = SecurityContext()
        ..useCertificateChain(cert)
        ..usePrivateKey(key);
      final server = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        context,
      );
      var requests = 0;
      server.listen((request) async {
        requests++;
        await request.drain<void>();
        if (request.uri.path == '/v1/events') {
          final socket = await WebSocketTransformer.upgrade(request);
          socket.listen((_) async {
            socket.add(
              jsonEncode({
                'type': 'subscribed',
                'conversationId': 'private-conversation',
              }),
            );
            await socket.close(1001, 'private-close-reason');
          });
          return;
        }
        request.response.headers.contentType = ContentType.json;
        if (request.uri.path == '/invalid') {
          request.response.write('private invalid response');
          await request.response.close();
          return;
        }
        if (request.uri.path == '/unauthorized') {
          request.response.statusCode = 401;
          request.response.write('{"error":"unauthorized"}');
          await request.response.close();
          return;
        }
        request.response.write('{"ok":true}');
        await request.response.close();
      }, onError: (_) {});
      final pem = await File(cert).readAsString();
      final der = base64Decode(
        pem
            .split('\n')
            .where((line) => line.isNotEmpty && !line.startsWith('-----'))
            .join(),
      );
      final url = Uri.parse('https://127.0.0.1:${server.port}');
      final journal = ConnectionDiagnostics();
      final wrong = PinnedServerApi(
        ServerIdentity(url, '0' * 64),
        diagnostics: journal,
      );
      final right = PinnedServerApi(
        ServerIdentity(url, sha256.convert(der).toString().toUpperCase()),
        diagnostics: journal,
      );
      addTearDown(() async {
        wrong.close();
        right.close();
        await server.close(force: true);
        await root.delete(recursive: true);
      });
      await expectLater(
        wrong.request('POST', '/v1/pair', {'secret': 'test-only'}),
        throwsA(isA<HandshakeException>()),
      );
      expect(requests, 0);
      expect(await right.request('POST', '/v1/pair', {'secret': 'test-only'}), {
        'ok': true,
      });
      expect(requests, 1);
      expect(
        journal.entries.any((entry) => entry['event'] == 'tls_pin_rejected'),
        true,
      );
      final tlsFailure = journal.entries.firstWhere(
        (entry) => entry['event'] == 'http_failed',
      );
      expect(tlsFailure['stage'], 'connect_tls');
      expect(tlsFailure['error'], 'tls_handshake');
      await expectLater(
        right.request('GET', '/invalid'),
        throwsA(isA<FormatException>()),
      );
      expect(journal.entries.last['stage'], 'decode');
      await expectLater(
        right.request('GET', '/unauthorized'),
        throwsA(isA<ApiFailure>()),
      );
      expect(journal.entries.last['status'], 401);
      expect(journal.entries.last['error'], 'unauthorized');
      final events = <Json>[];
      final errors = <Object>[];
      final closed = Completer<void>();
      right
          .events('private-conversation', 0)
          .listen(events.add, onError: errors.add, onDone: closed.complete);
      await closed.future.timeout(const Duration(seconds: 5));
      expect(events.single['type'], 'subscribed');
      expect(errors.single, isA<EventConnectionFailure>());
      expect(
        journal.entries.any((entry) => entry['event'] == 'events_subscribed'),
        true,
      );
      expect(
        journal.entries.firstWhere(
          (entry) => entry['event'] == 'events_closed',
        )['closeCode'],
        1001,
      );
      expect(journal.export(), isNot(contains('private')));
      expect(journal.export(), isNot(contains('test-only')));
    },
  );
}
