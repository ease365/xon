import 'package:xon/data.dart';
import 'package:xon/main.dart';
import 'package:xon/controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/background_conversation.dart';
import '../test/support/memory.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'completed conversation permits sending while background services continue',
    (tester) async {
      final api = BackgroundApi();
      final identity = MemoryIdentity()
        ..value = ServerIdentity(Uri.parse('https://127.0.0.1:1'), 'A' * 64);
      final c = ChatController(
        cache: MemoryCache(),
        identities: identity,
        apiFactory: (_) => api,
      );
      try {
        await tester.runAsync(c.restore);
        api.stream.add({'type': 'subscribed', 'conversationId': 'c1'});
        await tester.pumpWidget(XonApp(controller: c));
        c.setDraft('继续提问');
        await tester.pumpAndSettle();
        expect(c.activeRun, isNull);
        expect(find.textContaining('已完成'), findsOneWidget);
        expect(find.text('有 4 项后台任务在运行，可继续发送消息'), findsOneWidget);
        expect(find.byTooltip('停止任务'), findsNothing);
        await tester.tap(find.byKey(const ValueKey('open-background-tasks')));
        await tester.pumpAndSettle();
        for (final name in [
          'LiveKit Server',
          'Token Server',
          '语音 Agent',
          'Pipecat Bot',
        ]) {
          expect(find.text(name), findsOneWidget);
        }
        expect(find.text('运行中'), findsNWidgets(4));
        // ignore: avoid_print
        print('XON_BACKGROUND_SERVICE_LIST_VISIBLE');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 8)),
        );
        await tester.tap(find.byTooltip('关闭后台任务'));
        await tester.pumpAndSettle();
        final send = find.byTooltip('发送');
        expect(send, findsOneWidget);
        // ignore: avoid_print
        print('XON_COMPLETED_BACKGROUND_SEND_VISIBLE');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 8)),
        );
        await tester.tap(send);
        await tester.pumpAndSettle();
        expect(api.submissions.single['text'], '继续提问');
        expect(c.activeRun?['id'], 'run-1');
        expect(find.byTooltip('停止任务'), findsOneWidget);
        // Sending refreshes the snapshot and subscribes again, as the real Server
        // acknowledges on the new subscription before live state is confirmed.
        api.stream.add({'type': 'subscribed', 'conversationId': 'c1'});
        await tester.pumpAndSettle();
        var seq = 0;
        void emit(String type, Json payload) => api.stream.add({
          'type': type,
          'runId': 'run-1',
          'conversationId': 'c1',
          'seq': ++seq,
          'createdAt': DateTime.now().toUtc().toIso8601String(),
          'payload': payload,
        });
        emit('run.completed', {});
        await tester.pumpAndSettle();
        c.setDraft('第三条问题');
        await tester.pumpAndSettle();
        expect(c.activeRun, isNull);
        expect(find.byTooltip('发送'), findsOneWidget);
        expect(find.text('有 4 项后台任务在运行，可继续发送消息'), findsOneWidget);
        emit('session.background', {'count': 0, 'state': 'none'});
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('background-task-notice')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        c.dispose();
      }
    },
  );
}
