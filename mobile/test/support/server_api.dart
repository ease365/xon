import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:xon/controller.dart';
import 'package:xon/connection_diagnostics.dart';
import 'package:xon/data.dart';

import 'memory.dart';

class Api implements ServerApi {
  final stream = StreamController<Json>.broadcast();
  final submissions = <Json>[], runs = <Json>[];
  bool timeoutNext = false, acceptBeforeTimeout = false;
  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (path == '/v1/host') return {};
    if (path == '/v1/workspaces') {
      return {
        'workspaces': [
          {'id': 'project', 'name': 'Project'},
        ],
      };
    }
    if (path == '/v1/conversations') {
      return {
        'conversations': [
          {'id': 'c1', 'title': 'Test', 'workspaceId': 'project'},
        ],
      };
    }
    if (path.endsWith('/snapshot')) {
      return {
        'conversation': {'id': 'c1', 'workspaceId': 'project'},
        'messages': [],
        'runs': runs,
        'interactions': [],
        'toolEvents': [],
        'seq': 0,
      };
    }
    if (path.endsWith('/runs')) {
      submissions.add(Map.of(body!));
      final run = {
        'id': 'run-1',
        'requestId': body['clientRequestId'],
        'status': 'queued',
      };
      if (!timeoutNext || acceptBeforeTimeout) runs.add(run);
      if (timeoutNext) {
        timeoutNext = false;
        throw TimeoutException('Lost response');
      }
      return {'run': run};
    }
    throw StateError('Unexpected request: $method $path');
  }

  @override
  Stream<Json> events(String id, int seq) => stream.stream;
  @override
  void close() {
    unawaited(stream.close());
  }
}

ChatController create(
  Api api, {
  ConnectionDiagnostics? diagnostics,
  Uri? host,
}) => ChatController(
  cache: MemoryCache(),
  identities: MemoryIdentity()
    ..value = ServerIdentity(
      host ?? Uri.parse('https://192.168.0.1:8765'),
      'A' * 64,
      token: 'test-token',
      deviceId: 'test-phone',
    ),
  apiFactory: (_) => api,
  diagnostics: diagnostics,
);

class DelayedServerApi extends Api {
  Completer<Json>? hostResponse;
  int eventSubscriptions = 0;
  @override
  Future<Json> request(String method, String path, [Json? body]) {
    if (path == '/v1/host' && hostResponse != null) {
      return hostResponse!.future;
    }
    return super.request(method, path, body);
  }

  @override
  Stream<Json> events(String id, int seq) {
    eventSubscriptions++;
    return super.events(id, seq);
  }
}

class UnreachableApi extends Api {
  int hostCalls = 0;
  Object? hostFailure;
  bool unavailable = true, failEvents = false;
  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (path == '/v1/host') {
      hostCalls++;
      if (unavailable) {
        throw hostFailure ?? TimeoutException('Server unavailable');
      }
    }
    return super.request(method, path, body);
  }

  @override
  Stream<Json> events(String id, int seq) => failEvents
      ? Stream<Json>.error(EventConnectionFailure('events_closed'))
      : super.events(id, seq);
}

// Subscription cancellation can complete in the real root zone. Let those
// callbacks finish between advances of Flutter's fake timer clock.
Future<void> pumpConnection(
  WidgetTester tester, [
  Duration elapsed = Duration.zero,
]) async {
  await tester.pump(elapsed);
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
}
