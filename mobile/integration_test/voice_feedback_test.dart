import 'dart:async';
import 'dart:math' as math;

import 'package:xon/features/voice/presentation/voice_feedback.dart';
import 'package:xon/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/voice_page.dart';
import '../test/support/voice_conversation.dart' show flush;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  testWidgets(
    'native voice waveform, processing and playback motion, hidden cleanup',
    (tester) async {
      final api = VoicePageApi(), room = VoicePageRoom();
      final c = voicePageChat(api, room);
      Timer? input;
      Future<void> preview(String stage, int seconds) async {
        // Fixed markers and entirely synthetic signals, never microphone data.
        // ignore: avoid_print
        print('XON_FEEDBACK_PREVIEW_$stage');
        await tester.runAsync(
          () => Future<void>.delayed(Duration(seconds: seconds)),
        );
        await tester.pump();
      }

      try {
        await tester.runAsync(c.restore);
        api.stream.add({'type': 'subscribed', 'conversationId': 'c1'});
        await tester.runAsync(flush);
        await tester.pumpWidget(XonApp(controller: c));
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await tester.tap(find.byTooltip('语音对话'));
          await flush();
        });
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('voice-input-waveform')),
          findsOneWidget,
        );
        expect(room.inputMeter.enabled, true);
        await preview('IDLE', 3);
        await tester.runAsync(() async {
          var tick = 0;
          input = Timer.periodic(const Duration(milliseconds: 40), (_) {
            final loudness = .25 + .65 * (1 + math.sin(tick++ * .3)) / 2;
            room.levels.emit(
              [.25, .5, .75, 1, .7, .45, .2].map((v) => v * loudness).toList(),
            );
          });
          await Future<void>.delayed(const Duration(milliseconds: 150));
        });
        await tester.pump();
        expect(room.inputMeter.value.bands[3], greaterThan(0));
        await preview('INPUT', 5);
        input!.cancel();
        await preview('SILENCE', 2);
        expect(room.inputMeter.value.bands.every((v) => v == 0), true);
        room.state = 'synthesizing';
        room.changed();
        await tester.pump();
        expect(find.text('正在处理'), findsOneWidget);
        await preview('PROCESSING', 6);
        room.state = 'playing';
        room.changed();
        await tester.pump();
        expect(find.text('Xon 正在讲解'), findsOneWidget);
        await preview('SPEAKING', 5);
        room.remoteSpeaking = false;
        room.changed();
        await tester.pump();
        expect(find.text('正在处理'), findsOneWidget);
        await preview('INTERRUPTED', 2);
        room.remoteSpeaking = true;
        room.changed();
        await tester.pump();
        expect(find.text('Xon 正在讲解'), findsOneWidget);
        await preview('RESUMED', 2);
        room.state = 'recording';
        room.changed();
        await tester.pumpAndSettle();
        final starts = room.starts, closes = room.closes;
        await tester.tap(find.byTooltip('最小化语音'));
        await tester.pumpAndSettle();
        expect(room.inputMeter.enabled, false);
        expect(find.byType(VoiceActivityMotion), findsNothing);
        expect(room.starts, starts);
        expect(room.closes, closes);
        await preview('MINIMIZED', 3);
        await tester.tap(find.byTooltip('展开语音'));
        await tester.pumpAndSettle();
        expect(room.inputMeter.enabled, true);
        await tester.tap(find.byKey(const ValueKey('voice-transcript-toggle')));
        await tester.pumpAndSettle();
        expect(room.inputMeter.enabled, false);
        await tester.tap(find.byKey(const ValueKey('voice-end')));
        await tester.runAsync(flush);
        await tester.pumpAndSettle();
        expect(c.dialogueActive, false);
        expect(room.inputMeter.enabled, false);
        expect(tester.takeException(), isNull);
        // ignore: avoid_print
        print('XON_VOICE_FEEDBACK_NATIVE_VERIFIED');
      } finally {
        input?.cancel();
        await tester.pumpWidget(const SizedBox.shrink());
        c.dispose();
      }
    },
  );
}
