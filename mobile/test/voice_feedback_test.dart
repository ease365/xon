import 'package:xon/features/voice/presentation/voice_feedback.dart';
import 'package:xon/features/voice/presentation/voice_page.dart';
import 'package:xon/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/voice_page.dart';

void main() {
  testWidgets(
    'motion periods and bounds differ, idle and reduced motion stop ticking',
    (tester) async {
      Future<void> show(
        VoiceActivity activity, {
        bool enabled = true,
        bool reduced = false,
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: reduced),
              child: VoiceActivityMotion(
                activity: activity,
                enabled: enabled,
                child: const SizedBox(width: 120, height: 120),
              ),
            ),
          ),
        );
        await tester.pump();
      }

      double scale() => tester
          .widget<Transform>(find.byKey(const ValueKey('voice-activity-scale')))
          .transform
          .storage[0];
      await show(VoiceActivity.processing);
      await tester.pump(const Duration(milliseconds: 600));
      expect(scale(), closeTo(1.02, .001));
      await tester.pump(const Duration(milliseconds: 1200));
      expect(scale(), closeTo(.98, .001));
      await show(VoiceActivity.speaking);
      await tester.pump(const Duration(milliseconds: 300));
      expect(scale(), closeTo(1.04, .001));
      await show(VoiceActivity.speaking, reduced: true);
      await tester.pumpAndSettle();
      expect(scale(), 1);
      await show(VoiceActivity.processing, enabled: false);
      await tester.pumpAndSettle();
      expect(scale(), 1);
      await show(VoiceActivity.idle);
      await tester.pumpAndSettle();
      expect(scale(), 1);
    },
  );

  testWidgets(
    'meter updates only its region; text mode and minimization stop sampling without closing room',
    (tester) async {
      final api = VoicePageApi(), room = VoicePageRoom();
      final chat = voicePageChat(api, room);
      addTearDown(chat.dispose);
      await tester.runAsync(chat.restore);
      await tester.runAsync(chat.startVoiceConversation);
      await tester.pumpWidget(XonApp(controller: chat));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('voice-input-waveform')),
        findsOneWidget,
      );
      expect(find.text('可以说话了'), findsOneWidget);
      final closes = room.closes, starts = room.starts;
      var rebuildNotifications = 0;
      chat.addListener(() => rebuildNotifications++);
      room.levels.emit(List.filled(7, .5));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(room.inputMeter.value.bands[0], greaterThan(0));
      expect(rebuildNotifications, 0);
      expect(find.text('可以说话了'), findsOneWidget);
      room.transcript = '你好';
      room.changed();
      await tester.pump();
      expect(find.text('正在识别…'), findsOneWidget);
      room.transcript = '';
      room.changed();
      await tester.pump();
      expect(find.text('可以说话了'), findsOneWidget);
      room.levels.fail();
      await tester.pump();
      expect(find.text('音量反馈暂不可用'), findsOneWidget);
      expect(chat.dialogueActive, true);
      expect(chat.voiceConversation.pageError, isNull);
      await tester.tap(find.byKey(const ValueKey('voice-transcript-toggle')));
      await tester.pumpAndSettle();
      expect(room.inputMeter.enabled, false);
      expect(find.byKey(const ValueKey('voice-input-waveform')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('voice-transcript-toggle')));
      await tester.pumpAndSettle();
      expect(room.inputMeter.enabled, true);
      await tester.tap(find.byTooltip('最小化语音'));
      await tester.pumpAndSettle();
      expect(room.inputMeter.enabled, false);
      expect(find.byType(VoiceActivityMotion), findsNothing);
      expect(room.closes, closes);
      expect(room.starts, starts);
      await tester.tap(find.byTooltip('展开语音'));
      await tester.pumpAndSettle();
      expect(room.inputMeter.enabled, true);
      room.state = 'synthesizing';
      room.changed();
      await tester.pump();
      expect(find.text('正在处理'), findsOneWidget);
      expect(voiceActivity(chat), VoiceActivity.processing);
      room.state = 'playing';
      room.changed();
      await tester.pump();
      expect(find.text('Xon 正在讲解'), findsOneWidget);
      expect(voiceActivity(chat), VoiceActivity.speaking);
      room.remoteSpeaking = false;
      room.changed();
      await tester.pump();
      expect(find.text('正在处理'), findsOneWidget);
      expect(chat.dialogueSpeech.state, 'playing');
      room.remoteSpeaking = true;
      room.changed();
      await tester.pump();
      expect(voiceActivity(chat), VoiceActivity.speaking);
      room.state = 'recording';
      room.changed();
      await tester.pumpAndSettle();
      expect(voiceActivity(chat), VoiceActivity.idle);
      await tester.runAsync(chat.endVoiceConversation);
      await tester.pumpAndSettle();
      expect(room.inputMeter.enabled, false);
    },
  );
}
