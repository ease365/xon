import 'package:xon/controller.dart';
import 'package:xon/data.dart';
import 'package:xon/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/memory.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native LiveKit uses pinned Server signaling, microphone, remote playback and existing conversation',
    (tester) async {
      const endpoint = String.fromEnvironment('XON_TEST_HOST');
      const fingerprint = String.fromEnvironment('XON_TEST_PIN');
      const token = String.fromEnvironment('XON_TEST_DEVICE_TOKEN');
      const conversation = String.fromEnvironment('XON_TEST_CONVERSATION');
      expect(endpoint, isNotEmpty);
      final identity = ServerIdentity(
        Uri.parse(endpoint),
        fingerprint,
        token: token,
      );
      final cache = MemoryCache();
      await cache.write('$fingerprint:agent', 'claude');
      final c = ChatController(
        cache: cache,
        identities: MemoryIdentity()..value = identity,
      );
      try {
        await tester.runAsync(() => c.restore());
        expect(c.online, true);
        expect(c.conversationId, conversation);
        expect(c.livekitAvailable, true);
        await tester.pumpWidget(XonApp(controller: c));
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          try {
            await c.voiceConversation.prepareLiveKit(conversation);
          } catch (_) {
            // Only a fixed stage name, never SDK URLs/tokens or error bodies.
            // ignore: avoid_print
            print(
              'XON_LIVEKIT_FAILED_STAGE_${c.voiceConversation.livekit.connectionStage}_${c.voiceConversation.livekit.connectionFailureKind}',
            );
            rethrow;
          }
        });
        c.dialogueActive = true;
        c.voiceConversation.notify();
        await tester.pumpAndSettle();
        expect(c.dialogueActive, true);
        expect(find.byTooltip('退出语音对话'), findsOneWidget);
        final room = c.voiceConversation.livekit;
        room.purpose = 'status';
        room.runId = null;
        final spoken = await tester.runAsync(
          () => room.speakAndWait(identity, '这是隔离环境的音频验证，不会调用真实模型。'),
        );
        expect(spoken, true);
        expect(c.conversationId, conversation);
        expect(c.activeRun, isNull);
        await tester.pumpAndSettle();
        // ignore: avoid_print
        print('XON_LIVEKIT_NATIVE_PIN_MICROPHONE_PLAYBACK_VERIFIED');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 3)),
        );
        await tester.tap(find.byTooltip('退出语音对话'));
        await tester.pumpAndSettle();
        expect(c.dialogueActive, false);
        expect(c.activeRun, isNull);
        await tester.runAsync(() => c.startVoiceConversation());
        await tester.pumpAndSettle();
        expect(c.dialogueActive, true);
        expect(c.voiceStarting, false);
        expect(c.dialoguePhase, 'listening');
        expect(c.conversationId, conversation);
        await tester.tap(find.byTooltip('退出语音对话'));
        await tester.pumpAndSettle();
        expect(c.dialogueActive, false);
        expect(c.canStartDialogue, true);
        // ignore: avoid_print
        print('XON_LIVEKIT_NATIVE_START_EXIT_RETRY_VERIFIED');
        c.dialogueNote = ApiFailure('livekit_media_failed').toString();
        c.voiceConversation.notify();
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-notice')), findsOneWidget);
        expect(find.byType(SnackBar), findsNothing);
        // Synthetic failure presentation only; the real room connected above.
        // ignore: avoid_print
        print('XON_LIVEKIT_NOTICE_PREVIEW_READY');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 3)),
        );
        await tester.tap(find.byTooltip('关闭语音提示'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-notice')), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.runAsync(() => c.endVoiceConversation());
        await tester.pumpWidget(const SizedBox.shrink());
        c.dispose();
      }
    },
  );
}
