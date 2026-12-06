import 'dart:async';

import 'package:xon/controller.dart';
import 'package:xon/data.dart';
import 'package:xon/core/storage/conversation_cache.dart';
import 'package:xon/features/voice/livekit_speech.dart';
import 'package:xon/main.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory.dart';
import 'support/voice_conversation.dart';

class NarrationApi extends ConversationApi {
  final narrations = <Json>[];
  bool liveNarration = false;
  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (path == '/v1/host' && liveNarration) {
      return {
        'speech': {
          'configured': true,
          'livekit': {'available': true, 'xonNarration': true},
        },
        'capabilities': {'tracing': true},
      };
    }
    final response = await super.request(method, path, body);
    if (path.endsWith('/snapshot')) {
      response['narrations'] = narrations.map(Json.of).toList();
    }
    if (path.endsWith('/runs') && body?['voiceSessionId'] != null) {
      (response['run'] as Json)['voiceSessionId'] = body!['voiceSessionId'];
    }
    return response;
  }
}

class NarrationRoom extends LiveKitSpeech {
  final recordings = <Completer<String?>>[];
  bool ready = false;
  int rawReads = 0;
  @override
  String? get voiceSessionId => ready ? 'a' * 32 : null;
  @override
  Future<void> start(
    ServerApi api,
    ServerIdentity identity,
    String conversationId,
  ) async {
    ready = true;
    xonNarrationAvailable = true;
    state = 'recording';
  }

  @override
  Future<String?> dictate(ServerIdentity identity, {bool autoFinish = true}) {
    final done = Completer<String?>();
    recordings.add(done);
    return done.future;
  }

  @override
  Future<bool> speakAndWait(ServerIdentity identity, String text) async {
    rawReads++;
    return true;
  }

  @override
  Future<void> close() async {
    ready = false;
    for (final done in recordings.where((r) => !r.isCompleted)) {
      done.complete(null);
    }
    await super.close();
  }

  void finishNarration() {
    narrationBusy = false;
    notifyListeners();
  }
}

ChatController narrationChat(
  NarrationApi api,
  MemoryCache cache, [
  NarrationRoom? room,
]) => ChatController(
  cache: cache,
  identities: MemoryIdentity()
    ..value = ServerIdentity(
      Uri.parse('https://192.168.0.1:8765'),
      'A' * 64,
      token: 'test',
    ),
  apiFactory: (_) => api,
  voice: ConversationVoice(),
  livekitVoice: room,
);

void main() {
  testWidgets(
    'chat shows execution original while independent history keeps Xon text without audio',
    (tester) async {
      final api = NarrationApi()
        ..messages.addAll([
          {'id': 'u', 'role': 'user', 'runId': 'r1', 'text': '检查结果是什么？'},
          {
            'id': 'm',
            'role': 'assistant',
            'runId': 'r1',
            'text': '完整执行原文：42 项检查。',
          },
        ])
        ..runs.add({
          'id': 'r1',
          'status': 'completed',
          'voiceSessionId': 'audio',
        })
        ..narrations.add({
          'id': 'n',
          'runId': 'r1',
          'text': '我检查了，一共有 42 项。',
          'status': 'completed',
        });
      final c = narrationChat(api, MemoryCache());
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pumpAndSettle();
      expect(c.dialogueActive, false);
      expect(find.text('我检查了，一共有 42 项。'), findsNothing);
      expect(find.textContaining('完整执行原文', findRichText: true), findsOneWidget);
      await tester.tap(find.byTooltip('对话操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('语音记录'));
      await tester.pumpAndSettle();
      expect(find.text('我检查了，一共有 42 项。'), findsOneWidget);
      expect(find.textContaining('完整执行原文', findRichText: true), findsNothing);
      expect(c.dialogueActive, false);
    },
  );

  testWidgets(
    'failed narration exposes the original without marking the coding task complete',
    (tester) async {
      final api = NarrationApi()
        ..messages.addAll([
          {'id': 'u', 'role': 'user', 'runId': 'r1', 'text': '检查项目'},
          {'id': 'm', 'role': 'assistant', 'runId': 'r1', 'text': '执行端仍在工作。'},
        ])
        ..runs.add({'id': 'r1', 'status': 'running', 'voiceSessionId': 'audio'})
        ..narrations.add({
          'id': 'n',
          'runId': 'r1',
          'text': '',
          'status': 'failed',
        });
      final c = narrationChat(api, MemoryCache());
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pump();
      expect(c.activeRun?['status'], 'running');
      expect(find.text('Xon 讲解未完成，请查看执行原文。'), findsNothing);
      expect(find.text('执行端仍在工作。', findRichText: true), findsOneWidget);
    },
  );

  test('narration events keep their own projection, seq deduplication and cache without completing a run', () async {
    final api = NarrationApi()..runs.add({'id': 'r1', 'status': 'running'});
    final cache = MemoryCache(), c = narrationChat(api, MemoryCache());
    addTearDown(c.dispose);
    await c.restore();
    api.event('narration.delta', {
      'narrationId': 'n',
      'text': '第一点。',
      'sourceStartSeq': 1,
      'sourceEndSeq': 2,
    });
    await flush();
    api.event('narration.completed', {
      'narrationId': 'n',
      'sourceStartSeq': 1,
      'sourceEndSeq': 2,
    });
    await flush();
    expect(c.narrations.single['text'], '第一点。');
    expect(c.narrations.single['status'], 'completed');
    expect(c.messages, isEmpty);
    expect(c.activeRun?['status'], 'running');
    final snapshots = ConversationCache(cache);
    addTearDown(snapshots.dispose);
    await snapshots.writeSnapshot('test', {
      'seq': 2,
      'narrations': c.narrations,
    });
    expect(
      (await snapshots.read('test')).snapshot?['narrations'],
      c.narrations,
    );
  });

  test(
    'old snapshots default to no narration and preserve new optional fields',
    () {
      expect(ConversationSnapshot.fromJson({'seq': 0}).narrations, isEmpty);
      final snapshot = ConversationSnapshot.fromJson({
        'seq': 1,
        'narrations': [
          {
            'id': 'n',
            'runId': 'r',
            'text': '讲解',
            'status': 'cancelled',
            'future': true,
          },
        ],
      });
      expect(snapshot.narrations.single['future'], true);
      expect(snapshot.narrations.single['status'], 'cancelled');
    },
  );

  test('Server completion waits for narration playout and never re-reads execution Markdown', () async {
    final api = NarrationApi()..liveNarration = true, room = NarrationRoom();
    final c = narrationChat(api, MemoryCache(), room);
    addTearDown(c.dispose);
    await c.restore();
    await c.startVoiceConversation();
    await flush();
    room.recordings.single.complete('帮我检查');
    await flush();
    expect(api.submissions.single['voiceSessionId'], 'a' * 32);
    expect(room.narrationBusy, true);
    api.event('message.completed', {
      'messageId': 'raw',
      'text': '|项目|结果|\n|---|---|\n|检查|通过|',
    });
    api.event('run.completed');
    await flush();
    expect(c.activeRun, isNull);
    expect(room.rawReads, 0);
    expect(room.recordings.length, 1);
    room.finishNarration();
    await flush();
    expect(room.recordings.length, 2);
    await c.endVoiceConversation();
  });

  test('unknown send outcome preserves the audio association and original request ID after voice closes', () async {
    final api = NarrationApi()
          ..liveNarration = true
          ..loseSubmission = true,
        room = NarrationRoom();
    final c = narrationChat(api, MemoryCache(), room);
    addTearDown(c.dispose);
    await c.restore();
    await c.startVoiceConversation();
    await flush();
    room.recordings.single.complete('检查一下');
    await flush();
    expect(c.dialogueActive, false);
    final original = Map.of(api.submissions.single);
    expect(c.pending?['voiceSessionId'], 'a' * 32);
    expect(c.pending?['clientRequestId'], original['clientRequestId']);
    api.loseSubmission = false;
    c.connection.setStateForTesting(online: true);
    await c.retryPending();
    await flush();
    expect(api.submissions.last['voiceSessionId'], original['voiceSessionId']);
    expect(
      api.submissions.last['clientRequestId'],
      original['clientRequestId'],
    );
    expect(room.rawReads, 0);
  });
}
