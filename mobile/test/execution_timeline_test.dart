import 'dart:async';

import 'package:xon/data.dart';
import 'package:xon/execution_timeline.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/server_api.dart' show Api, create;

Json event(int seq, String type, Json payload) => {
  'seq': seq,
  'runId': 'r1',
  'conversationId': 'c1',
  'type': type,
  'payload': payload,
  'createdAt': '2026-10-21T00:00:${seq.toString().padLeft(2, '0')}Z',
};

class ProcessApi extends Api {
  Completer<Json>? gate;
  bool reject = false;
  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (path == '/v1/host') {
      return {
        'capabilities': {'tracing': true},
      };
    }
    if (path.startsWith('/v1/traces?')) {
      if (reject) throw ApiFailure('unavailable');
      return gate == null ? {'events': <Json>[]} : await gate!.future;
    }
    return super.request(method, path, body);
  }
}

void main() {
  test('model telemetry is ordered by original time and paired by exact attempt; deltas and tools merge', () {
    final steps = executionTimeline([
      event(1, 'reasoning.delta', {
        'messageId': 'm1',
        'blockIndex': 0,
        'text': 'first',
      }),
      event(2, 'reasoning.completed', {
        'messageId': 'm1',
        'blockIndex': 0,
        'text': 'first complete',
      }),
      event(3, 'tool.started', {
        'toolUseId': 't1',
        'toolName': 'Read',
        'input': {'file_path': 'a'},
      }),
      event(4, 'tool.completed', {
        'toolUseId': 't1',
        'content': 'result',
        'isError': true,
      }),
      event(5, 'model.request', {
        'callId': 'attempt1',
        'at': '2026-10-21T00:00:00Z',
        'body': '{}',
      }),
      event(6, 'model.request', {
        'callId': 'attempt2',
        'at': '2026-10-21T00:00:02Z',
        'body': '{}',
      }),
      event(7, 'model.response', {
        'callId': 'attempt2',
        'at': '2026-10-21T00:00:03Z',
        'body': 'reply',
      }),
    ]);
    expect(steps.first['id'], 'model:attempt1');
    expect(steps.first['complete'], false);
    expect(
      steps.where((s) => s['kind'] == 'thinking').single['text'],
      'first complete',
    );
    expect(
      steps.where((s) => s['id'] == 'model:attempt2').single['complete'],
      true,
    );
    final tool = steps.where((s) => s['kind'] == 'tool').single;
    expect(tool['input'], {'file_path': 'a'});
    expect(tool['result'], 'result');
    expect(tool['failed'], true);
  });
  test('full trace merges events arriving during fetch and trace failures do not disconnect chat', () async {
    final api = ProcessApi(), c = create(api);
    addTearDown(c.dispose);
    await c.restore();
    api.gate = Completer<Json>();
    final loading = c.loadExecution('r1');
    final first = event(1, 'tool.started', {
      'toolUseId': 't1',
      'toolName': 'Read',
      'input': {},
    });
    final second = event(2, 'tool.completed', {
      'toolUseId': 't1',
      'content': 'done',
    });
    api.stream.add(first);
    api.stream.add(second);
    await Future<void>.delayed(Duration.zero);
    api.gate!.complete({
      'events': [
        first,
        event(3, 'message.completed', {
          'messageId': 'wrong',
          'text': 'other run',
        })..['runId'] = 'other',
      ],
    });
    await loading;
    expect(c.executionEvents['r1']!.map((e) => e['seq']), [1, 2]);
    expect(c.executionLoaded, contains('r1'));
    api.reject = true;
    await c.loadExecution('r1');
    expect(c.online, true);
    expect(c.executionErrors['r1'], isNotEmpty);
    api.reject = false;
    api.gate = Completer<Json>();
    final late = c.loadExecution('r1');
    await c.newConversation();
    api.gate!.complete({
      'events': [first],
    });
    await late;
    expect(c.executionEvents, isEmpty);
  });
}
