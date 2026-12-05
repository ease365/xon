import 'dart:async';

import 'package:xon/controller.dart';
import 'package:xon/data.dart';

import 'memory.dart';

class AgentsBackend {
  final calls = <String>[];
  final created = <Json>[];
  final createdProjects = <Json>[];
  final projects = <Json>[
    {'id': 'project', 'name': 'Claude project', 'provider': 'claude'},
    {'id': 'codex-project', 'name': 'Codex project', 'provider': 'codex'},
    {
      'id': 'opencode-project',
      'name': 'OpenCode project',
      'provider': 'opencode',
    },
    {'id': 'pi-project', 'name': 'Pi project', 'provider': 'pi'},
    {'id': 'trae-project', 'name': 'TRAE project', 'provider': 'trae'},
  ];
  Completer<Json>? codexModels;
  final conversations = <Json>[
    {
      'id': 'claude-c',
      'workspaceId': 'project',
      'title': 'Claude history',
      'provider': 'claude',
    },
    {
      'id': 'codex-c',
      'workspaceId': 'codex-project',
      'title': 'Codex history',
      'provider': 'codex',
    },
  ];
}

class AgentsApi implements ServerApi {
  final AgentsBackend backend;
  final eventsStream = StreamController<Json>.broadcast();
  AgentsApi(this.backend);
  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    backend.calls.add('$method $path');
    if (path == '/v1/host') {
      return {
        'capabilities': {
          'agentSelection': true,
          'agentWorkspaces': true,
          'workspaceDeletion': true,
          'modelSelection': true,
          'approvalModes': true,
          'conversationTitles': true,
          'titleSuggestions': true,
        },
        'agents': [
          for (final id in ['claude', 'codex', 'opencode', 'pi', 'trae'])
            {
              'id': id,
              'name': {
                'claude': 'Claude Code',
                'codex': 'Codex',
                'opencode': 'OpenCode',
                'pi': 'Pi',
                'trae': 'TRAE',
              }[id],
              'available': true,
              'capabilities': {
                'titleSuggestions': id == 'claude',
                'permissionRules': id == 'claude',
                'approvalModes': id == 'claude' || id == 'codex',
                'modelSelection': id != 'trae',
              },
            },
        ],
      };
    }
    final uri = Uri.parse(path);
    if (uri.path == '/v1/workspaces') {
      if (method == 'POST') {
        backend.createdProjects.add(Map.of(body!));
        backend.projects.add(Map.of(body));
        return {'workspace': Map.of(body)};
      }
      final provider = uri.queryParameters['provider'] ?? 'claude';
      return {
        'workspaces': backend.projects
            .where((p) => p['provider'] == provider)
            .toList(),
      };
    }
    if (uri.path.startsWith('/v1/workspaces/') && method == 'DELETE') {
      final id = uri.pathSegments.last,
          provider = uri.queryParameters['provider'] ?? 'claude';
      backend.projects.removeWhere(
        (p) => p['id'] == id && p['provider'] == provider,
      );
      return {'deleted': true, 'conversationIds': <String>[]};
    }
    if (path.startsWith('/v1/models')) {
      if (path.endsWith('provider=codex') && backend.codexModels != null) {
        return backend.codexModels!.future;
      }
      final id = Uri.parse(path).queryParameters['provider'] ?? 'claude';
      return {
        'models': [
          {
            'value': 'default',
            'displayName': '$id model',
            'resolvedModel': '$id-model',
          },
        ],
      };
    }
    if (path == '/v1/conversations' && method == 'POST') {
      backend.created.add(Map.of(body!));
      final c = {'id': 'created-${backend.created.length}', ...body};
      backend.conversations.add(c);
      return c;
    }
    if (path == '/v1/conversations') {
      return {'conversations': backend.conversations};
    }
    if (path.endsWith('/snapshot')) {
      final id = path.split('/')[3];
      return {
        'conversation': backend.conversations.firstWhere((c) => c['id'] == id),
        'messages': [],
        'runs': [],
        'interactions': [],
        'toolEvents': [],
        'seq': 0,
      };
    }
    if (path.endsWith('/runs')) {
      return {
        'run': {
          'id': 'run',
          'status': 'queued',
          'requestId': body!['clientRequestId'],
        },
      };
    }
    throw StateError('Unexpected $method $path');
  }

  @override
  Stream<Json> events(String id, int seq) async* {
    yield {'type': 'subscribed', 'conversationId': id, 'seq': seq};
    yield* eventsStream.stream;
  }

  @override
  void close() {
    unawaited(eventsStream.close());
  }
}

ChatController agentController(
  AgentsBackend backend, {
  MemoryCache? cache,
  MemoryIdentity? identities,
}) => ChatController(
  cache: cache ?? MemoryCache(),
  identities:
      identities ??
      (MemoryIdentity()
        ..value = ServerIdentity(
          Uri.parse('https://host.test'),
          'A' * 64,
          token: 'test',
          deviceId: 'phone',
        )),
  apiFactory: (_) => AgentsApi(backend),
);
