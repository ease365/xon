import 'dart:convert';

import 'package:xon/controller.dart';
import 'package:xon/data.dart';
import 'package:xon/main.dart';
import 'package:xon/speech.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/memory.dart';
import 'support/voice_fixture.dart' show FixtureThenMicrophone, waitFor;

class ObservedSpeech extends SpeechController {
  int turns = 0;
  String? firstEndReason;
  ObservedSpeech(FixtureThenMicrophone audio)
    : super(audioFactory: () => audio);
  @override
  Future<String?> dictate(
    ServerIdentity identity, {
    bool autoFinish = true,
  }) async {
    final first = turns++ == 0;
    final text = await super.dictate(identity, autoFinish: autoFinish);
    if (first) firstEndReason = recordingEndReason;
    return text;
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'automatic endpoint reaches real ASR, streamed CLI, native playback and next microphone turn',
    (tester) async {
      const pcm = String.fromEnvironment('XON_TEST_PCM');
      expect(
        pcm.isNotEmpty,
        true,
        reason:
            'Provide a non-sensitive PCM fixture with --dart-define-from-file.',
      );
      final audio = FixtureThenMicrophone(base64Decode(pcm));
      final speech = ObservedSpeech(audio);
      // Reuse the existing paired identity; never replace it or persist test input.
      final c = ChatController(
        cache: MemoryCache(),
        identities: SecureIdentityStore(),
        voice: speech,
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.runAsync(() async {
        await c.restore();
        expect(c.online, true, reason: c.error);
        expect(c.workspaces.any((w) => w['id'] == 'playground'), true);
        await c.newConversation('playground');
        await waitFor(
          () => binding.lifecycleState?.name == 'resumed',
          seconds: 30,
        );
        await c.foreground(true);
        await c.startVoiceConversation();
        await waitFor(
          () => audio.recordings >= 2 || !c.dialogueActive,
          seconds: 120,
        );
        expect(
          c.dialogueActive,
          true,
          reason: '${c.error}; ${speech.error}; ${c.dialogueNote}',
        );
        expect(speech.firstEndReason, 'silence');
        await waitFor(() => audio.nativeBytes > 0, seconds: 15);
        expect(audio.completions, greaterThan(0));
        expect(
          c.messages.any((m) => m['role'] == 'assistant' && m['complete'] == 1),
          true,
        );
        await c.endVoiceConversation();
      });
      binding.reportData = {
        'autoEndpoint': speech.firstEndReason,
        'nativePlaybackCompletions': audio.completions,
        'nextMicrophoneBytes': audio.nativeBytes,
      };
      // No pairing data, credentials, audio or private message content in output.
      // ignore: avoid_print
      print('XON_AUTO_VOICE_RESULT ${jsonEncode(binding.reportData)}');
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
