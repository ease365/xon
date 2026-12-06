import 'dart:async';
import 'dart:convert';

import 'package:xon/controller.dart';
import 'package:xon/data.dart';

import 'agents.dart';

class ComputerBackend extends AgentsBackend {
  final ServerIdentity identity;
  final String name;
  bool offline = false;
  Completer<void>? hostRequested, hostGate;

  ComputerBackend(
    String host,
    String fingerprint,
    this.name, {
    RelayIdentity? relay,
  }) : identity = ServerIdentity(
         Uri.https(host),
         fingerprint,
         token: 'fake-token-$host',
         deviceId: 'fake-phone-$host',
         relay: relay,
       );

  String get pairing => _pairingCode(null);
  String get relayPairing => _pairingCode(identity.relay!);

  String _pairingCode(RelayIdentity? relay) => jsonEncode({
    'type': 'xon-pair',
    'protocolVersion': 1,
    'url': identity.url.origin,
    'fingerprint': identity.fingerprint,
    'secret': 'fake-pairing',
    if (relay != null) ...{'transport': 'relay', 'relay': relay.toJson()},
  });

  String get prefix => identity.fingerprint;
}

class ComputerApi extends AgentsApi {
  final ComputerBackend computer;
  final ServerIdentity identity;
  ComputerApi(this.computer, this.identity) : super(computer);

  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (computer.offline) throw ApiFailure('connection_required');
    if (path == '/v1/pair') {
      computer.calls.add('$method $path');
      if (body?['secret'] != 'fake-pairing') {
        throw ApiFailure('invalid_pairing_secret');
      }
      return {
        'deviceId': computer.identity.deviceId,
        'token': computer.identity.token,
        if (computer.identity.relay != null)
          'relay': computer.identity.relay!.toJson(),
      };
    }
    if (identity.token != computer.identity.token) {
      throw ApiFailure('unauthorized');
    }
    if (path == '/v1/relay') {
      final relay = computer.identity.relay;
      if (relay == null) throw ApiFailure('relay_unavailable');
      return relay.toJson();
    }
    if (path == '/v1/host') {
      computer.hostRequested?.complete();
      await computer.hostGate?.future;
      return {
        ...await super.request(method, path, body),
        'computer': {'accountName': computer.name},
      };
    }
    return super.request(method, path, body);
  }
}

ChatController computerController(
  LocalCache cache,
  IdentityStore store,
  List<ComputerBackend> computers,
) => ChatController(
  cache: cache,
  identities: store,
  apiFactory: (identity) => ComputerApi(
    computers.singleWhere(
      (computer) => computer.prefix == identity.fingerprint,
    ),
    identity,
  ),
);
