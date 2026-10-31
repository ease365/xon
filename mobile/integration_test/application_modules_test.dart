import 'package:xon/main.dart';
import 'package:xon/settings_screens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/voice_conversation.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'isolated voice flows through composer, task terminal and playback before listening again',
    (tester) async {
      // All ASR/TTS and Server traffic below is handled by in-memory fakes.
      final api = ConversationApi()..enableTracing = true,
          audio = ConversationRoom();
      final c = create(api, audio);
      try {
        await c.restore();
        api.stream.add({'type': 'subscribed', 'conversationId': 'c1'});
        await flush();
        await tester.pumpWidget(
          MaterialApp(home: AppSettingsScreen(controller: c)),
        );
        await tester.pumpAndSettle();
        expect(find.text('连续语音'), findsOneWidget);
        expect(find.text('0.4.12'), findsOneWidget);
        expect(find.text('LiveKit · 电脑已就绪'), findsOneWidget);
        expect(find.text('原有语音'), findsNothing);
        expect(find.byType(DropdownButton<String>), findsNothing);
        // ignore: avoid_print
        print('XON_LIVEKIT_ONLY_SETTINGS_VERIFIED');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 10)),
        );
        await tester.pumpWidget(XonApp(controller: c));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('语音对话'));
        await tester.pumpAndSettle();
        expect(audio.recordings.length, 1);
        audio.recordings.single.complete('验证独立模块');
        await flush();
        await tester.pumpAndSettle();
        expect(api.submissions.length, 1);
        expect(api.submissions.single['inputSource'], 'voice_conversation');
        api.event('message.completed', {
          'messageId': 'answer',
          'text': '隔离验证完成',
        });
        await flush();
        expect(audio.spoken, isEmpty);
        api.event('run.completed');
        await flush();
        await tester.pumpAndSettle();
        expect(audio.spoken.single, '隔离验证完成');
        expect(audio.recordings.length, 1);
        audio.speeches.single.complete(true);
        await flush();
        await tester.pumpAndSettle();
        expect(audio.recordings.length, 2);
        await tester.tap(find.byTooltip('退出语音对话'));
        await tester.pumpAndSettle();
        expect(c.dialogueActive, isFalse);
        expect(api.submissions.length, 1);
        expect(tester.takeException(), isNull);
        // ignore: avoid_print
        print('XON_APPLICATION_MODULES_NATIVE_VERIFIED');
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        c.dispose();
      }
    },
  );
}
