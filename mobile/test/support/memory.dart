import 'package:xon/data.dart';

class MemoryCache implements LocalCache {
  final values = <String, dynamic>{};
  @override
  Future<dynamic> read(String key) async => values[key];
  @override
  Future<void> write(String key, dynamic value) async {
    values[key] = value;
  }

  @override
  Future<void> clear() async => values.clear();
}

class MemoryIdentity implements IdentityStore {
  ServerIdentity? value;
  @override
  Future<ServerIdentity?> read() async => value;
  @override
  Future<void> write(ServerIdentity? identity) async {
    value = identity;
  }
}
