import 'dart:async';
import 'dart:io';

import 'package:xon/data.dart';
import 'package:flutter_test/flutter_test.dart';

class ConnectingApi extends PinnedServerApi {
  final connecting = Completer<WebSocket>();
  ConnectingApi()
    : super(ServerIdentity(Uri.parse('https://192.168.0.1:8765'), 'A' * 64));
  @override
  Future<WebSocket> connectSocket(String path) => connecting.future;
}

void main() {
  test(
    'cancelling an opening event connection consumes its late socket failure',
    () async {
      final api = ConnectingApi();
      addTearDown(api.close);
      final failures = <Object>[];
      final subscription = api
          .events('c1', 0)
          .listen((_) {}, onError: failures.add);
      await Future<void>.delayed(Duration.zero);
      final cancellation = subscription.cancel();
      api.connecting.completeError(
        const SocketException('Connection aborted after navigation'),
      );
      await cancellation;
      await Future<void>.delayed(Duration.zero);
      expect(failures, isEmpty);
    },
  );
}
