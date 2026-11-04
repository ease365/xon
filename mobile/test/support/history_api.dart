import 'dart:async';

import 'package:xon/data.dart';

import 'server_api.dart';

/// Memory-only native-history projection. Never connects to a production server.
class ProjectHistoryApi extends Api {
  bool supported = true, imported = false;
  String status = 'running';
  final syncRequests = <Json>[];
  int polls = 0;
  final nativeMessages = <Json>[
    {
      'id': 'native:user',
      'role': 'user',
      'runId': null,
      'text': '怎样同步项目历史？',
      'createdAt': '2025-01-01T00:00:00Z',
    },
    {
      'id': 'native:assistant',
      'role': 'assistant',
      'runId': null,
      'text': '在项目长按菜单中选择同步历史对话。',
      'createdAt': '2025-01-01T00:00:01Z',
    },
  ];
  Json get job => {
    'id': 'history-job',
    'status': status,
    'found': 1,
    'processed': status == 'running' ? 0 : 1,
    'added': status == 'completed' ? 1 : 0,
    'updated': 0,
    'skipped': 0,
    'failed': 0,
    'issues': <Json>[],
  };
  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (path == '/v1/host') {
      return {
        'agents': [
          {
            'id': 'claude',
            'name': 'Claude Code',
            'available': true,
            'capabilities': {if (supported) 'historySync': true},
          },
        ],
      };
    }
    if (path.endsWith('/history-sync')) {
      syncRequests.add(Json.of(body!));
      return {'job': job};
    }
    if (path.startsWith('/v1/history-sync/')) {
      polls++;
      if (method == 'DELETE') status = 'cancelled';
      imported = status == 'completed';
      return {'job': job};
    }
    if (path == '/v1/conversations') {
      return {
        'conversations': [
          {
            'id': 'c1',
            'workspaceId': 'project',
            'provider': 'claude',
            'title': imported ? '同步的历史' : '原有对话',
          },
        ],
      };
    }
    if (path.endsWith('/snapshot')) {
      return {
        'conversation': {
          'id': 'c1',
          'workspaceId': 'project',
          'provider': 'claude',
          'title': imported ? '同步的历史' : '原有对话',
          'providerSessionId': 'native-session',
        },
        'seq': 0,
        'messages': imported ? nativeMessages : <Json>[],
        'runs': <Json>[],
        'interactions': <Json>[],
        'toolEvents': <Json>[],
        if (imported) 'history': {'origin': 'native_history', 'revision': 1},
      };
    }
    return super.request(method, path, body);
  }

  @override
  Stream<Json> events(String id, int seq) async* {
    yield {'type': 'subscribed', 'conversationId': id, 'seq': seq};
    yield* stream.stream;
  }
}
