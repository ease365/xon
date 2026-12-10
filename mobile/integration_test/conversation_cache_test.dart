import 'dart:convert';
import 'dart:io';
import 'package:xon/data.dart';
import 'package:xon/core/storage/conversation_cache.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sqflite/sqflite.dart';

class InterruptedCache implements TransactionalCache {
  final SqliteCache delegate;
  final String stopAt;
  InterruptedCache(this.delegate, this.stopAt);
  @override
  Future<T> transaction<T>(Future<T> Function(LocalCache) action) => delegate.transaction((rows) => action(InterruptedRows(rows, stopAt)));
  @override
  Future<dynamic> read(String key) => delegate.read(key);
  @override
  Future<List<String>> keysWithPrefix(String prefix) => delegate.keysWithPrefix(prefix);
  @override
  Future<void> write(String key, dynamic value) => delegate.write(key,value);
  @override
  Future<bool> hasPendingSends(String computer) => delegate.hasPendingSends(computer);
  @override
  Future<void> clear({String? computer}) => delegate.clear(computer: computer);
}
class InterruptedRows implements LocalCache {
  final LocalCache delegate;
  final String stopAt;
  InterruptedRows(this.delegate,this.stopAt);
  @override
  Future<dynamic> read(String key) => delegate.read(key);
  @override
  Future<List<String>> keysWithPrefix(String prefix) => delegate.keysWithPrefix(prefix);
  @override
  Future<void> write(String key,dynamic value) async {
    if (key == stopAt) throw const StorageFailure(FailureSource.cache,StorageOperation.write);
    await delegate.write(key,value);
  }
  @override
  Future<bool> hasPendingSends(String computer) => delegate.hasPendingSends(computer);
  @override
  Future<void> clear({String? computer}) => delegate.clear(computer: computer);
}
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('file SQLite rolls back an interrupted legacy migration and reopens complete split traces', (tester) async {
    final root = await Directory.systemTemp.createTemp('xon-cache-migration-');
    final path = '${root.path}/cache.sqlite';
    var db = await openDatabase(path,singleInstance:false);
    try {
      await db.execute('CREATE TABLE cache (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
      const scope = 'test-host:snapshot:test-conversation';
      final event = <String,dynamic>{'seq':1,'runId':'run','type':'model.request','payload':{'callId':'call','body':'汉😀' * 800000,'tail':'完整结尾'}};
      final legacy = <String,dynamic>{'conversation':{'id':'test-conversation','workspaceId':'test-project'},'seq':1,'messages':[],'executionEvents':{'run':[event]}};
      var cache = SqliteCache(db);
      await cache.write(scope,legacy);
      await cache.write('other:draft',{'text':'保留草稿'});
      final interrupted = ConversationCache(InterruptedCache(cache,scope));
      await expectLater(interrupted.read(scope),throwsA(isA<StorageFailure>()));
      expect(jsonEncode(await cache.read(scope)),jsonEncode(legacy));
      expect(Sqflite.firstIntValue(await db.rawQuery('SELECT count(*) FROM cache')),2);
      await db.close();
      db = await openDatabase(path,singleInstance:false); cache = SqliteCache(db);
      final retry = ConversationCache(cache);
      final local = await retry.read(scope);
      expect(local.snapshot!.containsKey('executionEvents'),isFalse);
      expect(local.summaries['run']?['models'],1);
      final compact = (await db.query('cache',where:'key=?',whereArgs:[scope])).single;
      expect((compact['value'] as String).length,lessThan(1000));
      await db.close();
      db = await openDatabase(path,singleInstance:false); cache = SqliteCache(db);
      final reopened = ConversationCache(cache);
      expect((await reopened.readExecution(scope,'run'))!.events.single,event);
      expect(await cache.read('other:draft'),{'text':'保留草稿'});
      await reopened.remove(scope);
      expect(await reopened.readExecution(scope,'run'),isNull);
      expect(Sqflite.firstIntValue(await db.rawQuery('SELECT count(*) FROM cache')),1);
      // ignore: avoid_print
      print('XON_SPLIT_CACHE_MIGRATION_VERIFIED');
    } finally {await db.close(); await root.delete(recursive:true);}
  });
}
