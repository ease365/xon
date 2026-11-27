import 'dart:convert';
import 'dart:io';

import 'package:xon/data.dart';
import 'package:flutter_test/flutter_test.dart';

Json fixture(String name) =>
    jsonDecode(File('../test/shared/$name-v1.json').readAsStringSync()) as Json;

void main() {
  test(
    'shared Server fixture decodes capabilities and old Servers default safely',
    () {
      final host = ServerInfo.fromJson(fixture('server'));
      expect(host.accountName, 'test-user');
      expect(host.systemName, 'Debian');
      expect(host.capabilities.approvalModes, isTrue);
      expect(host.capabilities.workspaceManagement, isFalse);
      expect(host.speechConfigured, isFalse);
      expect(host.livekitAvailable, isFalse);
      expect(host.agentSelection, isTrue);
      expect(host.agents.single['id'], 'claude');
      final old = ServerInfo.fromJson({});
      expect(old.accountName, isNull);
      expect(old.agentSelection, isFalse);
      expect(old.livekitAvailable, isFalse);
      expect(old.xonNarrationAvailable, isFalse);
      expect(old.speechProvider, 'volcengine');
      expect(
        ServerInfo.fromJson({
          'speech': {'provider': 'mimo', 'configured': true},
        }).speechProvider,
        'mimo',
      );
      expect(
        ServerInfo.fromJson({
          'speech': {
            'livekit': {'xonNarration': true},
          },
        }).xonNarrationAvailable,
        isTrue,
      );
      expect(old.agents, isEmpty);
      expect(old.capabilities.attachments, isFalse);
      expect(old.capabilities.supports('futureFlag'), isFalse);
      expect(
        ServerInfo.fromJson({
          'capabilities': {'attachments': 'true', 'futureFlag': true},
        }).capabilities.attachments,
        isFalse,
      );
      expect(
        ServerInfo.fromJson({
          'computer': {'accountName': 'secret\nvalue', 'systemName': 12},
        }).accountName,
        isNull,
      );
      expect(
        () => ServerInfo.fromJson({'capabilities': []}),
        throwsA(isA<ProtocolFailure>()),
      );
    },
  );

  test('snapshot models preserve IDs, requests, optional legacy fields and unknown data', () {
    final json = fixture('snapshot');
    json['future'] = {'keep': true};
    (json['runs'] as List).add({
      'id': 'future-run',
      'status': 'future_status',
      'futureField': 'retained',
    });
    final snapshot = ConversationSnapshot.fromJson(json);
    expect(snapshot.conversation.workspaceId, 'project');
    expect(snapshot.conversation.titleRevision, 0);
    expect(snapshot.seq, 5);
    expect(snapshot.serverTime, DateTime.utc(2026, 10, 24, 0, 0, 1));
    expect(snapshot.messages.single['text'], '检查完成');
    expect(snapshot.runs.first.requestId, 'request-1');
    expect(snapshot.runs.last.status, 'future_status');
    expect(snapshot.toJson(), json);
    expect(snapshot.runs.last.toJson()['futureField'], 'retained');
    expect(ConversationRecord.fromJson({'id': 'old'}).model, isNull);
    expect(
      WorkspaceRecord.fromJson({'id': 'project', 'name': '项目'}).path,
      isNull,
    );
    expect(WorkspaceRecord.list(null), isEmpty);
    expect(
      () => ConversationRecord.fromJson({'titleRevision': 'bad'}).titleRevision,
      throwsA(isA<ProtocolFailure>()),
    );
    expect(() => jsonRecords([null]), throwsA(isA<ProtocolFailure>()));
  });

  test('bad response decoding never includes its private body in errors', () {
    for (final text in ['private not JSON', '["private"]', 'null']) {
      try {
        decodeJsonObject(text);
        fail('must reject invalid response');
      } catch (error) {
        expect(error, isA<FormatException>());
        expect(failureSource(error), FailureSource.protocol);
        expect(error.toString(), isNot(contains('private')));
      }
    }
  });
}
