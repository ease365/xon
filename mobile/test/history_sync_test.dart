import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xon/data.dart';
import 'package:xon/features/projects/history_sync_controller.dart';
import 'package:xon/features/projects/history_sync_sheet.dart';

import 'support/history_api.dart';
import 'support/memory.dart';
import 'support/server_api.dart';

class HistoryApi extends Api {
  final requests = <String>[];
  final ids = <String>[];
  bool lose = false;
  String status = 'running';
  Completer<Json>? gate;
  Json get job => {
    'id': 'job',
    'status': status,
    'found': 2,
    'processed': status == 'running' ? 1 : 2,
    'added': 1,
    'updated': 0,
    'skipped': 1,
    'failed': 0,
    'issues': [
      {'reason': 'history_busy'},
    ],
  };
  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    requests.add('$method $path');
    if (method == 'POST') {
      ids.add(body!['clientRequestId'] as String);
      if (lose) {
        lose = false;
        throw TimeoutException('lost reply');
      }
      return gate == null ? {'job': job} : await gate!.future;
    }
    if (method == 'DELETE') status = 'cancelled';
    return {'job': job};
  }
}

class DelayedHistorySnapshotApi extends ProjectHistoryApi {
  Completer<Json>? delayedSnapshot;
  final snapshotRequested = Completer<Json>();
  final subscribed = Completer<void>();
  int snapshotRequests = 0;

  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    final response = await super.request(method, path, body);
    if (!path.endsWith('/snapshot')) return response;
    snapshotRequests++;
    final delayed = delayedSnapshot;
    if (delayed != null) {
      delayedSnapshot = null;
      snapshotRequested.complete(response);
      return delayed.future;
    }
    return response;
  }

  @override
  Stream<Json> events(String id, int seq) async* {
    yield {'type': 'subscribed', 'conversationId': id, 'seq': seq};
    subscribed.complete();
    yield* stream.stream;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('late history refresh preserves newer live replies and offline cache', () async {
    final api = DelayedHistorySnapshotApi()..imported = true;
    final controller = create(api);
    addTearDown(controller.dispose);
    await controller.restore();
    if (controller.conversationId != 'c1') await controller.select('c1');
    await api.subscribed.future;
    final delayed = api.delayedSnapshot = Completer<Json>();
    final refresh = controller.historySync.refresh();
    final olderSnapshot = await api.snapshotRequested.future;
    final completed = Completer<void>();
    controller.addListener(() {
      if (controller.conversationSync.seq == 3 && !completed.isCompleted) {
        completed.complete();
      }
    });
    Json event(int seq, String type, Json payload) => {
      'conversationId': 'c1',
      'seq': seq,
      'type': type,
      'runId': 'live-run',
      'createdAt': '2025-01-01T00:01:00Z',
      'payload': payload,
    };
    api.stream.add(event(1, 'run.queued', {}));
    api.stream.add(event(2, 'message.completed', {
      'messageId': 'reply',
      'text': 'Live reply',
    }));
    api.stream.add(event(3, 'run.completed', {}));
    await completed.future;
    delayed.complete(olderSnapshot);
    await refresh;
    expect(controller.conversationSync.seq, 3);
    expect(controller.messages.last['text'], 'Live reply');
    expect(api.snapshotRequests, 2);
    final cache = controller.cache as MemoryCache;
    final scope = '${'A' * 64}:snapshot:c1';
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while ((cache.values[scope] as Map?)?['seq'] != 3 &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final cached = cache.values[scope] as Json;
    expect(cached['seq'], 3);
    expect((cached['messages'] as List).last['text'], 'Live reply');
  });

  test('late reply after a background and foreground cycle cannot reuse the old connection epoch', () async {
    final api = HistoryApi()..gate = Completer<Json>(), cache = MemoryCache();
    var context = HistorySyncContext(
      api,
      api,
      'server',
      'pi',
      true,
      true,
      connectionEpoch: Object(),
    );
    final c = HistorySyncController(
      readContext: () => context,
      cache: cache,
      refresh: () async {
        fail('Stale reply must not refresh');
      },
    );
    addTearDown(c.dispose);
    final pending = c.start('p');
    await Future<void>.delayed(Duration.zero);
    context = HistorySyncContext(
      api,
      api,
      'server',
      'pi',
      true,
      true,
      connectionEpoch: Object(),
    );
    api.gate!.complete({
      'job': {...api.job, 'status': 'completed'},
    });
    await pending;
    expect(c.job, isNull);
    expect(c.error, contains('结果待确认'));
    expect(
      await cache.read(HistorySyncController.key(context, 'p')),
      isNotNull,
    );
  });
  test('lost creation reply retries its persisted request ID; completion clears it and refreshes', () async {
    final api = HistoryApi()..lose = true, cache = MemoryCache();
    final context = HistorySyncContext(api, api, 'server', 'codex', true, true);
    var refreshed = 0;
    final c = HistorySyncController(
      readContext: () => context,
      cache: cache,
      refresh: () async {
        refreshed++;
      },
    );
    addTearDown(c.dispose);
    await c.start('project');
    expect(c.error, contains('同步结果未确认'));
    final request = api.ids.single;
    expect(
      (await cache.read(
        HistorySyncController.key(context, 'project'),
      ))['clientRequestId'],
      request,
    );
    api.status = 'completed';
    await c.start('project');
    expect(api.ids, [request, request]);
    expect(c.job!['status'], 'completed');
    expect(refreshed, 1);
    expect(
      await cache.read(HistorySyncController.key(context, 'project')),
      isNull,
    );
    await c.start('project');
    expect(api.ids.last, isNot(request));
  });
  testWidgets(
    'closing sheet stops polling without cancelling server; reopening resumes original job',
    (tester) async {
      final api = HistoryApi(), cache = MemoryCache();
      final context = HistorySyncContext(
        api,
        api,
        'server',
        'claude',
        true,
        true,
      );
      final c = HistorySyncController(
        readContext: () => context,
        cache: cache,
        refresh: () async {},
      );
      addTearDown(c.dispose);
      await c.start('p');
      await tester.pump(const Duration(seconds: 1));
      expect(api.requests.where((r) => r.startsWith('GET')).length, 1);
      c.stopWatching();
      final count = api.requests.length;
      await tester.pump(const Duration(seconds: 5));
      expect(api.requests.length, count);
      expect(api.requests.any((r) => r.startsWith('DELETE')), false);
      await c.start('p');
      expect(api.ids[0], api.ids[1]);
      await c.cancel();
      expect(c.job!['status'], 'cancelled');
      expect(await cache.read(HistorySyncController.key(context, 'p')), isNull);
    },
  );
  testWidgets(
    'background/API replacement stops watching and rejects late success and cancellation on new server',
    (tester) async {
      final api = HistoryApi()..gate = Completer<Json>(), cache = MemoryCache();
      var context = HistorySyncContext(api, api, 'server', 'pi', true, true);
      var refreshed = 0;
      final c = HistorySyncController(
        readContext: () => context,
        cache: cache,
        refresh: () async {
          refreshed++;
        },
      );
      addTearDown(c.dispose);
      final pending = c.start('p');
      await tester.pump();
      final other = HistoryApi();
      context = HistorySyncContext(other, other, 'other', 'pi', true, true);
      api.gate!.complete({
        'job': {...api.job, 'status': 'completed'},
      });
      await pending;
      expect(c.job, isNull);
      expect(c.loading, false);
      expect(c.error, contains('结果待确认'));
      expect(refreshed, 0);
      await c.cancel();
      expect(other.requests, isEmpty);
      context = HistorySyncContext(api, api, 'server', 'pi', true, true);
      api.gate = null;
      await c.start('p');
      context = HistorySyncContext(api, api, 'server', 'pi', true, false);
      await tester.pump(const Duration(seconds: 1));
      expect(c.error, contains('结果待确认'));
      final count = api.requests.length;
      await tester.pump(const Duration(seconds: 5));
      expect(api.requests.length, count);
    },
  );
  testWidgets(
    'large type progress and conflict explanations remain scrollable with no overflow',
    (tester) async {
      final api = HistoryApi()..status = 'completed', cache = MemoryCache();
      final context = HistorySyncContext(
        api,
        api,
        'server',
        'claude',
        true,
        true,
      );
      final c = HistorySyncController(
        readContext: () => context,
        cache: cache,
        refresh: () async {},
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 640),
              textScaler: TextScaler.linear(2),
            ),
            child: Scaffold(
              body: HistorySyncSheet(
                controller: c,
                workspaceId: 'p',
                workspaceName: '临时测试项目',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('同步完成'), findsOneWidget);
      expect(find.textContaining('新增 1'), findsOneWidget);
      expect(find.textContaining('正在执行的会话已跳过'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
