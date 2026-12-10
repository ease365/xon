import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:xon/controller.dart';
import 'package:xon/main.dart';
import 'package:xon/execution_process.dart';
import 'package:xon/data.dart';
import 'package:xon/core/storage/conversation_cache.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/atomic_cache.dart';
import 'support/memory.dart';
import 'support/server_api.dart';

const scope = 'host:snapshot:c1';
Json event(int seq, String type, {String body = '正文', String run = 'r1'}) => {
  'seq': seq,
  'runId': run,
  'conversationId': 'c1',
  'type': type,
  'payload': {'callId': 'call-$run', 'body': body},
};
Json snapshot({Map<String, List<Json>>? traces}) => {
  'conversation': {'id': 'c1', 'workspaceId': 'project'},
  'seq': 2,
  'messages': [
    {'id': 'm1', 'role': 'assistant', 'runId': 'r1', 'text': '回答'},
  ],
  'runs': [
    {'id': 'r1', 'status': 'completed'},
  ],
  'executionEvents': ?traces,
};

void main() {
  test('migration verifies all events before removing inline bodies and reads traces lazily after reopen', () async {
    final cache = AtomicMemoryCache();
    final first = event(1, 'model.request', body: '汉😀' * 20000),
        second = event(2, 'model.response');
    await cache.write(
      scope,
      snapshot(
        traces: {
          'r1': [first, second],
          'empty': [],
        },
      ),
    );
    await cache.write('unrelated:draft', '保留');
    final repository = ConversationCache(cache);
    final local = await repository.read(scope);
    expect(local.snapshot!.containsKey('executionEvents'), isFalse);
    expect(local.summaries['r1']?['models'], 1);
    expect(local.summaries['empty']?['complete'], isTrue);
    expect((await repository.readExecution(scope, 'r1'))!.events, [
      first,
      second,
    ]);
    cache.reset();
    final reopened = ConversationCache(cache);
    await reopened.read(scope);
    expect(
      cache.reads.any((key) => key.contains(':execution:event:')),
      isFalse,
    );
    expect((await reopened.readExecution(scope, 'r1'))!.events, [
      first,
      second,
    ]);
    expect(await cache.read('unrelated:draft'), '保留');
  });
  test(
    'previous split traces migrate on demand and roll back atomically',
    () async {
      final cache = AtomicMemoryCache();
      final first = event(1, 'model.request');
      final digest = sha256.convert(utf8.encode(jsonEncode(first))).toString();
      final legacyBody = '$scope:execution:event:r1:$digest';
      const legacyRun = '$scope:execution:run:r1';
      final summary = {'models': 1, 'tools': 0, 'steps': 1, 'complete': true};
      await cache.write('$scope:execution:index:v1', {
        'version': 1,
        'runs': {'r1': summary},
      });
      await cache.write(legacyBody, first);
      await cache.write(legacyRun, {
        'complete': true,
        'entries': {
          'seq:1': {'seq': 1, 'digest': digest, 'order': 0},
        },
        'steps': {'model:call-r1': 'model'},
      });
      final original = Map.of(cache.values);
      cache.reset(failAt: 2);
      final repo = ConversationCache(cache);
      expect((await repo.read(scope)).summaries['r1'], summary);
      await expectLater(
        repo.readExecution(scope, 'r1'),
        throwsA(isA<StorageFailure>()),
      );
      expect(cache.values, original);
      cache.reset();
      expect((await repo.readExecution(scope, 'r1'))!.events, [first]);
      expect(await cache.read(legacyBody), isNull);
      await repo.saveExecution(scope, 'r1', [
        first,
        event(2, 'model.response'),
      ], complete: true);
      expect((await repo.read(scope)).summaries['r1'], summary);
      expect(
        (await repo.readExecution(scope, 'r1'))!.events.map((e) => e['seq']),
        [1, 2],
      );
    },
  );

  test(
    'appending a new event does not read or rewrite older slot indexes',
    () async {
      final cache = AtomicMemoryCache(), repo = ConversationCache(cache);
      await repo.saveExecution(scope, 'r1', [
        for (var i = 1; i <= 200; i++) event(i, 'model.request'),
      ], complete: true);
      cache.reset();
      repo.append(scope, 'r1', event(201, 'model.response'));
      await repo.flush();
      expect(cache.reads.where((key) => key.contains(':execution:slot:')), [
        '$scope:execution:slot:r1:seq:201',
      ]);
      expect(cache.writes.where((key) => key.contains(':execution:slot:')), [
        '$scope:execution:slot:r1:seq:201',
      ]);
      expect(
        jsonEncode(cache.values['$scope:execution:run:r1']).length,
        lessThan(140),
      );
    },
  );
  test('failure at every migration write rolls back; retry keeps exact old content', () async {
    final legacy = snapshot(
      traces: {
        'r1': [event(1, 'model.request'), event(2, 'model.response')],
        'r2': [event(3, 'tool.started', run: 'r2')],
      },
    );
    final reference = AtomicMemoryCache();
    await reference.write(scope, legacy);
    await ConversationCache(reference).read(scope);
    final writes = reference.writes.length;
    for (var failAt = 1; failAt <= writes; failAt++) {
      final cache = AtomicMemoryCache();
      await cache.write(scope, legacy);
      cache.reset(failAt: failAt);
      await expectLater(
        ConversationCache(cache).read(scope),
        throwsA(isA<StorageFailure>()),
      );
      expect(cache.values, {scope: legacy}, reason: 'abort $failAt');
      cache.reset();
      final retry = ConversationCache(cache);
      await retry.read(scope);
      expect(
        (await retry.readExecution(scope, 'r1'))!.events,
        legacy['executionEvents']['r1'],
      );
      expect(
        (await retry.readExecution(scope, 'r2'))!.events,
        legacy['executionEvents']['r2'],
      );
    }
  });
  test(
    'unsupported legacy data is retained and never silently stripped',
    () async {
      final cache = AtomicMemoryCache();
      final legacy = {
        ...snapshot(),
        'executionEvents': ['unknown legacy data'],
      };
      await cache.write(scope, legacy);
      await expectLater(
        ConversationCache(cache).read(scope),
        throwsA(isA<StorageFailure>()),
      );
      expect(await cache.read(scope), legacy);
    },
  );
  test(
    'ordinary chat writes and one delta never rewrite prior event bodies',
    () async {
      final cache = AtomicMemoryCache();
      final store = ConversationCache(cache);
      final first = event(1, 'model.request', body: 'LARGE_BODY' * 10000);
      await store.writeSnapshot(scope, snapshot());
      await store.saveExecution(scope, 'r1', [first], complete: true);
      cache.reset();
      await store.writeSnapshot(scope, {...snapshot(), 'seq': 3});
      expect(cache.writes, [scope]);
      expect(jsonEncode(cache.values[scope]), isNot(contains('LARGE_BODY')));
      store.append(scope, 'r1', event(2, 'model.response'));
      await store.flush();
      expect(
        cache.writes.where((key) => key.contains(':execution:event:')).length,
        1,
      );
      expect((await store.readExecution(scope, 'r1'))!.events.length, 2);
      cache.reset();
      await store.saveExecution(scope, 'r1', [
        first,
        event(2, 'model.response'),
      ], complete: true);
      expect(
        cache.writes.any((key) => key.contains(':execution:event:')),
        isFalse,
      );
      store.dispose();
    },
  );
  test('buffered writes survive a failed flush, and delete/clear do not resurrect data', () async {
    final cache = AtomicMemoryCache();
    final repository = ConversationCache(cache);
    await repository.writeSnapshot(scope, snapshot());
    repository.append(scope, 'r1', event(1, 'model.request'));
    cache.reset(failAt: 1);
    await expectLater(repository.flush(), throwsA(isA<StorageFailure>()));
    cache.reset();
    await repository.flush();
    expect((await repository.readExecution(scope, 'r1'))!.events.length, 1);
    repository.append(scope, 'r1', event(2, 'model.response'));
    await repository.remove(scope);
    await repository.flush();
    repository.append(scope, 'r1', event(3, 'model.response'));
    await repository.writeSnapshot(scope, snapshot());
    expect(cache.values.values.where((v) => v != null), isEmpty);
    await repository.writeSnapshot('other:snapshot:c2', snapshot());
    repository.append('other:snapshot:c2', 'r1', event(4, 'model.request'));
    await repository.clear();
    await repository.flush();
    expect(cache.values, isEmpty);
    repository.dispose();
  });
  test('readback verification rejects a silently missing event and retains the legacy row', () async {
    final cache = AtomicMemoryCache()..skipWrite = 1;
    final legacy = snapshot(
      traces: {
        'r1': [event(1, 'model.request')],
      },
    );
    await cache.write(scope, legacy);
    await expectLater(
      ConversationCache(cache).read(scope),
      throwsA(isA<StorageFailure>()),
    );
    expect(cache.values, {scope: legacy});
  });
  test('clear and delete invalidate writes that have not yet entered their transaction', () async {
    final cache = AtomicMemoryCache();
    final repository = ConversationCache(cache);
    final trace = repository.saveExecution(scope, 'r1', [
      event(1, 'model.request'),
    ], complete: true);
    final chat = repository.writeSnapshot(scope, snapshot());
    await repository.clear();
    await Future.wait([trace, chat]);
    expect(cache.values, isEmpty);
    final late = repository.saveExecution(scope, 'r1', [
      event(1, 'model.request'),
    ], complete: true);
    await repository.remove(scope);
    await late;
    expect(cache.values.values.where((v) => v != null), isEmpty);
    repository.dispose();
  });
  testWidgets(
    'offline controller restores metadata only and opens the requested cached trace',
    (tester) async {
      final cache = MemoryCache(),
          identity = MemoryIdentity()
            ..value = ServerIdentity(
              Uri.parse('https://192.168.0.1'),
              'A' * 64,
            );
      final prefix = 'A' * 64;
      await cache.write('$prefix:conversations', [
        {'id': 'c1', 'workspaceId': 'project'},
      ]);
      await cache.write('$prefix:workspaces', [
        {'id': 'project', 'name': '项目'},
      ]);
      final first = event(1, 'model.request', body: '离线完整正文');
      await cache.write(
        '$prefix:snapshot:c1',
        snapshot(
          traces: {
            'r1': [first],
          },
        ),
      );
      final c = ChatController(
        cache: cache,
        identities: identity,
        apiFactory: (_) => UnreachableApi(),
      );
      try {
        await c.restore();
        expect(c.online, isFalse);
        expect(c.executionEvents, isEmpty);
        expect(c.executionSummaries['r1']?['models'], 1);
        await tester.pumpWidget(XonApp(controller: c));
        await tester.pumpAndSettle();
        expect(find.text('1 次模型调用'), findsOneWidget);
        await tester.tap(find.byType(ExecutionProcessButton));
        await tester.pumpAndSettle();
        expect(find.byType(ExecutionProcessSheet), findsOneWidget);
        await tester.tap(find.text('01 · 模型调用'));
        await tester.pumpAndSettle();
        expect(find.text('离线完整正文'), findsOneWidget);
        expect(c.executionEvents['r1'], [first]);
        expect(c.executionLoaded, contains('r1'));
        expect(c.executionLoading, isEmpty);
      } finally {
        c.dispose();
      }
    },
  );
}
