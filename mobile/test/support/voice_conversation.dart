import 'dart:async';

import 'package:xon/controller.dart';
import 'package:xon/data.dart';
import 'package:xon/speech.dart';
import 'package:xon/features/voice/livekit_speech.dart';
import 'package:flutter_test/flutter_test.dart';

import 'memory.dart';

mixin ConversationAudio on SpeechController {
  final recordings = <Completer<String?>>[];
  final speeches = <Completer<bool>>[];
  final spoken = <String>[];
  bool completeOnCancel = true, gone = false;
  void changed() {
    if (!gone) notifyListeners();
  }

  @override
  Future<String?> dictate(ServerIdentity identity, {bool autoFinish = false}) {
    expect(autoFinish, true);
    final result = Completer<String?>();
    recordings.add(result);
    state = 'recording';
    changed();
    return result.future.whenComplete(() {
      state = 'idle';
      changed();
    });
  }

  @override
  Future<bool> speakAndWait(ServerIdentity identity, String text) {
    final done = Completer<bool>();
    speeches.add(done);
    spoken.add(text);
    state = 'playing';
    changed();
    return done.future.whenComplete(() {
      state = 'idle';
      changed();
    });
  }

  @override
  Future<void> cancel() async {
    if (completeOnCancel) {
      for (final result in recordings.where((r) => !r.isCompleted)) {
        result.complete(null);
      }
    }
    for (final result in speeches.where((r) => !r.isCompleted)) {
      result.complete(false);
    }
    state = 'idle';
    changed();
  }

  @override
  void dispose() {
    gone = true;
    super.dispose();
  }
}

class ConversationVoice extends SpeechController with ConversationAudio {}

class ConversationRoom extends LiveKitSpeech with ConversationAudio {
  @override
  Future<void> start(
    ServerApi api,
    ServerIdentity identity,
    String conversationId,
  ) async {
    state = 'recording';
  }

  @override
  Future<void> close() => cancel();

  @override
  Future<void> stopPlayback() => cancel();
}

class ConversationApi implements ServerApi {
  final stream = StreamController<Json>.broadcast();
  final submissions = <Json>[], responses = <Json>[];
  final speechEvents = <Json>[];
  final runs = <Json>[], messages = <Json>[], interactions = <Json>[];
  int seq = 0;
  bool loseSubmission = false, enableTracing = false, livekitAvailable = true;
  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (path == '/v1/host') {
      return {
        'speech': {
          'configured': true,
          'livekit': {'available': livekitAvailable},
        },
        'capabilities': {'tracing': enableTracing},
      };
    }
    if (path == '/v1/workspaces') {
      return {
        'workspaces': [
          {'id': 'project', 'name': 'Project'},
        ],
      };
    }
    if (path.endsWith('/speech-events')) {
      speechEvents.add({...body!, 'runId': path.split('/')[3]});
      event('speech.${body['phase']}', Map.of(body));
      return {'recorded': true};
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
        'seq': seq,
        'messages': messages.map((m) => Map.of(m)).toList(),
        'runs': runs.map((r) => Map.of(r)).toList(),
        'interactions': interactions.map((i) => Map.of(i)).toList(),
        'toolEvents': [],
      };
    }
    if (path.endsWith('/runs')) {
      submissions.add(Map.of(body!));
      if (loseSubmission) throw TimeoutException('Lost response');
      final run = {
        'id': 'r1',
        'requestId': body['clientRequestId'],
        'status': 'running',
      };
      runs.add(run);
      return {'run': run};
    }
    if (path.endsWith('/response')) {
      responses.add(Map.of(body!));
      interactions.removeWhere((i) => path.contains('/${i['id']}/'));
      return {};
    }
    throw StateError('Unexpected request $method $path');
  }

  void event(String type, [Json payload = const {}]) {
    if (type == 'message.completed') {
      messages.add({
        'id': 'r1:${payload['messageId']}',
        'role': 'assistant',
        'runId': 'r1',
        'text': payload['text'],
      });
    }
    if (type == 'run.completed' || type == 'run.failed') {
      for (final r in runs) {
        r['status'] = type == 'run.completed' ? 'completed' : 'failed';
      }
    }
    if (type == 'question.requested' || type == 'approval.requested') {
      interactions.add(payload['interaction'] as Json);
    }
    stream.add({
      'type': type,
      'seq': ++seq,
      'conversationId': 'c1',
      'runId': 'r1',
      'payload': payload,
    });
  }

  @override
  Stream<Json> events(String id, int afterSeq) => stream.stream;
  @override
  void close() {
    unawaited(stream.close());
  }
}

Future<void> flush() async {
  for (var i = 0; i < 10; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

ChatController create(ConversationApi api, ConversationRoom room) =>
    ChatController(
      cache: MemoryCache(),
      identities: MemoryIdentity()
        ..value = ServerIdentity(
          Uri.parse('https://192.168.0.1:8765'),
          'A' * 64,
          token: 'test',
        ),
      voice: ConversationVoice(),
      livekitVoice: room,
      apiFactory: (_) => api,
    );
