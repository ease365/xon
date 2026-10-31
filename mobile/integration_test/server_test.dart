import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:xon/controller.dart';
import 'package:xon/data.dart';
import 'package:xon/main.dart';

Future<void> waitFor(bool Function() ready, {int seconds = 120}) async {
  final deadline = DateTime.now().add(Duration(seconds: seconds));
  while (!ready()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Server integration timed out');
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Android pairs, streams, resumes and approves a real Debian CLI run',
    (tester) async {
      const payload = String.fromEnvironment('XON_TEST_PAIRING');
      if (payload.isEmpty) {
        throw StateError(
          'Provide one-use pairing data with --dart-define-from-file',
        );
      }
      final controller = ChatController(
        cache: await SqliteCache.open(),
        identities: SecureIdentityStore(),
      );
      await tester.pumpWidget(XonApp(controller: controller));
      await tester.runAsync(() => controller.pair(payload));
      expect(controller.online, true, reason: controller.error);
      expect(controller.workspaces, isNotEmpty);
      await controller.newConversation('playground');
      final marker = 'XON_ANDROID_${DateTime.now().millisecondsSinceEpoch}';
      controller.setDraft(
        'Do not use any tools. Remember this marker: $marker. Reply exactly PHONE_CONNECTED.',
      );
      await tester.runAsync(() async {
        expect(await controller.send(), true);
        await waitFor(() => controller.activeRun == null);
      });
      await tester.pumpAndSettle();
      expect(
        controller.messages.any(
          (message) =>
              message['role'] == 'assistant' &&
              (message['text'] as String).contains('PHONE_CONNECTED'),
        ),
        true,
      );
      controller.setDraft(
        'Do not use tools. Reply with the exact marker from my previous message.',
      );
      await tester.runAsync(() async {
        expect(await controller.send(), true);
        await waitFor(() => controller.activeRun == null);
      });
      expect(
        controller.messages.any(
          (message) =>
              message['role'] == 'assistant' &&
              (message['text'] as String).contains(marker),
        ),
        true,
      );
      controller.setDraft(
        'Use Write exactly once to create android-integration.txt in this working directory, containing exactly ANDROID_APPROVED. Wait for permission; if denied, do not retry. Then explain the result in Chinese.',
      );
      await tester.runAsync(() async {
        expect(await controller.send(), true);
        await waitFor(
          () =>
              controller.interactions.isNotEmpty ||
              controller.activeRun == null,
        );
      });
      expect(controller.interactions, isNotEmpty);
      expect(controller.interactions.first['toolName'], 'Write');
      final input = controller.interactions.first['input'] as Json;
      expect(
        input['file_path'],
        anyOf(
          'android-integration.txt',
          '/home/yangan/xon-playground/android-integration.txt',
        ),
      );
      expect((input['content'] as String).trim(), 'ANDROID_APPROVED');
      await tester.pumpAndSettle();
      final approve = find.text('允许本次');
      await tester.ensureVisible(approve);
      await tester.tap(approve);
      await tester.pump();
      await tester.runAsync(() => waitFor(() => controller.activeRun == null));
      await tester.pumpAndSettle();
      expect(controller.error, isNull);
      // Keep the final UI visible briefly for an external adb screenshot.
      binding.reportData = {
        'host': 'debian',
        'text': true,
        'resume': true,
        'approval': true,
      };
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(seconds: 8)),
      );
      controller.dispose();
    },
    timeout: const Timeout(Duration(minutes: 6)),
  );
}
