import 'package:xon/data.dart';

import 'server_api.dart';

class BackgroundApi extends Api {
  final background = <String, dynamic>{
    'count': 4,
    'state': 'running',
    'tasks': [
      {'id': 'background-a', 'name': 'LiveKit Server', 'kind': 'command'},
      {'id': 'background-b', 'name': 'Token Server', 'kind': 'command'},
      {'id': 'background-c', 'name': '语音 Agent', 'kind': 'command'},
      {'id': 'background-d', 'name': 'Pipecat Bot', 'kind': 'command'},
    ],
  };
  BackgroundApi() {
    runs.add({
      'id': 'first',
      'status': 'completed',
      'createdAt': '2026-10-27T14:00:00Z',
      'endedAt': '2026-10-27T14:01:00Z',
    });
  }
  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    final result = await super.request(method, path, body);
    return path.endsWith('/snapshot')
        ? {
            ...result,
            'background': Map<String, dynamic>.from(background),
            'messages': [
              {'id': 'q', 'runId': 'first', 'role': 'user', 'text': '启动测试服务'},
              {
                'id': 'a',
                'runId': 'first',
                'role': 'assistant',
                'text': '服务已经启动，可以继续提问。',
                'complete': 1,
              },
            ],
          }
        : result;
  }
}
