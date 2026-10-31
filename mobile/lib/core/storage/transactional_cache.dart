import 'local_cache.dart';

/// Production caches provide atomic updates across chat metadata and trace rows.
abstract interface class TransactionalCache implements LocalCache {
  Future<T> transaction<T>(Future<T> Function(LocalCache cache) action);
}
