import 'dart:async';

import 'package:xon/controller.dart';
import 'package:xon/data.dart';
import 'package:xon/features/voice/livekit_speech.dart';
import 'package:xon/main.dart';
import 'package:xon/settings_screens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory.dart';
import 'support/voice_conversation.dart';

class _PendingVoiceSessionApi extends ConversationApi {
  final started = Completer<String>();
  final response = Completer<Json>();
  final deleted = <String>[];

  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (method == 'POST' && path == '/v1/voice/sessions') {
      started.complete(body!['id'] as String);
      return response.future;
    }
    if (method == 'DELETE' && path.startsWith('/v1/voice/sessions/')) {
      deleted.add(path.split('/').last);
      return {'closed': true};
    }
    return super.request(method, path, body);
  }
}

class RoomVoice extends LiveKitSpeech {
  final recordings = <Completer<String?>>[];
  final spoken = <String>[];
  final speeches = <Completer<bool>>[];
  int starts = 0, closes = 0;
  bool gone = false;
  Completer<void>? startGate;
  bool failStart = false;
  @override
  Future<void> start(
    ServerApi api,
    ServerIdentity identity,
    String conversationId,
  ) async {
    starts++;
    onStartupStage?.call(VoiceStartupStage.audio);
    await startGate?.future;
    if (failStart) throw ApiFailure('livekit_media_failed');
    state = 'recording';
  }

  void utter(String text) {
    final waiter = recordings.where((r) => !r.isCompleted).firstOrNull;
    if (waiter != null) {
      waiter.complete(text);
    } else {
      onUtterance?.call(text);
    }
  }

  @override
  Future<String?> dictate(ServerIdentity identity, {bool autoFinish = true}) {
    final waiter = Completer<String?>();
    recordings.add(waiter);
    state = 'recording';
    return waiter.future;
  }

  @override
  Future<bool> speakAndWait(ServerIdentity identity, String text) {
    spoken.add(text);
    final done = Completer<bool>();
    speeches.add(done);
    state = 'playing';
    return done.future;
  }

  @override
  Future<void> cancel() async {
    for (final waiter in recordings.where((r) => !r.isCompleted)) {
      waiter.complete(null);
    }
    for (final done in speeches.where((r) => !r.isCompleted)) {
      done.complete(false);
    }
    state = 'recording';
  }

  @override
  Future<void> close() async {
    closes++;
    await cancel();
    state = 'idle';
  }
}

class LiveKitApi extends ConversationApi {
  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (path == '/v1/host') {
      return {
        'capabilities': {'tracing': true},
        'speech': {
          'configured': true,
          'livekit': {'available': true},
        },
      };
    }
    return super.request(method, path, body);
  }
}

ChatController livekitChat(LiveKitApi api, RoomVoice room) => ChatController(
  cache: MemoryCache(),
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
  final voiceIdentity = ServerIdentity(
    Uri.parse('https://192.168.0.1:8765'),
    'A' * 64,
    token: 'test',
  );

  test(
    'a voice room created after cancellation is closed by its original ID',
    () async {
      final api = _PendingVoiceSessionApi(), room = LiveKitSpeech();
      addTearDown(room.dispose);
      final opening = room.start(api, voiceIdentity, 'c1');
      final id = await api.started.future;
      await room.close();
      expect(api.deleted, [id]);
      api.response.complete({});
      await opening;
      expect(api.deleted, [id, id]);
      expect(room.state, 'idle');
    },
  );

  test('LiveKit preserves a definitive call failure from the server', () async {
    final api = _PendingVoiceSessionApi(), room = LiveKitSpeech();
    addTearDown(room.dispose);
    final opening = room.startAssistant(
      api,
      voiceIdentity,
      'c1',
      'session',
      callId: 'call',
    );
    final failed = expectLater(
      opening,
      throwsA(
        isA<ApiFailure>().having(
          (error) => error.code,
          'code',
          'assistant_call_handled',
        ),
      ),
    );
    final id = await api.started.future;
    api.response.completeError(ApiFailure('assistant_call_handled'));
    await failed;
    expect(api.deleted, [id]);
  });

  testWidgets(
    'voice button shows connection progress, reports media failure, and permits retry',
    (tester) async {
      final api = LiveKitApi(),
          room = RoomVoice()
            ..startGate = Completer<void>()
            ..failStart = true;
      final c = livekitChat(api, room);
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.runAsync(() async {
        await tester.tap(find.byTooltip('语音对话'));
        await flush();
      });
      await tester.pump();
      expect(c.voiceStarting, true);
      expect(find.text('正在准备语音'), findsOneWidget);
      expect(find.byTooltip('语音对话'), findsNothing);
      expect(find.textContaining('正在结束上一轮语音'), findsNothing);
      room.startGate!.complete();
      await tester.runAsync(flush);
      for (var frame = 0; frame < 20; frame++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(
        c.voiceStarting,
        false,
        reason:
            'room starts=${room.starts}, recovery=${c.localRecoveryBlocked}, online=${c.online}, closes=${room.closes}',
      );
      expect(
        c.canStartDialogue,
        true,
        reason:
            'room starts=${room.starts}, recovery=${c.localRecoveryBlocked}, online=${c.online}, closes=${room.closes}',
      );
      expect(find.textContaining('语音媒体连接超时'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      expect(find.text('重试连接'), findsOneWidget);
      room.failStart = false;
      room.startGate = null;
      await tester.runAsync(() async {
        await tester.tap(find.text('重试连接'));
        await flush();
      });
      for (var frame = 0; frame < 20; frame++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(c.dialogueActive, true);
      expect(c.voiceStarting, false);
      expect(c.dialoguePhase, 'listening');
      expect(room.starts, 2);
      await tester.tap(find.byKey(const ValueKey('voice-end')));
      await tester.runAsync(flush);
      for (var frame = 0; frame < 20; frame++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(c.dialogueActive, false);
      expect(
        c.canStartDialogue,
        true,
        reason:
            'room starts=${room.starts}, recovery=${c.localRecoveryBlocked}, online=${c.online}, closes=${room.closes}',
      );
      expect(api.submissions, isEmpty);
    },
  );

  testWidgets(
    'exiting while voice is connecting hides progress and rejects late failure',
    (tester) async {
      final api = LiveKitApi(),
          room = RoomVoice()
            ..startGate = Completer<void>()
            ..failStart = true;
      final c = livekitChat(api, room);
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.runAsync(() async {
        await tester.tap(find.byTooltip('语音对话'));
        await flush();
      });
      await tester.pump();
      await tester.tap(find.text('取消连接'));
      await tester.runAsync(flush);
      await tester.pump();
      expect(
        c.voiceStarting,
        false,
        reason:
            'room starts=${room.starts}, recovery=${c.localRecoveryBlocked}, online=${c.online}, closes=${room.closes}',
      );
      expect(find.text('正在准备语音'), findsNothing);
      room.startGate!.complete();
      await tester.runAsync(flush);
      for (var frame = 0; frame < 20; frame++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(
        c.canStartDialogue,
        true,
        reason:
            'room starts=${room.starts}, recovery=${c.localRecoveryBlocked}, online=${c.online}, closes=${room.closes}',
      );
      expect(c.dialogueNote, isEmpty);
      expect(find.textContaining('语音媒体连接超时'), findsNothing);
      expect(api.submissions, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  test('a supplement received while submitting cannot enter a different conversation draft', () async {
    final api = LiveKitApi(), room = RoomVoice();
    final c = livekitChat(api, room);
    addTearDown(c.dispose);
    await c.restore();
    c.dialogueActive = true;
    c.sending = true;
    room.utter('原会话的补充');
    c.conversationId = 'another-conversation';
    c.setDraft('新会话的草稿');
    c.sending = false;
    c.voiceConversation.contextChanged();
    expect(c.draft, '新会话的草稿');
    expect(api.submissions, isEmpty);
  });
  test(
    'exiting during room connection rejects a late start and late utterance',
    () async {
      final api = LiveKitApi(),
          room = RoomVoice()..startGate = Completer<void>();
      final c = livekitChat(api, room);
      addTearDown(c.dispose);
      await c.restore();
      final starting = c.startVoiceConversation();
      await flush();
      expect(c.canStartDialogue, false);
      await c.endVoiceConversation();
      room.startGate!.complete();
      await starting;
      room.utter('迟到的转写');
      await flush();
      expect(c.dialogueActive, false);
      expect(api.submissions, isEmpty);
      expect(c.draft, isEmpty);
    },
  );
  testWidgets(
    'retired legacy preference is ignored and settings expose only LiveKit status',
    (tester) async {
      final api = LiveKitApi(), room = RoomVoice(), c = livekitChat(api, room);
      addTearDown(c.dispose);
      await c.cache.write('voice:engine', 'legacy');
      await tester.runAsync(c.restore);
      await tester.pumpWidget(
        MaterialApp(home: AppSettingsScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      expect(find.text('连续语音'), findsOneWidget);
      expect(find.text('版本未知'), findsOneWidget);
      expect(find.text('LiveKit · 电脑已就绪'), findsOneWidget);
      expect(find.text('原有语音'), findsNothing);
      expect(find.byType(DropdownButton<String>), findsNothing);
      await tester.runAsync(c.startVoiceConversation);
      expect(room.starts, 1);
      expect(c.dialogueActive, true);
      await tester.runAsync(c.endVoiceConversation);
    },
  );

  test('unavailable LiveKit does not use ordinary dictation as a conversation fallback', () async {
    final api = ConversationApi()..livekitAvailable = false;
    final room = ConversationRoom(), c = create(api, room);
    addTearDown(c.dispose);
    await c.restore();
    await c.startVoiceConversation();
    expect(c.dialogueActive, false);
    expect(c.error, contains('检查电脑上的 LiveKit 服务'));
    expect(room.recordings, isEmpty);
    expect((c.voice as ConversationVoice).recordings, isEmpty);
    expect(api.submissions, isEmpty);
    // Ordinary manual playback remains available without a LiveKit room.
    final playback = c.readMessage({'text': '手动播报仍然可用'});
    await flush();
    final ordinary = c.voice as ConversationVoice;
    expect(ordinary.spoken.single, '手动播报仍然可用');
    ordinary.speeches.single.complete(true);
    await playback;
  });
  test('speech during CLI execution merges a visible draft and sends once only after the Server terminal', () async {
    final api = LiveKitApi()..runs.add({'id': 'r1', 'status': 'running'}),
        room = RoomVoice();
    final c = livekitChat(api, room);
    addTearDown(c.dispose);
    await c.restore();
    await c.startVoiceConversation();
    await flush();
    room.utter('先看看登录模块');
    room.utter('也考虑多设备登录');
    await flush();
    expect(c.draft, '先看看登录模块\n也考虑多设备登录');
    expect(c.queuedVoiceDraft, true);
    expect(api.submissions, isEmpty);
    api.event('message.completed', {'messageId': 'm1', 'text': '上一轮回答'});
    await flush();
    expect(api.submissions, isEmpty);
    expect(room.spoken, isEmpty);
    api.event('run.completed');
    await flush();
    expect(api.submissions.single['text'], '先看看登录模块\n也考虑多设备登录');
    expect(api.submissions.single['inputSource'], 'voice_conversation');
    expect(room.spoken, isEmpty);
    await c.endVoiceConversation();
  });
  test(
    'editing or cancelling a supplement prevents its automatic submission',
    () async {
      final api = LiveKitApi()..runs.add({'id': 'r1', 'status': 'running'}),
          room = RoomVoice();
      final c = livekitChat(api, room);
      addTearDown(c.dispose);
      await c.restore();
      await c.startVoiceConversation();
      await flush();
      room.utter('补充内容');
      await flush();
      c.cancelQueuedVoice();
      expect(c.draft, isEmpty);
      expect(c.dialogueActive, true);
      room.utter('另一条补充');
      await flush();
      c.setDraft('编辑后的补充');
      await flush();
      expect(c.dialogueActive, false);
      api.event('run.completed');
      await flush();
      expect(api.submissions, isEmpty);
      expect(c.draft, '编辑后的补充');
    },
  );
  test(
    'failed task retains supplements and exiting voice never stops the CLI',
    () async {
      final api = LiveKitApi()..runs.add({'id': 'r1', 'status': 'running'}),
          room = RoomVoice();
      final c = livekitChat(api, room);
      addTearDown(c.dispose);
      await c.restore();
      await c.startVoiceConversation();
      await flush();
      room.utter('保留的补充');
      api.event('run.failed');
      await flush();
      expect(api.submissions, isEmpty);
      expect(c.draft, '保留的补充');
      expect(room.spoken.single, contains('未正常完成'));
      room.speeches.single.complete(true);
      await flush();
      expect(c.dialogueActive, false);
      expect(api.responses, isEmpty);
    },
  );
  test('an unknown follow-up send retains its original request id and does not replay', () async {
    final api = LiveKitApi()..runs.add({'id': 'r1', 'status': 'running'}),
        room = RoomVoice();
    final c = livekitChat(api, room);
    addTearDown(c.dispose);
    await c.restore();
    await c.startVoiceConversation();
    await flush();
    room.utter('下一轮');
    api.loseSubmission = true;
    api.event('run.completed');
    await flush();
    expect(c.pending, isNotNull);
    expect(c.dialogueActive, false);
    expect(
      c.pending!['clientRequestId'],
      api.submissions.single['clientRequestId'],
    );
    expect(api.submissions.length, 1);
  });
}
