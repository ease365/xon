import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'local_cache.dart';
import 'transactional_cache.dart';
import '../errors/failure_details.dart';

class SqliteCache implements TransactionalCache {
  final Database database;
  SqliteCache(this.database);
  static Future<SqliteCache> open() => guardStorage(
    FailureSource.cache,
    StorageOperation.open,
    () async => SqliteCache(
      await openDatabase(
        p.join(await getDatabasesPath(), 'xon.sqlite'),
        version: 1,
        onCreate: (db, _) => db.execute(
          'CREATE TABLE cache (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
        ),
      ),
    ),
  );
  @override
  Future<T> transaction<T>(Future<T> Function(LocalCache cache) action) =>
      guardStorage(
        FailureSource.cache,
        StorageOperation.write,
        () => database.transaction((txn) => action(_SqliteRows(txn))),
      );
  @override
  Future<dynamic> read(String key) => guardStorage(
    FailureSource.cache,
    StorageOperation.read,
    () => database.transaction(
      (txn) => _SqliteRows(txn).read(key),
      exclusive: false,
    ),
  );
  @override
  Future<void> write(String key, dynamic value) =>
      _SqliteRows(database).write(key, value);
  @override
  Future<List<String>> keysWithPrefix(String prefix) =>
      _SqliteRows(database).keysWithPrefix(prefix);
  Future<Set<String>> attachmentPaths() => guardStorage(
    FailureSource.cache,
    StorageOperation.read,
    () => database.transaction(
      (txn) => _SqliteRows(txn).attachmentPaths(),
      exclusive: false,
    ),
  );
  @override
  Future<bool> hasPendingSends(String computer) =>
      _SqliteRows(database).hasPendingSends(computer);

  @override
  Future<void> clear({String? computer}) =>
      _SqliteRows(database).clear(computer: computer);
}

class _SqliteRows implements LocalCache {
  final DatabaseExecutor database;
  _SqliteRows(this.database);
  Future<Set<String>> attachmentPaths() async {
    final keys = await database.query(
      'cache',
      columns: ['key'],
      where: "(key >= 'attachments:' AND key < 'attachments;') OR key GLOB '*:pending:*'",
    );
    final paths = <String>{};
    for (final row in keys) {
      final key = row['key'] as String;
      final value = await read(key);
      final attachments = key.startsWith('attachments:')
          ? value as List
          : (value as Map)['attachments'] as List? ?? const [];
      for (final attachment in attachments) {
        paths.add((attachment as Map)['path'] as String);
      }
    }
    return paths;
  }

  @override
  Future<dynamic> read(String key) => guardStorage(
    FailureSource.cache,
    StorageOperation.read,
    () async {
      // Android CursorWindow cannot hold a large execution trace in one row.
      // Read bounded Unicode slices in one transaction, including legacy rows.
      const chunkSize = 128 * 1024;
      final rows = await database.rawQuery(
        'SELECT substr(value,1,?) AS chunk,length(value) AS size FROM cache WHERE key=?',
        [chunkSize, key],
      );
      if (rows.isEmpty) return null;
      final size = rows.first['size'] as int;
      final text = StringBuffer(rows.first['chunk'] as String);
      for (var offset = chunkSize + 1; offset <= size; offset += chunkSize) {
        final next = await database.rawQuery(
          'SELECT substr(value,?,?) AS chunk FROM cache WHERE key=?',
          [offset, chunkSize, key],
        );
        text.write(next.single['chunk'] as String);
      }
      return jsonDecode(text.toString());
    },
  );

  @override
  Future<List<String>> keysWithPrefix(String prefix) => guardStorage(
    FailureSource.cache,
    StorageOperation.read,
    () async {
      // The managed key prefixes end in a colon. This range uses the key index
      // and avoids treating characters in a conversation ID as a pattern.
      if (!prefix.endsWith(':')) throw ArgumentError.value(prefix, 'prefix');
      final end = '${prefix.substring(0, prefix.length - 1)};';
      final rows = await database.query(
        'cache',
        columns: ['key'],
        where: 'key >= ? AND key < ?',
        whereArgs: [prefix, end],
      );
      return [for (final row in rows) row['key'] as String];
    },
  );

  @override
  Future<void> write(String key, dynamic value) =>
      guardStorage(FailureSource.cache, StorageOperation.write, () async {
        if (value == null) {
          await database.delete('cache', where: 'key=?', whereArgs: [key]);
          return;
        }
        await database.insert('cache', {
          'key': key,
          'value': jsonEncode(value),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      });

  @override
  Future<bool> hasPendingSends(String computer) =>
      guardStorage(FailureSource.cache, StorageOperation.read, () async {
        final rows = await database.rawQuery(
          'SELECT 1 FROM cache WHERE key GLOB ? OR key GLOB ? LIMIT 1',
          ['$computer:pending:*', '$computer:agent:*:pending:*'],
        );
        return rows.isNotEmpty;
      });

  @override
  Future<void> clear({String? computer}) =>
      guardStorage(FailureSource.cache, StorageOperation.clear, () async {
        if (computer == null) {
          await database.delete('cache');
        } else {
          final scope = '$computer:', attachments = 'attachments:$computer:';
          await database.delete(
            'cache',
            where: 'substr(key,1,?)=? OR substr(key,1,?)=?',
            whereArgs: [scope.length, scope, attachments.length, attachments],
          );
        }
      });
}
