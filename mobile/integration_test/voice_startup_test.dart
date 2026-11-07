import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:xon/main.dart';

import '../test/support/voice_conversation.dart' show flush;
import '../test/support/voice_page.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'voice setup reveals progress, marks failure and retries in place',
    (tester) async {
      final api = VoicePageApi();
      final room = VoicePageRoom()
        ..startGate = Completer<void>()
        ..failStart = true;
      final c = voicePageChat(api, room);
      try {
        await tester.runAsync(c.restore);
        await tester.pumpWidget(XonApp(controller: c));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('语音对话'));
        await tester.runAsync(flush);
        await tester.pump();
        final fullscreen = find.byKey(const ValueKey('voice-fullscreen'));
        final page = tester.element(fullscreen);
        expect(find.text('正在准备语音'), findsOneWidget);
        expect(find.text('取消连接'), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 450));
        expect(find.text('连接音频'), findsOneWidget);
        expect(find.text('已完成'), findsNWidgets(2));
        expect(find.text('进行中'), findsOneWidget);

        room.startGate!.complete();
        await tester.runAsync(flush);
        await tester.pumpAndSettle();
        expect(find.text('语音连接失败'), findsOneWidget);
        expect(find.text('失败'), findsOneWidget);
        expect(find.text('可以说话了'), findsNothing);

        room.failStart = false;
        room.startGate = null;
        room.microphoneGate = Completer<void>();
        await tester.tap(find.text('重试连接'));
        await tester.runAsync(flush);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 2100));
        expect(find.text('正在启用麦克风'), findsOneWidget);
        expect(find.text('已完成'), findsNWidgets(3));
        expect(find.text('可以说话了'), findsNothing);

        room.microphoneGate!.complete();
        await tester.runAsync(flush);
        await tester.pumpAndSettle();
        expect(tester.element(fullscreen), same(page));
        expect(find.text('可以说话了'), findsOneWidget);
        expect(find.text('启用麦克风'), findsNothing);
        expect(room.starts, 2);
        expect(api.submissions, isEmpty);
        await tester.tap(find.byKey(const ValueKey('voice-end')));
        await tester.runAsync(flush);
        await tester.pumpAndSettle();
        expect(fullscreen, findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        c.dispose();
      }
    },
  );
}
