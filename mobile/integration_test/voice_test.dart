import 'dart:convert';

import 'package:xon/controller.dart';
import 'package:xon/data.dart';
import 'package:xon/main.dart';
import 'package:xon/speech.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'support/voice_fixture.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Android voice turn uses real ASR, Claude, speaker and microphone', (
    tester,
  ) async {
    const pairing = String.fromEnvironment('XON_TEST_PAIRING');
    const pcm = String.fromEnvironment('XON_TEST_PCM');
    if (pairing.isEmpty || pcm.isEmpty) {
      throw StateError(
        'Provide private one-use pairing and PCM fixture via --dart-define-from-file',
      );
    }
    final audio = FixtureThenMicrophone(base64Decode(pcm));
    final speech = SpeechController(audioFactory: () => audio);
    final c = ChatController(
      cache: await SqliteCache.open(),
      identities: SecureIdentityStore(),
      voice: speech,
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(XonApp(controller: c));
    await tester.runAsync(() async {
      await c.pair(pairing);
      await c.newConversation('playground');
      expect(c.voiceConfigured, true);
      await waitFor(
        () => binding.lifecycleState?.name == 'resumed',
        seconds: 30,
      );
      await c.foreground(true);
      expect(
        c.canStartDialogue,
        true,
        reason:
            'online=${c.online}, configured=${c.voiceConfigured}, draftLength=${c.draft.length}, pending=${c.pending != null}',
      );
      await c.startVoiceConversation();
      await waitFor(() => audio.recordings >= 2 || !c.dialogueActive);
      expect(
        c.dialogueActive,
        true,
        reason:
            '${c.error}; ${speech.error}; ${c.dialogueNote}; lifecycle=${binding.lifecycleState}; recordings=${audio.recordings}',
      );
      await waitFor(() => audio.nativeBytes > 0);
      await c.endVoiceConversation();
    });
    await tester.pumpAndSettle();
    expect(audio.completions, greaterThan(0));
    expect(audio.nativeBytes, greaterThan(0));
    expect(
      c.messages.any(
        (m) => m['role'] == 'user' && (m['text'] as String).contains('不要使用工具'),
      ),
      true,
    );
    expect(
      c.messages.any(
        (m) =>
            m['role'] == 'assistant' && (m['text'] as String).contains('测试成功'),
      ),
      true,
    );
    expect(c.activeRun, isNull);
    binding.reportData = {
      'asr': true,
      'claude': true,
      'nativePlaybackCompletions': audio.completions,
      'nativeMicrophoneBytes': audio.nativeBytes,
      'continuousNextTurn': true,
    };
    // Only non-sensitive diagnostics; pairing and device tokens stay private.
    // ignore: avoid_print
    print('XON_VOICE_RESULT ${jsonEncode(binding.reportData)}');
  }, timeout: const Timeout(Duration(minutes: 4)));
}
