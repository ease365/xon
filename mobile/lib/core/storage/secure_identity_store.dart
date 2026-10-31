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
  Future<ServerIdentity?> read() =>
      guardStorage(FailureSource.identity, StorageOperation.read, () async {
        final value = await storage.read(key: 'xon_host');
        return value == null
            ? null
            : ServerIdentity.fromJson(jsonDecode(value) as Json);
      });

  @override
  Future<void> write(ServerIdentity? identity) =>
      guardStorage(FailureSource.identity, StorageOperation.write, () async {
        if (identity == null) {
          await storage.delete(key: 'xon_host');
          return;
        }
        await storage.write(
          key: 'xon_host',
          value: jsonEncode(identity.toJson()),
        );
      });
}
