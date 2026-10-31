import 'package:xon/features/chat/presentation/chat_timeline.dart';
import 'package:xon/features/chat/presentation/user_message_bubble.dart';
import 'package:xon/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/voice_page.dart';
import '../test/support/voice_conversation.dart' show flush;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native menu background drag and shared user bubbles in voice history',
    (tester) async {
      final api = VoicePageApi(), room = VoicePageRoom();
      for (var i = 0; i < 20; i++) {
        api.runs.add({
          'id': 'text-$i',
          'status': 'completed',
          'inputSource': 'text',
        });
        api.messages.addAll([
          {
            'id': 'u-$i',
            'runId': 'text-$i',
            'role': 'user',
            'text': '第 ${i + 1} 个测试问题',
          },
          {
            'id': 'a-$i',
            'runId': 'text-$i',
            'role': 'assistant',
            'text': '这是用于验证菜单外上下滑动的独立测试内容。' * 8,
          },
        ]);
      }
      final c = voicePageChat(api, room);
      Future<void> preview(String stage) async {
        // Fixed markers, only memory fixtures; no production chat is read.
        // ignore: avoid_print
        print('XON_CONVERSATION_PREVIEW_$stage');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 4)),
        );
      }

      try {
        await tester.runAsync(c.restore);
        api.stream.add({'type': 'subscribed', 'conversationId': 'c1'});
        await tester.runAsync(flush);
        await tester.pumpWidget(XonApp(controller: c));
        await tester.pumpAndSettle();
        final timeline = find.byType(ChatTimeline);
        final position = tester
            .state<ScrollableState>(
              find
                  .descendant(of: timeline, matching: find.byType(Scrollable))
                  .first,
            )
            .position;
        await tester.tap(find.byTooltip('对话操作'));
        await tester.pumpAndSettle();
        await preview('MENU');
        final before = position.pixels;
        final bounds = tester.getRect(timeline);
        await tester.dragFrom(
          Offset(bounds.left + 16, bounds.center.dy),
          const Offset(0, -220),
        );
        await tester.pumpAndSettle();
        expect(position.pixels, greaterThan(before + 80));
        expect(find.byKey(const ValueKey('action-menu-surface')), findsNothing);
        await preview('SCROLLED');
        await tester.tap(find.byTooltip('对话操作'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('语音记录'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-history')), findsOneWidget);
        expect(find.byType(UserMessageBubble), findsOneWidget);
        expect(find.text('检查结果怎么样？'), findsOneWidget);
        expect(find.text('你'), findsNothing);
        expect(room.starts, 0);
        expect(api.submissions, isEmpty);
        await preview('HISTORY');
        expect(tester.takeException(), isNull);
        // ignore: avoid_print
        print('XON_CONVERSATION_PRESENTATION_NATIVE_VERIFIED');
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        c.dispose();
      }
    },
  );
}
