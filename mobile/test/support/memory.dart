import 'package:xon/data.dart';

class MemoryCache implements LocalCache {
  final values = <String, dynamic>{};
  @override
  Future<dynamic> read(String key) async => values[key];
  @override
  Future<List<String>> keysWithPrefix(String prefix) async => [
    for (final key in values.keys)
      if (key.startsWith(prefix)) key,
  ];
  @override
  Future<void> write(String key, dynamic value) async {
    values[key] = value;
  }

  @override
  Future<bool> hasPendingSends(String computer) async {
    final prefix = RegExp(
      '^${RegExp.escape(computer)}:(agent:[^:]+:)?pending:',
    );
    return values.entries.any(
      (entry) => entry.value != null && prefix.hasMatch(entry.key),
    );
  }

  @override
  Future<void> clear({String? computer}) async {
    if (computer == null) {
      values.clear();
    } else {
      values.removeWhere(
        (key, _) =>
            key.startsWith('$computer:') ||
            key.startsWith('attachments:$computer:'),
      );
    }
  }
}

class MemoryIdentity implements IdentityStore {
  ComputerPairings pairings = const ComputerPairings.empty();
  ServerIdentity? get value => pairings.active;
  set value(ServerIdentity? identity) {
    pairings = identity == null
        ? const ComputerPairings.empty()
        : ComputerPairings([identity], identity.fingerprint);
  }

  @override
  Future<ComputerPairings> read() async => pairings;
  @override
  Future<void> write(ComputerPairings pairings) async {
    this.pairings = pairings;
  }
}
