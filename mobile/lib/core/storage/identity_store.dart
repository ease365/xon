import '../network/server_identity.dart';

abstract class IdentityStore {
  Future<ServerIdentity?> read();
  Future<void> write(ServerIdentity? identity);
}
