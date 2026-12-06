import 'dart:convert';
import 'dart:io';

import 'package:xon/controller.dart';
import 'package:xon/data.dart';
import 'package:xon/features/chat/conversation_runs.dart';
import 'package:xon/features/chat/conversation_sync.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/server_api.dart' show Api, UnreachableApi;
import 'support/memory.dart';
import 'support/background_conversation.dart';

class TimedApi extends Api {
  final time = DateTime.utc(2020, 1, 1);
  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    final result = await super.request(method, path, body);
    return path.endsWith('/snapshot')
        ? {...result, 'serverTime': time.toIso8601String()}
        : result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('shared replay keeps a reply active through questions and only a terminal event closes the run', () {
    final events = (jsonDecode(
      File('../test/shared/run-events-v1.json').readAsStringSync(),
    ) as List).cast<Json>();
    final sync = ConversationSync()..conversationId = 'conversation';
    addTearDown(sync.dispose);
    final projection = ConversationRuns()
      ..accept({'id': 'run', 'status': 'running'});

    for (final (index, event) in events.indexed) {
      expect(sync.accept(event), SyncEventAction.apply);
      projection.apply(event);
      expect(sync.accept(event), SyncEventAction.ignore);
      expect(
        projection.active?['status'],
        ['running', 'waiting_input', 'running', 'running', null][index],
      );
      if (event['type'] == 'question.requested') {
        expect(
          projection.interactions.single['input']['questions'][0]['question'],
          '继续检查？',
        );
      } else {
        expect(projection.interactions, isEmpty);
      }
    }
    // A delayed send response cannot put a finished run back in the active slot.
    projection.accept({
      'id': 'run',
      'status': 'queued',
      'requestId': 'request',
    });
    expect(projection.active, isNull);
    expect(projection.runs.single['status'], 'completed');
    expect(projection.runs.single['requestId'], 'request');
    expect(projection.runs.single['fileChanges']['total'], 0);
    expect(sync.seq, events.last['seq']);
  });
  test('a terminal submit replay closes the run before its event catch-up', () {
    final projection = ConversationRuns()
      ..restore(
        [
          {'id': 'run', 'status': 'waiting_input'},
        ],
        [
          {'runId': 'run', 'status': 'pending'},
        ],
      )
      ..accept({'id': 'run', 'status': 'failed', 'error': 'execution_failed'})
      ..apply({
        'type': 'run.queued',
        'runId': 'run',
        'payload': <String, dynamic>{},
      });
    expect(projection.active, isNull);
    expect(projection.interactions, isEmpty);
    expect(projection.runs.single['status'], 'failed');
    expect(projection.runs.single['error'], 'execution_failed');
    expect(projection.runs.single['endedAt'], isNull);
  });
  test('completed turns release sending while background notices survive events and offline cache', () async {
    final api = BackgroundApi(), cache = MemoryCache();
    final identity = MemoryIdentity()
      ..value = ServerIdentity(Uri.parse('https://192.168.0.1:8765'), 'A' * 64);
    final c = ChatController(
      cache: cache,
      identities: identity,
      apiFactory: (_) => api,
    );
    addTearDown(c.dispose);
    await c.restore();
    api.stream.add({'type': 'subscribed', 'conversationId': 'c1'});
    await Future<void>.delayed(Duration.zero);
    expect(c.activeRun, isNull);
    expect(c.backgroundTasks['count'], 4);
    c.setDraft('继续提问');
    expect(await c.send(), isTrue);
    expect(api.submissions.single['text'], '继续提问');
    expect(c.activeRun?['id'], 'run-1');
    api.stream.add({
      'type': 'run.completed',
      'runId': 'run-1',
      'conversationId': 'c1',
      'seq': 1,
      'payload': <String, dynamic>{},
      'createdAt': '2026-10-27T14:05:00Z',
    });
    await Future<void>.delayed(Duration.zero);
    expect(c.activeRun, isNull);
    expect(c.backgroundTasks['count'], 4);
    await Future<void>.delayed(const Duration(milliseconds: 250));
    await c.foreground(false);
    final offline = ChatController(
      cache: cache,
      identities: identity,
      apiFactory: (_) => UnreachableApi(),
    );
    addTearDown(offline.dispose);
    await offline.restore();
    expect(offline.backgroundTasks['count'], 4);
    expect(offline.taskStateConfirmed, isFalse);
    expect(offline.activeRun, isNull);
    expect(offline.runs.last['status'], 'completed');
  });
  test('run state survives message boundaries, disconnect, terminal cleanup and offline cache', () async {
    final api = Api();
    final cache = MemoryCache();
    final identity = MemoryIdentity()
      ..value = ServerIdentity(
        Uri.parse('https://192.168.0.1:8765'),
        'A' * 64,
        token: 'test-token',
        deviceId: 'test-phone',
      );
    final start = DateTime.utc(2026, 10, 20);
    api.runs.add({
      'id': 'r1',
      'status': 'running',
      'createdAt': start.toIso8601String(),
    });
    final c = ChatController(
      cache: cache,
      identities: identity,
      apiFactory: (_) => api,
    );
    addTearDown(c.dispose);
    await c.restore();
    // HTTP snapshot alone does not establish a live event subscription.
    expect(c.taskStateConfirmed, false);
    api.stream.add({'type': 'subscribed', 'conversationId': 'c1'});
    await Future<void>.delayed(Duration.zero);
    expect(c.taskStateConfirmed, true);
    var seq = 0;
    void emit(String type, Json payload) => api.stream.add({
      'type': type,
      'runId': 'r1',
      'conversationId': 'c1',
      'seq': ++seq,
      'payload': payload,
      'createdAt': start.add(Duration(seconds: seq * 10)).toIso8601String(),
    });
    emit('message.completed', {'messageId': 'm1', 'text': 'Still working'});
    await Future<void>.delayed(Duration.zero);
    expect(c.activeRun?['status'], 'running');
    expect(c.runs.single['endedAt'], null);
    emit('run.progress', {'phase': 'waiting_background', 'backgroundTasks': 3});
    await Future<void>.delayed(Duration.zero);
    expect(c.activeRun?['status'], 'running');
    expect(c.activeRun?['lastActivityType'], 'run.progress');
    expect(c.activeRun?['progress']['backgroundTasks'], 3);
    expect(c.runs.single['endedAt'], null);
    emit('run.progress', {'phase': 'working', 'backgroundTasks': 2});
    await Future<void>.delayed(Duration.zero);
    expect(c.activeRun?['progress']['phase'], 'working');
    emit('run.cancelling', {});
    emit('interaction.resolved', {'id': 'expired', 'status': 'expired'});
    await Future<void>.delayed(Duration.zero);
    expect(c.activeRun?['status'], 'cancelling');
    emit('files.summary', {
      'state': 'available',
      'method': 'metadata',
      'total': 1,
      'added': 1,
      'modified': 0,
      'deleted': 0,
      'truncated': false,
      'files': [
        {'path': 'src/new.dart', 'kind': 'added'},
      ],
    });
    emit('run.cancelled', {});
    emit('interaction.resolved', {'id': 'late-cleanup', 'status': 'expired'});
    await Future<void>.delayed(Duration.zero);
    expect(c.activeRun, null);
    expect(c.runs.single['status'], 'cancelled');
    expect(
      c.runs.single['endedAt'],
      start.add(const Duration(seconds: 70)).toIso8601String(),
    );
    await Future<void>.delayed(const Duration(milliseconds: 250));
    await c.foreground(false);
    expect(c.taskStateConfirmed, false);
    final snapshot = await cache.read('${'A' * 64}:snapshot:c1') as Json;
    expect((snapshot['runs'] as List).single['status'], 'cancelled');
    expect((snapshot['runs'] as List).single['fileChanges']['total'], 1);
    final offlineApi = UnreachableApi();
    final restored = ChatController(
      cache: cache,
      identities: identity,
      apiFactory: (_) => offlineApi,
    );
    addTearDown(restored.dispose);
    await restored.restore();
    expect(restored.runs.single['status'], 'cancelled');
    expect(restored.runs.single['endedAt'], c.runs.single['endedAt']);
    expect(restored.activeRun, null);
    expect(
      restored.runs.single['fileChanges']['files'].single['path'],
      'src/new.dart',
    );
  });

  test(
    'active cache is unconfirmed until resubscription; snapshot keeps all runs',
    () async {
      final api = TimedApi();
      final identity = MemoryIdentity()
        ..value = ServerIdentity(
          Uri.parse('https://192.168.0.1:8765'),
          'A' * 64,
        );
      final cache = MemoryCache();
      api.runs.addAll([
        {'id': 'old', 'status': 'completed', 'endedAt': '2026-10-20T00:00:00Z'},
        {
          'id': 'current',
          'status': 'running',
          'createdAt': '2026-10-20T00:00:01Z',
          'lastActivityType': 'run.progress',
          'progress': {'phase': 'waiting_background', 'backgroundTasks': 3},
        },
      ]);
      final c = ChatController(
        cache: cache,
        identities: identity,
        apiFactory: (_) => api,
      );
      addTearDown(c.dispose);
      await c.restore();
      api.stream.add({'type': 'subscribed', 'conversationId': 'c1'});
      await Future<void>.delayed(Duration.zero);
      expect(c.runs.length, 2);
      expect(c.serverNow.difference(api.time).inSeconds.abs(), lessThan(2));
      expect(c.activeRun?['id'], 'current');
      expect(c.activeRun?['progress']['backgroundTasks'], 3);
      expect(c.taskStateConfirmed, true);
      await c.foreground(false);
      expect(c.activeRun?['status'], 'running');
      expect(c.taskStateConfirmed, false);
      await c.reconnect(); // Background reconnect is intentionally ignored.
      expect(c.taskStateConfirmed, false);
      await c.foreground(true);
      expect(c.taskStateConfirmed, false);
      api.stream.add({
        'type': 'subscribed',
        'conversationId': 'wrong-conversation',
      });
      await Future<void>.delayed(Duration.zero);
      expect(c.taskStateConfirmed, false);
      api.stream.add({'type': 'subscribed', 'conversationId': 'c1'});
      await Future<void>.delayed(Duration.zero);
      expect(c.taskStateConfirmed, true);
      expect(c.activeRun?['progress']['phase'], 'waiting_background');
      await c.newConversation();
      expect(c.runs, isEmpty);
      expect(c.activeRun, null);
    },
  );
}
