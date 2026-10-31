import 'dart:convert';

import 'package:xon/data.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('large legacy cache rows survive the Android CursorWindow limit', (
    tester,
  ) async {
    // An isolated in-memory DB: never open pairing or the user's cache.
    final db = await openDatabase(inMemoryDatabasePath, singleInstance: false);
    try {
      await db.execute(
        'CREATE TABLE cache (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
      );
      final value = {
        'text': '汉😀' * 800000,
        'end': '完整结尾',
        'list': [1, true],
      };
      final encoded = jsonEncode(value);
      // Simulate the original cache layout, including an already oversized row.
      await db.insert('cache', {'key': 'large', 'value': encoded});
      await expectLater(
        db.query('cache', where: 'key=?', whereArgs: ['large']),
        throwsA(
          isA<DatabaseException>().having(
            (e) => e.toString().contains('Row too big'),
            'CursorWindow failure',
            true,
          ),
        ),
      );
      final cache = SqliteCache(db);
      expect(
        jsonEncode(await cache.read('large')) == encoded,
        true,
        reason: 'Every Unicode character and final field must survive chunk boundaries',
      );
      await cache.write('large', value);
      expect(jsonEncode(await cache.read('large')) == encoded, true);
      await cache.write('small', {'value': '正常'});
      expect(await cache.read('small'), {'value': '正常'});
      expect(await cache.read('missing'), isNull);
      await cache.write('large', null);
      expect(await cache.read('large'), isNull);
      // A compact fixed marker remains useful if the Flutter driver fails later.
      // ignore: avoid_print
      print('XON_LARGE_CACHE_ROW_VERIFIED');
    } finally {
      await db.close();
    }
  });
  testWidgets(
    'cache boundary distinguishes malformed rows and closed databases',
    (tester) async {
      final db = await openDatabase(
        inMemoryDatabasePath,
        singleInstance: false,
      );
      final cache = SqliteCache(db);
      await db.execute(
        'CREATE TABLE cache (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
      );
      await db.insert('cache', {'key': 'bad', 'value': 'private invalid JSON'});
      await expectLater(
        cache.read('bad'),
        throwsA(
          isA<StorageFailure>()
              .having((f) => f.source, 'source', FailureSource.cache)
              .having((f) => f.operation, 'operation', StorageOperation.read)
              .having(
                (f) => f.toString(),
                'redacted',
                isNot(contains('private')),
              ),
        ),
      );
      // Failure must not remove the malformed row or unrelated cache entries.
      expect((await db.query('cache')).single['value'], 'private invalid JSON');
      await cache.write('good', {'text': '保留'});
      expect(await cache.read('good'), {'text': '保留'});
      await db.close();
      for (final operation in [
        StorageOperation.read,
        StorageOperation.write,
        StorageOperation.clear,
      ]) {
        final Future<dynamic> result = switch (operation) {
          StorageOperation.read => cache.read('good'),
          StorageOperation.write => cache.write('good', {}),
          _ => cache.clear(),
        };
        await expectLater(
          result,
          throwsA(
            isA<StorageFailure>().having(
              (f) => f.operation,
              'operation',
              operation,
            ),
          ),
        );
      }
    },
  );
}
