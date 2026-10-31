import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xon/connection_diagnostics.dart';
import 'package:xon/data.dart';
import 'package:xon/main.dart';

import 'support/memory.dart';

import 'support/server_api.dart';

void main() {
  testWidgets(
    'cellular default adds a local Server failure hint without extra retries',
    (tester) async {
      final api = UnreachableApi();
      final c = create(
        api,
        diagnostics: ConnectionDiagnostics(
          networkReader: () async => {
            'transport': 'cellular',
            'wifiAvailable': true,
          },
        ),
      );
      addTearDown(c.dispose);
      await c.restore();
      await pumpConnection(tester);
      expect(c.connectionNotice, contains('手机默认使用移动网络'));
      for (final seconds in [1, 2, 4]) {
        await pumpConnection(tester, Duration(seconds: seconds));
      }
      expect(api.hostCalls, 4);
      expect(c.connectionFailed, true);
      await tester.pumpWidget(XonApp(controller: c));
      expect(find.textContaining('可临时关闭移动数据'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      api.unavailable = false;
      await tester.tap(find.text('重试'));
      await pumpConnection(tester);
      api.stream.add({'type': 'subscribed'});
      await pumpConnection(tester);
      expect(c.connectionNotice, isNull);
    },
  );

  testWidgets(
    'Wi-Fi, missing snapshots and remote Servers keep the general failure notice',
    (tester) async {
      for (final scenario in ['wifi', 'unavailable', 'remote']) {
        final c = create(
          UnreachableApi(),
          host: scenario == 'remote' ? Uri.parse('https://example.com') : null,
          diagnostics: ConnectionDiagnostics(
            networkReader: () async {
              if (scenario == 'unavailable') {
                throw StateError('Snapshot unavailable');
              }
              return {'transport': scenario == 'remote' ? 'cellular' : 'wifi'};
            },
          ),
        );
        await c.restore();
        await pumpConnection(tester);
        expect(c.connectionNotice, isNot(contains('移动网络')), reason: scenario);
        c.dispose();
      }
    },
  );

  testWidgets('a late cellular snapshot cannot replace a newer Wi-Fi failure', (
    tester,
  ) async {
    final snapshots = <Completer<Json>>[];
    var delay = true;
    final api = UnreachableApi();
    final c = create(
      api,
      diagnostics: ConnectionDiagnostics(
        networkReader: () {
          if (!delay) return Future.value({'transport': 'wifi'});
          final pending = Completer<Json>();
          snapshots.add(pending);
          return pending.future;
        },
      ),
    );
    await c.restore();
    expect(snapshots.length, 2);
    delay = false;
    api.unavailable = false;
    await c.reconnect();
    api.stream.add({'type': 'subscribed'});
    await pumpConnection(tester);
    api.stream.addError(EventConnectionFailure('events_closed'));
    await pumpConnection(tester);
    expect(c.connectionNotice, isNot(contains('移动网络')));
    for (final pending in snapshots) {
      pending.complete({'transport': 'cellular'});
    }
    await pumpConnection(tester);
    expect(c.connectionNotice, isNot(contains('移动网络')));
    c.dispose();
  });

  testWidgets(
    'authentication and certificate failures are not blamed on mobile data',
    (tester) async {
      for (final failure in [
        ApiFailure('unauthorized'),
        const HandshakeException('Certificate rejected'),
      ]) {
        final c = create(
          UnreachableApi()..hostFailure = failure,
          diagnostics: ConnectionDiagnostics(
            networkReader: () async => {'transport': 'cellular'},
          ),
        );
        await c.restore();
        await pumpConnection(tester);
        expect(c.connectionNotice, isNot(contains('移动网络')));
        c.dispose();
      }
    },
  );

  testWidgets(
    'three automatic retries stop, foreground cannot restart them, and the retry button starts a new cycle',
    (tester) async {
      final api = UnreachableApi();
      final c = create(api);
      addTearDown(c.dispose);
      await c.restore();
      expect(api.hostCalls, 1);
      for (final seconds in [1, 2, 4]) {
        await pumpConnection(tester, Duration(seconds: seconds));
      }
      expect(api.hostCalls, 4);
      expect(c.connectionFailed, true);
      expect(c.connecting, false);
      expect(
        c.diagnostics.entries
            .where((entry) => entry['event'] == 'attempt_start')
            .map((entry) => entry['attempt']),
        [0, 1, 2, 3],
      );
      expect(
        c.diagnostics.entries
            .where((entry) => entry['event'] == 'connect_failed')
            .map((entry) => entry['error']),
        everyElement('timeout'),
      );
      expect(c.diagnostics.entries.last['event'], 'retries_exhausted');
      await pumpConnection(tester, const Duration(hours: 1));
      await c.foreground(false);
      await c.foreground(true);
      expect(api.hostCalls, 4);
      await tester.pumpWidget(XonApp(controller: c));
      expect(find.text('连接失败'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      api.unavailable = false;
      await tester.tap(find.text('重试'));
      await pumpConnection(tester);
      expect(api.hostCalls, 5);
      expect(c.connectionFailed, false);
      expect(c.online, true);
      api.stream.add({'type': 'subscribed'});
      await pumpConnection(tester);
      expect(c.diagnostics.entries.last['event'], 'connected');
      api.unavailable = true;
      api.stream.addError(EventConnectionFailure('events_closed'));
      await pumpConnection(tester);
      for (final seconds in [1, 2, 4]) {
        await pumpConnection(tester, Duration(seconds: seconds));
      }
      expect(api.hostCalls, 8);
      expect(c.connectionFailed, true);
    },
  );

  testWidgets(
    'successful HTTP cannot reset the retry budget when every event subscription fails',
    (tester) async {
      final api = UnreachableApi()
        ..unavailable = false
        ..failEvents = true;
      final c = create(api);
      addTearDown(c.dispose);
      await c.restore();
      await pumpConnection(tester);
      for (final seconds in [1, 2, 4]) {
        await pumpConnection(tester, Duration(seconds: seconds));
      }
      expect(api.hostCalls, 4);
      expect(c.connectionFailed, true);
      expect(c.online, false);
      await pumpConnection(tester, const Duration(hours: 1));
      expect(api.hostCalls, 4);
    },
  );

  testWidgets('background transitions preserve the remaining retry budget', (
    tester,
  ) async {
    final api = UnreachableApi();
    final c = create(api);
    addTearDown(c.dispose);
    await c.restore();
    await pumpConnection(tester, const Duration(seconds: 1));
    expect(api.hostCalls, 2);
    await c.foreground(false);
    await c.foreground(true);
    expect(api.hostCalls, 3);
    await pumpConnection(tester, const Duration(seconds: 4));
    expect(api.hostCalls, 4);
    expect(c.connectionFailed, true);
    await pumpConnection(tester, const Duration(minutes: 5));
    expect(api.hostCalls, 4);
  });

  test('thinking summaries replay and cache independently from answers and clear on a new chat', () async {
    final api = Api();
    final c = create(api);
    addTearDown(c.dispose);
    await c.restore();
    for (final e in [
      {
        'type': 'reasoning.delta',
        'seq': 1,
        'payload': {'messageId': 'm1', 'blockIndex': 0, 'text': '摘'},
      },
      {
        'type': 'reasoning.completed',
        'seq': 2,
        'payload': {'messageId': 'm1', 'blockIndex': 0, 'text': '完整摘要'},
      },
      {
        'type': 'message.completed',
        'seq': 3,
        'payload': {'messageId': 'm1', 'text': '答复'},
      },
    ]) {
      api.stream.add({...e, 'conversationId': 'c1', 'runId': 'r1'});
    }
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(c.reasoning.single['text'], '完整摘要');
    expect(c.reasoning.single['complete'], 1);
    expect(c.messages.single['text'], '答复');
    final snapshots = (c.cache as MemoryCache).values.values
        .whereType<Map>()
        .where((v) => v.containsKey('reasoning'));
    expect((snapshots.single['reasoning'] as List).single['text'], '完整摘要');
    await c.newConversation();
    expect(c.reasoning, isEmpty);
  });

  test(
    'permission mode waits for acknowledgement and new chats default to assist',
    () async {
      final api = ModeApi()..modeResponse = Completer<Json>();
      final c = create(api);
      addTearDown(c.dispose);
      await c.restore();
      expect(c.approvalMode, 'assist');
      final changing = c.setApprovalMode('full');
      await Future<void>.delayed(Duration.zero);
      expect(c.approvalMode, 'assist');
      expect(c.changingApprovalMode, true);
      c.setDraft('Test');
      expect(await c.send(), false);
      api.modeResponse!.complete({
        'mode': 'full',
        'revision': 1,
        'live': false,
      });
      await changing;
      expect(c.approvalMode, 'full');
      expect(c.changingApprovalMode, false);
      await c.newConversation();
      expect(c.approvalMode, 'assist');
    },
  );

  test(
    'old hosts keep ask mode and cannot select full access before a new chat',
    () async {
      final c = create(Api());
      addTearDown(c.dispose);
      await c.restore();
      await c.newConversation();
      expect(c.approvalMode, 'ask');
      await c.setApprovalMode('full');
      expect(c.approvalMode, 'ask');
      expect(c.error, contains('支持权限模式'));
    },
  );

  test('a live acknowledgement displays a native fallback instead of claiming auto', () async {
    final api = ModeApi()..modeResponse = Completer<Json>();
    api.runs.add({'id': 'r1', 'status': 'running'});
    final c = create(api);
    addTearDown(c.dispose);
    await c.restore();
    final changing = c.setApprovalMode('assist');
    api.modeResponse!.complete({
      'mode': 'assist',
      'revision': 1,
      'live': true,
      'effectiveMode': 'ask',
    });
    await changing;
    expect(c.approvalMode, 'assist');
    expect(c.effectiveApprovalMode, 'ask');
    expect(c.approvalModeNote, contains('请求审批'));
  });

  test('an unconfirmed switch keeps its stop warning even when the saved mode already matches', () async {
    final api = ModeApi()..modeError = ApiFailure('approval_mode_unconfirmed');
    final c = create(api);
    addTearDown(c.dispose);
    await c.restore();
    await c.setApprovalMode('assist');
    expect(c.approvalMode, 'assist');
    expect(c.error, contains('已停止当前任务'));
  });

  test('mode rejection does not present full access as enabled', () async {
    final api = ModeApi()..modeError = ApiFailure('approval_mode_rejected');
    final c = create(api);
    addTearDown(c.dispose);
    await c.restore();
    await c.setApprovalMode('full');
    expect(c.approvalMode, 'assist');
    expect(c.error, contains('未接受'));
    expect(c.online, true);
  });

  test('submission includes the confirmed mode and native fallback remains visible', () async {
    final api = ModeApi();
    final c = create(api);
    addTearDown(c.dispose);
    await c.restore();
    api.stream.add({
      'type': 'approval.mode',
      'conversationId': 'c1',
      'runId': 'r1',
      'seq': 1,
      'payload': {'mode': 'ask', 'requestedMode': 'assist'},
    });
    await Future<void>.delayed(Duration.zero);
    expect(c.approvalMode, 'assist');
    expect(c.approvalModeNote, contains('请求审批'));
    await c.setApprovalMode('full');
    c.setDraft('Test');
    expect(await c.send(), true);
    expect(api.submissions.single['approvalMode'], 'full');
  });

  test('late reconnect response cannot mark a background app online', () async {
    final api = DelayedServerApi()..hostResponse = Completer<Json>();
    final c = create(api);
    addTearDown(c.dispose);
    final restoration = c.restore();
    await Future<void>.delayed(Duration.zero);
    expect(c.connecting, true);
    await c.foreground(false);
    api.hostResponse!.complete({});
    await restoration;
    expect(c.online, false);
    expect(api.eventSubscriptions, 0);
  });

  test(
    'returning to foreground starts a fresh attempt before an old timeout',
    () async {
      final api = DelayedServerApi()..hostResponse = Completer<Json>();
      final c = create(api);
      addTearDown(c.dispose);
      final restoration = c.restore();
      await Future<void>.delayed(Duration.zero);
      await c.foreground(false);
      final oldResponse = api.hostResponse!;
      api.hostResponse = null;
      await c.foreground(true);
      expect(c.online, true);
      oldResponse.completeError(TimeoutException('old Wi-Fi connection'));
      await restoration;
      expect(c.online, true);
      expect(c.error, isNull);
    },
  );

  test('an old failure cannot clear a newer connection in progress', () async {
    final api = DelayedServerApi()..hostResponse = Completer<Json>();
    final c = create(api);
    addTearDown(c.dispose);
    final restoration = c.restore();
    await Future<void>.delayed(Duration.zero);
    await c.foreground(false);
    final oldResponse = api.hostResponse!;
    final newResponse = Completer<Json>();
    api.hostResponse = newResponse;
    final resuming = c.foreground(true);
    await Future<void>.delayed(Duration.zero);
    oldResponse.completeError(TimeoutException('old Wi-Fi connection'));
    await restoration;
    expect(c.connecting, true);
    expect(c.error, isNull);
    newResponse.complete({});
    await resuming;
    expect(c.online, true);
  });

  test(
    'restart interruption stays visible after the WebSocket subscribes',
    () async {
      final api = Api();
      api.runs.add({'id': 'r1', 'status': 'interrupted'});
      final controller = create(api);
      addTearDown(controller.dispose);
      await controller.restore();
      expect(controller.activeRun, isNull);
      expect(controller.error, contains('中断'));
      api.stream.add({'type': 'subscribed'});
      await Future<void>.delayed(Duration.zero);
      expect(controller.error, contains('中断'));
    },
  );
  test(
    'host identity rejects plaintext, invalid pins, and embedded credentials',
    () {
      final valid = {
        'url': 'https://192.168.0.1:8765',
        'fingerprint': 'AB:' * 31 + 'AB',
      };
      expect(ServerIdentity.fromJson(valid).fingerprint.length, 64);
      expect(
        () => ServerIdentity.fromJson({...valid, 'url': 'http://192.168.0.1'}),
        throwsFormatException,
      );
      expect(
        () => ServerIdentity.fromJson({
          ...valid,
          'url': 'https://user:password@192.168.0.1',
        }),
        throwsFormatException,
      );
      expect(
        () => ServerIdentity.fromJson({...valid, 'fingerprint': 'invalid'}),
        throwsFormatException,
      );
    },
  );
  test(
    'an explicit retry reuses the original request after a lost response',
    () async {
      final api = Api();
      final c = create(api);
      addTearDown(c.dispose);
      await c.restore();
      c.setDraft('Run tests');
      api.timeoutNext = true;
      expect(await c.send(), false);
      final id = c.pending!['clientRequestId'];
      await c.reconnect();
      expect(c.pending!['clientRequestId'], id);
      await c.retryPending();
      expect(api.submissions.length, 2);
      expect(api.submissions[0], api.submissions[1]);
      expect(api.submissions[0].keys.toSet(), {'clientRequestId', 'text'});
      expect(c.pending, isNull);
    },
  );
  test(
    'reconnect reconciles an accepted request without resubmitting it',
    () async {
      final api = Api()
        ..timeoutNext = true
        ..acceptBeforeTimeout = true;
      final c = create(api);
      addTearDown(c.dispose);
      await c.restore();
      c.setDraft('Write a file');
      expect(await c.send(), false);
      expect(c.pending, isNotNull);
      await c.reconnect();
      expect(c.pending, isNull);
      expect(api.submissions.length, 1);
      expect(c.activeRun!['id'], 'run-1');
    },
  );
  test(
    'duplicate events do not duplicate text; complete messages replace deltas',
    () async {
      final api = Api();
      final controller = create(api);
      addTearDown(controller.dispose);
      await controller.restore();
      final first = {
        'type': 'message.delta',
        'conversationId': 'c1',
        'runId': 'r1',
        'seq': 1,
        'payload': {'messageId': 'm1', 'text': 'Hel'},
      };
      api.stream.add(first);
      api.stream.add(first);
      api.stream.add({
        'type': 'message.delta',
        'conversationId': 'c1',
        'runId': 'r1',
        'seq': 2,
        'payload': {'messageId': 'm1', 'text': 'lo'},
      });
      api.stream.add({
        'type': 'message.completed',
        'conversationId': 'c1',
        'runId': 'r1',
        'seq': 3,
        'payload': {'messageId': 'm1', 'text': 'Hello'},
      });
      await Future<void>.delayed(Duration.zero);
      expect(controller.messages.length, 1);
      expect(controller.messages.single['text'], 'Hello');
    },
  );
}

class ModeApi extends Api {
  String mode = 'assist';
  int revision = 0;
  Completer<Json>? modeResponse;
  Object? modeError;
  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (path == '/v1/host') {
      return {
        'capabilities': {'approvalModes': true},
      };
    }
    if (path.endsWith('/approval-mode')) {
      if (method == 'GET') return {'mode': mode, 'revision': revision};
      if (modeError != null) throw modeError!;
      if (modeResponse != null) return modeResponse!.future;
      if (body!['revision'] != revision) {
        throw ApiFailure('approval_mode_changed');
      }
      mode = body['mode'] as String;
      return {'mode': mode, 'revision': ++revision, 'live': runs.isNotEmpty};
    }
    final result = await super.request(method, path, body);
    if (path.endsWith('/snapshot')) {
      return {
        ...result,
        'approval': {'mode': mode, 'revision': revision},
      };
    }
    return result;
  }
}
