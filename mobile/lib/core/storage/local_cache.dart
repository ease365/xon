abstract class LocalCache {
  Future<dynamic> read(String key);
  Future<void> write(String key, dynamic value);
  Future<bool> hasPendingSends(String computer);
  Future<void> clear({String? computer});
}
