import 'dart:async';

import 'package:xon/controller.dart';
import 'package:xon/data.dart';

import 'memory.dart';

class DeletionApi implements ServerApi {
  final conversations = <Json>[
    {
      'id': 'c1',
      'workspaceId': 'project',
      'title': '对话一',
      'updatedAt': '2026-10-19',
    },
    {
      'id': 'c2',
      'workspaceId': 'project',
      'title': '对话二',
      'updatedAt': '2026-10-18',
    },
  ];
  final stream = StreamController<Json>.broadcast();
  final deletes = <String>[];
  bool loseReply = false, busy = false;
  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (path == '/v1/host') {
      return {
        'capabilities': {'conversationDeletion': true, 'approvalModes': true},
      };
    }
    if (path == '/v1/workspaces') {
      return {
        'workspaces': [
          {'id': 'project', 'name': 'Project'},
        ],
      };
    }
    if (path == '/v1/conversations') {
      return {'conversations': List.of(conversations)};
    }
    final id = path.split('/')[3];
    if (method == 'DELETE') {
      deletes.add(id);
      if (busy) throw ApiFailure('conversation_busy');
      conversations.removeWhere((c) => c['id'] == id);
      if (loseReply) {
        loseReply = false;
        throw TimeoutException('Response lost after deletion');
      }
      return {'deleted': true};
    }
    if (path.endsWith('/snapshot')) {
      return {
        'conversation': {'id': id, 'workspaceId': 'project'},
        'messages': [
          {
            'id': 'm-$id',
            'runId': 'r-$id',
            'role': 'assistant',
            'text': '回复 $id',
          },
        ],
        'reasoning': [
          {'id': 'b-$id', 'runId': 'r-$id', 'text': '摘要', 'complete': 1},
        ],
        'runs': [],
        'interactions': [],
        'toolEvents': [],
        'seq': 0,
      };
    }
    throw StateError('Unexpected request');
  }

  @override
  Stream<Json> events(String conversationId, int afterSeq) => stream.stream;
  @override
  void close() => unawaited(stream.close());
}

ChatController create(DeletionApi api, MemoryCache cache) => ChatController(
  cache: cache,
  identities: MemoryIdentity()
    ..value = ServerIdentity(Uri.parse('https://192.168.0.1:8765'), 'A' * 64),
  apiFactory: (_) => api,
);
