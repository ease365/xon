import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../json.dart';
import '../network/server_identity.dart';
import 'identity_store.dart';
import '../errors/failure_details.dart';

class SecureIdentityStore implements IdentityStore {
  final FlutterSecureStorage storage;
  SecureIdentityStore({FlutterSecureStorage? storage})
    : storage = storage ?? const FlutterSecureStorage();
  @override
  Future<ComputerPairings> read() =>
      guardStorage(FailureSource.identity, StorageOperation.read, () async {
        final raw = await storage.read(key: 'xon_host');
        if (raw == null) return const ComputerPairings.empty();
        final value = jsonDecode(raw) as Json;
        if (!value.containsKey('version')) {
          final computer = ServerIdentity.fromJson(value);
          return ComputerPairings([computer], computer.fingerprint);
        }
        if (value['version'] != 1) throw const FormatException();
        final computers = (value['computers'] as List)
            .map((entry) => ServerIdentity.fromJson(entry as Json))
            .toList();
        final fingerprints = computers
            .map((computer) => computer.fingerprint)
            .toSet();
        final active = value['activeFingerprint'] as String?;
        if (fingerprints.length != computers.length ||
            (computers.isEmpty
                ? active != null
                : !fingerprints.contains(active))) {
          throw const FormatException();
        }
        return ComputerPairings(computers, active);
      });

  @override
  Future<void> write(ComputerPairings pairings) =>
      guardStorage(FailureSource.identity, StorageOperation.write, () async {
        if (pairings.computers.isEmpty) {
          await storage.delete(key: 'xon_host');
          return;
        }
        await storage.write(
          key: 'xon_host',
          value: jsonEncode({
            'version': 1,
            'activeFingerprint': pairings.activeFingerprint,
            'computers': pairings.computers
                .map((computer) => computer.toJson())
                .toList(),
          }),
        );
      });
}
