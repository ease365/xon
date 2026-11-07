import 'dart:async';

import 'package:xon/controller.dart';
import 'package:xon/data.dart';
import 'package:xon/features/voice/livekit_speech.dart';

import 'memory.dart';
import 'voice_conversation.dart';
import 'voice_levels.dart';

class VoicePageApi extends ConversationApi {
  final narrations = <Json>[];
  VoicePageApi() {
    runs.add({
      'id': 'history',
      'status': 'completed',
      'inputSource': 'voice_conversation',
      'voiceSessionId': 'history-audio',
    });
    messages.addAll([
      {
        'id': 'user-history',
        'role': 'user',
        'runId': 'history',
        'text': '检查结果怎么样？',
      },
      {
        'id': 'answer-history',
        'role': 'assistant',
        'runId': 'history',
        'text': '执行原文：检查完成。\n\n|项目|结果|\n|---|---|\n|检查数量|42|\n\n```ts\nconst passed = 42;\n```',
      },
    ]);
    narrations.add({
      'id': 'n-history',
      'runId': 'history',
      'status': 'completed',
      'text': '我检查了，一共 42 项，都通过了。详细结果可以在聊天里查看。',
    });
  }
  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (path == '/v1/host') {
      return {
        'speech': {
          'configured': true,
          'livekit': {'available': true, 'xonNarration': true},
        },
        'capabilities': {'tracing': true},
      };
    }
    final value = await super.request(method, path, body);
    if (path.endsWith('/snapshot')) {
      value['narrations'] = narrations.map(Json.of).toList();
    }
    if (path.endsWith('/runs')) {
      (value['run'] as Json)['voiceSessionId'] = body?['voiceSessionId'];
      (value['run'] as Json)['inputSource'] = body?['inputSource'];
    }
    return value;
  }
}

class VoicePageRoom extends ConversationRoom {
  final levels = TestVoiceLevels();
  int starts = 0, closes = 0;
  bool ready = false, failStart = false;
  Completer<void>? startGate, microphoneGate;
  @override
  String? get voiceSessionId => ready ? 'a' * 32 : null;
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
    onStartupStage?.call(VoiceStartupStage.microphone);
    await microphoneGate?.future;
    ready = true;
    xonNarrationAvailable = true;
    await super.start(api, identity, conversationId);
    unawaited(inputMeter.attach(levels));
  }

  @override
  Future<void> close() async {
    closes++;
    ready = false;
    unawaited(inputMeter.attach(null));
    await super.close();
  }
}

ChatController voicePageChat(VoicePageApi api, VoicePageRoom room) =>
    ChatController(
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
