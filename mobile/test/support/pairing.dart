import 'dart:async';

import 'package:xon/controller.dart';
import 'package:xon/data.dart';

import 'computers.dart';
import 'memory.dart';

class PairingBackend extends ComputerBackend {
  Completer<void>? pairGate, eventsGate;
  Object? pairFailure;
  int pairCalls = 0, hostCalls = 0;
  bool hostOffline = false;
  PairingBackend({super.relay}) : super('192.168.20.2:8765', 'A' * 64, '测试开发机');
}

class PairingApi extends ComputerApi {
  final PairingBackend pairing;
  PairingApi(this.pairing, ServerIdentity identity) : super(pairing, identity);

  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (path == '/v1/pair') {
      pairing.pairCalls++;
      await pairing.pairGate?.future;
      if (pairing.pairFailure case final Object failure) throw failure;
    }
    if (path == '/v1/host') {
      pairing.hostCalls++;
      if (pairing.hostOffline) throw TimeoutException('fixture host offline');
    }
    return super.request(method, path, body);
  }

  @override
  Stream<Json> events(String id, int seq) async* {
    await pairing.eventsGate?.future;
    yield* super.events(id, seq);
  }
}

ChatController pairingController(
  PairingBackend backend, {
  MemoryIdentity? store,
  MemoryCache? cache,
}) => ChatController(
  cache: cache ?? MemoryCache(),
  identities: store ?? MemoryIdentity(),
  apiFactory: (identity) => PairingApi(backend, identity),
);
