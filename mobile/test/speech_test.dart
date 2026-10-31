import 'dart:async';
import 'dart:typed_data';

import 'package:xon/data.dart';
import 'package:xon/speech.dart';
import 'package:xon/screens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class Channel implements RecognitionChannel {
  final controller = StreamController<Json>();
  final bytes = <Uint8List>[];
  bool finished = false, closed = false;
  @override
  Stream<Json> get events => controller.stream;
  @override
  void write(Uint8List value) => bytes.add(value);
  @override
  void finish() {
    finished = true;
  }

  @override
  Future<void> close() async {
    closed = true;
    unawaited(controller.close());
  }
}

class Transport implements SpeechTransport {
  final channel = Channel();
  final connecting = Completer<RecognitionChannel>();
  final synthesis = Completer<Uint8List>();
  bool requested = false, synthesisCancelled = false;
  @override
  Future<RecognitionChannel> recognize(ServerIdentity identity) {
    requested = true;
    return connecting.future;
  }

  @override
  Future<Uint8List> synthesize(ServerIdentity identity, String text) =>
      synthesis.future;
  @override
  void cancelSynthesis() {
    synthesisCancelled = true;
  }
}

class Audio implements SpeechAudio {
  bool permitted = true;
  int starts = 0, plays = 0;
  final microphone = StreamController<Uint8List>();
  final done = StreamController<void>.broadcast();
  @override
  Future<bool> permission() async => permitted;
  @override
  Future<Stream<Uint8List>> record() async {
    starts++;
    return microphone.stream;
  }

  @override
  Future<void> stopRecording() async {
    await microphone.close();
  }

  @override
  Future<void> cancelRecording() async {}
  @override
  Future<void> play(Uint8List bytes) async {
    plays++;
  }

  @override
  Future<void> stopPlaying() async {}
  @override
  Stream<void> get playbackDone => done.stream;
  @override
  Future<void> dispose() async {
    unawaited(microphone.close());
    unawaited(done.close());
  }
}

class QuestionVoice extends SpeechController {
  final answer = Completer<String?>();
  @override
  Future<String?> dictate(ServerIdentity identity, {bool autoFinish = false}) {
    state = 'recording';
    notifyListeners();
    return answer.future;
  }

  @override
  Future<void> finishRecording() async {
    state = 'idle';
    answer.complete('只需要邮箱登录');
    notifyListeners();
  }
}

final identity = ServerIdentity(
  Uri.parse('https://192.168.0.1:8765'),
  'A' * 64,
  token: 'paired',
);
Future<void> flush() => Future<void>.delayed(Duration.zero);

void main() {
  test('ordinary dictation automatically ends when Android stops delivering silent audio packets', () async {
    final transport = Transport(), audio = Audio();
    final voice = SpeechController(
      transport: transport,
      audioFactory: () => audio,
    );
    addTearDown(voice.dispose);
    final result = voice.dictate(identity);
    await flush();
    transport.connecting.complete(transport.channel);
    transport.channel.controller.add({'type': 'ready'});
    await flush();
    transport.channel.controller.add({'type': 'partial', 'text': '已经说完了'});
    await Future<void>.delayed(const Duration(milliseconds: 2200));
    expect(transport.channel.finished, true);
    expect(voice.recordingEndReason, 'silence');
    transport.channel.controller.add({'type': 'final', 'text': '已经说完了'});
    expect(await result, '已经说完了');
  });
  test('background hum and punctuation-only ASR updates do not prevent automatic endpointing', () {
    final detector = PcmTurnDetector();
    final hum = Uint8List(12800);
    final data = ByteData.sublistView(hum);
    for (var i = 0; i < 6400; i++) {
      data.setInt16(i * 2, i.isEven ? 600 : -600, Endian.little);
    }
    expect(detector.add(hum), isNull);
    expect(detector.noteTranscript('你好'), true);
    for (var i = 0; i < 3; i++) {
      expect(detector.add(hum), isNull);
    }
    expect(detector.noteTranscript('你好。'), false);
    expect(detector.add(hum), TurnEnd.silence);
  });
  testWidgets(
    'a spoken clarification fills its question and requires explicit submission',
    (tester) async {
      final voice = QuestionVoice();
      addTearDown(voice.dispose);
      Map<String, String>? submitted;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: voice,
              builder: (_, _) => InteractionCard(
                interaction: {
                  'id': 'question-voice',
                  'kind': 'question',
                  'input': {
                    'questions': [
                      {
                        'question': '用什么登录方式？',
                        'options': [
                          {'label': '手机号'},
                          {'label': '邮箱'},
                        ],
                      },
                    ],
                  },
                },
                voice: voice,
                identity: identity,
                onRespond: (_, allow, [answers]) async {
                  submitted = answers;
                },
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byTooltip('语音回答'));
      await tester.pump();
      expect(voice.recording, true);
      await tester.tap(find.byTooltip('结束回答录音'));
      await tester.pumpAndSettle();
      expect(voice.error, isNull);
      expect(voice.state, 'idle');
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '只需要邮箱登录',
      );
      expect(submitted, isNull);
      await tester.tap(find.text('提交回答'));
      await tester.pump();
      expect(submitted, {'用什么登录方式？': '只需要邮箱登录'});
    },
  );
  test(
    'recognition returns only final text and never submits a coding task',
    () async {
      final transport = Transport(), audio = Audio();
      final voice = SpeechController(
        transport: transport,
        audioFactory: () => audio,
      );
      addTearDown(voice.dispose);
      final result = voice.dictate(identity);
      await flush();
      transport.connecting.complete(transport.channel);
      transport.channel.controller.add({'type': 'ready'});
      await flush();
      expect(voice.recording, true);
      audio.microphone.add(Uint8List.fromList([0, 0, 1, 0]));
      transport.channel.controller.add({'type': 'partial', 'text': '临时结果'});
      await flush();
      expect(voice.transcript, '临时结果');
      expect(voice.state, 'recording');
      await voice.finishRecording();
      expect(transport.channel.finished, true);
      expect(transport.channel.bytes.single.length, 4);
      transport.channel.controller.add({'type': 'final', 'text': '最终需求'});
      expect(await result, '最终需求');
      expect(transport.channel.closed, true);
      expect(voice.busy, false);
    },
  );
  test('permission denial does not open a cloud connection', () async {
    final transport = Transport(), audio = Audio()..permitted = false;
    final voice = SpeechController(
      transport: transport,
      audioFactory: () => audio,
    );
    addTearDown(voice.dispose);
    expect(await voice.dictate(identity), isNull);
    expect(transport.requested, false);
    expect(voice.error, contains('麦克风'));
  });
  test('cancel during connecting closes a late connection without starting the microphone', () async {
    final transport = Transport(), audio = Audio();
    final voice = SpeechController(
      transport: transport,
      audioFactory: () => audio,
    );
    addTearDown(voice.dispose);
    final result = voice.dictate(identity);
    await flush();
    final cancellation = voice.cancel();
    transport.connecting.complete(transport.channel);
    await cancellation;
    expect(await result, isNull);
    expect(audio.starts, 0);
    expect(transport.channel.closed, true);
  });
  test(
    'provider failure preserves an error and returns no partial draft',
    () async {
      final transport = Transport(), audio = Audio();
      final voice = SpeechController(
        transport: transport,
        audioFactory: () => audio,
      );
      addTearDown(voice.dispose);
      final result = voice.dictate(identity);
      await flush();
      transport.connecting.complete(transport.channel);
      transport.channel.controller.add({
        'type': 'error',
        'error': 'speech_not_configured',
      });
      expect(await result, isNull);
      expect(voice.error, contains('豆包语音'));
      expect(audio.starts, 0);
    },
  );
  test('stopping synthesis prevents delayed audio from playing', () async {
    final transport = Transport(), audio = Audio();
    final voice = SpeechController(
      transport: transport,
      audioFactory: () => audio,
    );
    addTearDown(voice.dispose);
    final speaking = voice.speak(identity, '你好');
    await flush();
    expect(voice.state, 'synthesizing');
    await voice.cancel();
    transport.synthesis.complete(Uint8List.fromList([1, 2, 3]));
    await speaking;
    expect(audio.plays, 0);
    expect(voice.busy, false);
  });
  test('spoken replies omit code blocks and have a bounded length', () {
    expect(
      speechText(
        '**你好**\n```sh\nrm -rf example\n```\n[文档](https://example.com)',
      ),
      '你好\n（代码请查看屏幕）\n文档',
    );
    expect(speechText('好' * 3000).runes.length, lessThan(1200));
  });
  test(
    'continuous recording ends on silence but waits for final recognition',
    () async {
      final transport = Transport(), audio = Audio();
      final voice = SpeechController(
        transport: transport,
        audioFactory: () => audio,
      );
      addTearDown(voice.dispose);
      var returned = false;
      final result = voice.dictate(identity, autoFinish: true).then((text) {
        returned = true;
        return text;
      });
      await flush();
      transport.connecting.complete(transport.channel);
      transport.channel.controller.add({'type': 'ready'});
      await flush();
      final spoken = Uint8List(6400);
      final samples = ByteData.sublistView(spoken);
      for (var i = 0; i < 3200; i++) {
        samples.setInt16(i * 2, 2000, Endian.little);
      }
      audio.microphone.add(spoken);
      audio.microphone.add(Uint8List(48000));
      await flush();
      expect(transport.channel.finished, true);
      expect(returned, false);
      transport.channel.controller.add({'type': 'final', 'text': '说完自动发送'});
      expect(await result, '说完自动发送');
    },
  );

  test(
    'endpoint detection ignores a click, admits quiet ASR, and bounds no input',
    () {
      final detector = PcmTurnDetector();
      final click = Uint8List.fromList([255, 127]);
      expect(detector.add(click), isNull);
      expect(detector.add(Uint8List(32000)), isNull);
      expect(detector.add(Uint8List(352000)), TurnEnd.noSpeech);
      final quiet = PcmTurnDetector()..heardText = true;
      expect(quiet.add(Uint8List(44800)), isNull);
      expect(quiet.add(Uint8List(3200)), TurnEnd.silence);
    },
  );

  test('continuous playback awaits the native completion and cancellation releases it', () async {
    final transport = Transport(), audio = Audio();
    final voice = SpeechController(
      transport: transport,
      audioFactory: () => audio,
    );
    addTearDown(voice.dispose);
    var completed = false;
    final result = voice.speakAndWait(identity, '请继续').then((ok) {
      completed = true;
      return ok;
    });
    await flush();
    transport.synthesis.complete(Uint8List.fromList([1, 2, 3]));
    await flush();
    expect(voice.state, 'playing');
    expect(completed, false);
    audio.done.add(null);
    expect(await result, true);
    final next = voice.speakAndWait(identity, '下一段');
    await flush();
    await voice.cancel();
    expect(await next, false);
    expect(voice.state, 'idle');
  });

  test('speech chunks preserve Unicode and bound each cloud request', () {
    final original = '你好😀。' * 100;
    final chunks = speechChunks(original);
    expect(chunks.join(), original);
    expect(chunks.every((c) => c.runes.length <= 180), true);
  });
  test('a native playback error pauses continuous conversation without an unhandled future', () async {
    final transport = Transport(), audio = Audio();
    final voice = SpeechController(
      transport: transport,
      audioFactory: () => audio,
    );
    addTearDown(voice.dispose);
    final result = voice.speakAndWait(identity, '播放错误测试');
    await flush();
    transport.synthesis.complete(Uint8List.fromList([1, 2, 3]));
    await flush();
    audio.done.addError(StateError('native playback failed'));
    expect(await result, false);
    expect(voice.error, contains('播放失败'));
    expect(voice.state, 'idle');
  });
}
