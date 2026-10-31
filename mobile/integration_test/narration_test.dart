import 'package:xon/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/voice_page.dart';
import '../test/support/voice_conversation.dart' show flush;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native fullscreen voice, transcript, minimized originals and read-only history',
    (tester) async {
      final api = VoicePageApi(),
          room = VoicePageRoom(),
          c = voicePageChat(api, room);
      Future<void> preview(String stage) async {
        // Fixed markers only; these screens contain isolated in-memory fixtures.
        // ignore: avoid_print
        print('XON_VOICE_PREVIEW_$stage');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 6)),
        );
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
        expect(find.byKey(const ValueKey('voice-fullscreen')), findsOneWidget);
        expect(find.text('说完了'), findsNothing);
        expect(find.textContaining('我检查了，一共 42'), findsNothing);
        expect(c.dialogueActive, true);
        expect(room.starts, 1);
        await preview('FULL');
        await tester.tap(find.byKey(const ValueKey('voice-transcript-toggle')));
        await tester.pumpAndSettle();
        expect(find.textContaining('我检查了，一共 42'), findsOneWidget);
        expect(find.text('项目'), findsNothing);
        await preview('TEXT');
        await tester.tap(find.byTooltip('最小化语音'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-mini-bar')), findsOneWidget);
        expect(find.text('项目'), findsOneWidget);
        expect(find.textContaining('我检查了，一共 42'), findsNothing);
        await preview('MINIMIZED');
        await tester.tap(find.byTooltip('展开语音'));
        await tester.pumpAndSettle();
        expect(find.text('收起文字'), findsOneWidget);
        expect(room.starts, 1);
        await tester.tap(find.byKey(const ValueKey('voice-end')));
        await tester.runAsync(flush);
        await tester.pumpAndSettle();
        expect(c.dialogueActive, false);
        await tester.tap(find.byTooltip('对话操作'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('语音记录'));
        await tester.pumpAndSettle();
        expect(find.textContaining('我检查了，一共 42'), findsOneWidget);
        expect(room.starts, 1);
        expect(room.spoken, isEmpty);
        expect(api.submissions, isEmpty);
        await preview('HISTORY');
        expect(tester.takeException(), isNull);
        // ignore: avoid_print
        print('XON_VOICE_PAGE_NATIVE_VERIFIED');
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        c.dispose();
      }
    },
  );
}
