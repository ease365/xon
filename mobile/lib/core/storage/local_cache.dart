abstract class LocalCache {
  Future<dynamic> read(String key);
  /// List keys in a namespace whose prefix ends with a colon.
  Future<List<String>> keysWithPrefix(String prefix);
  Future<void> write(String key, dynamic value);
  Future<bool> hasPendingSends(String computer);
  Future<void> clear({String? computer});
}
