import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:xon/data.dart';
import 'package:xon/features/assistant/assistant_standby.dart';

const certificate = String.fromEnvironment('XON_TEST_CERT');
const privateKey = String.fromEnvironment('XON_TEST_CERT_KEY');
const fingerprint = String.fromEnvironment('XON_TEST_CERT_SHA256');

Future<void> waitForStandby(bool Function(Json) ready) async {
  final end = DateTime.now().add(const Duration(seconds: 15));
  while (DateTime.now().isBefore(end)) {
    if (ready(await AssistantStandby.state())) return;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  throw StateError('Android 待命状态未更新');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Android standby authenticates, shows an offer and removes it when handled',
    (tester) async {
      await tester.runAsync(() async {
        final context = SecurityContext()
          ..useCertificateChainBytes(base64Decode(certificate))
          ..usePrivateKeyBytes(base64Decode(privateKey));
        final server = await HttpServer.bindSecure(
          InternetAddress.loopbackIPv4,
          0,
          context,
        );
        final connected = Completer<WebSocket>();
        server.listen((request) async {
          if (request.uri.path == '/v1/assistant/events' &&
              request.headers.value(HttpHeaders.authorizationHeader) ==
                  'Bearer test-only') {
            connected.complete(await WebSocketTransformer.upgrade(request));
          } else {
            request.response.statusCode = 401;
            await request.response.close();
          }
        });
        try {
          final identity = ServerIdentity(
            Uri.parse('https://127.0.0.1:${server.port}'),
            fingerprint,
            token: 'test-only',
            deviceId: 'test-device',
          );
          expect(await AssistantStandby.start(identity), isTrue);
          final socket = await connected.future.timeout(
            const Duration(seconds: 15),
          );
          socket.add(
            jsonEncode({
              'type': 'assistant.calls',
              'cursor': 1,
              'calls': [
                {
                  'id': 'e03290ca-9525-428a-95b4-ebd5e41c6944',
                  'kind': 'question',
                  'ringUntil': DateTime.fromMillisecondsSinceEpoch(
                    DateTime.now().millisecondsSinceEpoch + 25000,
                    isUtc: true,
                  ).toIso8601String(),
                },
              ],
            }),
          );
          await waitForStandby(
            (state) => state['online'] == true && state['incoming'] == true,
          );
          socket.add(
            jsonEncode({'type': 'assistant.calls', 'cursor': 2, 'calls': []}),
          );
          await waitForStandby(
            (state) => state['online'] == true && state['incoming'] == false,
          );
        } finally {
          await AssistantStandby.stop();
          await waitForStandby((state) => state['running'] == false);
          await server.close(force: true);
        }
      });
    },
    skip: certificate.isEmpty || privateKey.isEmpty || fingerprint.isEmpty,
  );
}
