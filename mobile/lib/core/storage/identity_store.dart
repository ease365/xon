import '../network/server_identity.dart';

class ComputerPairings {
  final List<ServerIdentity> computers;
  final String? activeFingerprint;

  const ComputerPairings.empty()
    : computers = const [],
      activeFingerprint = null;

  ComputerPairings(Iterable<ServerIdentity> computers, this.activeFingerprint)
    : computers = List.unmodifiable(computers);

  ServerIdentity? get active => computers
      .where((computer) => computer.fingerprint == activeFingerprint)
      .firstOrNull;
}

abstract class IdentityStore {
  Future<ComputerPairings> read();
  Future<void> write(ComputerPairings pairings);
}
