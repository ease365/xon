import 'dart:async';

import 'package:xon/data.dart';

import 'conversation_api.dart' show DeletionApi;

class TitleApi extends DeletionApi {
  bool supported = true, conflict = false;
  final renames = <Json>[], creations = <Json>[];
  Json? snapshotOverride;
  int snapshotSeq = 0;
  TitleApi() {
    for (final c in conversations) {
      c['titleRevision'] = 0;
      c['titleSource'] = 'pending';
    }
  }

  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (path == '/v1/host') {
      return {
        'capabilities': {
          'conversationTitles': supported,
          'conversationDeletion': true,
        },
      };
    }
    if (path == '/v1/conversations' && method == 'POST') {
      creations.add(Json.of(body!));
      final value = {
        'id': 'c3',
        ...body,
        'titleRevision': 0,
        'titleSource': 'pending',
      };
      conversations.add(value);
      return Json.of(value);
    }
    if (path.endsWith('/runs')) {
      return {
        'run': {'id': 'run-new', 'status': 'running'},
      };
    }
    if (path.endsWith('/title')) {
      renames.add(Json.of(body!));
      final id = path.split('/')[3];
      final c = conversations.firstWhere((c) => c['id'] == id);
      if (conflict) throw ApiFailure('conversation_title_changed');
      if (c['title'] != body['title'] || c['titleSource'] != 'manual') {
        if (c['titleRevision'] != body['revision']) {
          throw ApiFailure('conversation_title_changed');
        }
        c['title'] = body['title'];
        c['titleSource'] = 'manual';
        c['titleRevision'] = (c['titleRevision'] as int) + 1;
      }
      if (loseReply) {
        loseReply = false;
        throw TimeoutException('lost');
      }
      return Json.of(c);
    }
    final result = await super.request(method, path, body);
    if (path.endsWith('/snapshot')) {
      result['seq'] = snapshotSeq;
      result['conversation'] =
          snapshotOverride ??
          Json.of(
            conversations.firstWhere((c) => c['id'] == path.split('/')[3]),
          );
    }
    return result;
  }
}
