import 'dart:async';

import 'package:xon/data.dart';
import 'package:xon/main.dart';
import 'package:xon/features/voice/presentation/voice_page.dart';
import 'package:xon/features/voice/presentation/voice_transcript_view.dart';
import 'package:xon/features/voice/voice_transcript.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:xon/features/chat/presentation/user_message_bubble.dart';

import 'support/voice_page.dart';
import 'support/voice_conversation.dart' show flush;

class _SlowVoiceSubmitApi extends VoicePageApi {
  final submit = Completer<void>();
  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (method == 'POST' && path.endsWith('/runs')) await submit.future;
    return super.request(method, path, body);
  }
}

class _AssistantVoiceApi extends VoicePageApi {
  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (path == '/v1/host') {
      return {
        'speech': {
          'configured': true,
          'livekit': {
            'available': true,
            'assistant': ['claude'],
          },
        },
      };
    }
    if (path == '/v1/assistant/sessions') {
      expect(body?['conversationId'], 'c1');
      return {
        'session': {'id': 'session'},
      };
    }
    if (path == '/v1/assistant/calls/call') {
      return {
        'provider': 'claude',
        'call': {'conversationId': 'c1'},
      };
    }
    return super.request(method, path, body);
  }
}

class _AssistantVoiceRoom extends VoicePageRoom {
  final callAttempts = <String?>[];
  final failures = <String>[];

  @override
  Future<void> startAssistant(
    ServerApi api,
    ServerIdentity identity,
    String conversationId,
    String sessionId, {
    String? callId,
  }) async {
    expect(sessionId, 'session');
    callAttempts.add(callId);
    if (failures.isNotEmpty) throw ApiFailure(failures.removeAt(0));
    assistantMode = true;
    state = 'recording';
  }
}

void main() {
  testWidgets(
    'a handled incoming call can be followed by an ordinary voice session',
    (tester) async {
      final api = _AssistantVoiceApi();
      final room = _AssistantVoiceRoom()
        ..failures.addAll(['livekit_audio_failed', 'assistant_call_handled']);
      final c = voicePageChat(api, room);
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.runAsync(() => c.assistantCallAction('call', accept: true));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text('重试连接'));
        await flush();
      });
      await tester.pumpAndSettle();
      expect(find.textContaining('这通来电已经处理'), findsOneWidget);
      expect(find.text('重试连接'), findsNothing);
      await tester.runAsync(() async {
        await tester.tap(find.text('开启语音对话'));
        await flush();
      });
      await tester.pumpAndSettle();
      expect(c.dialogueActive, true);
      expect(room.callAttempts, ['call', 'call', null]);
      await tester.runAsync(c.endVoiceConversation);
    },
  );

  testWidgets(
    'assistant stays available during execution and leaves durable handoff without submitting a draft',
    (tester) async {
      final api = _AssistantVoiceApi()
        ..runs.add({'id': 'current', 'status': 'running'});
      final room = _AssistantVoiceRoom();
      final c = voicePageChat(api, room);
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pump();
      expect(c.activeRun?['id'], 'current');
      await tester.runAsync(() async {
        await tester.tap(find.text('和小助手说话'));
        await flush();
      });
      await tester.pump();
      expect(find.text('Xon 小助手'), findsOneWidget);
      expect(room.recordings, isEmpty);
      room.assistantHandoff = '好，我记下了，挂断后也会继续做。';
      room.changed();
      await tester.pump();
      expect(find.text(room.assistantHandoff), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('voice-end')));
      await tester.runAsync(flush);
      await tester.pump();
      expect(c.dialogueActive, false);
      expect(c.activeRun?['id'], 'current');
      expect(c.dialogueNote, '好，我记下了，挂断后也会继续做。');
      expect(api.submissions, isEmpty);
    },
  );

  testWidgets(
    'startup shows real steps and a delayed hint; ready voice preserves the room and text mode',
    (tester) async {
      final api = VoicePageApi(),
          room = VoicePageRoom()
            ..startGate = Completer<void>()
            ..microphoneGate = Completer<void>();
      final c = voicePageChat(api, room);
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      await tester.pumpWidget(XonApp(controller: c));
      late Future<void> starting;
      await tester.runAsync(() async {
        starting = c.startVoiceConversation();
        await flush();
      });
      await tester.pump();
      final fullscreen = find.byKey(const ValueKey('voice-fullscreen'));
      final page = tester.element(fullscreen);
      expect(find.text('正在准备语音'), findsOneWidget);
      expect(find.text('取消连接'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('voice-transcript-toggle')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('voice-input-waveform')), findsNothing);
      await tester.pump(const Duration(milliseconds: 399));
      expect(find.text('连接音频'), findsNothing);
      await tester.pump(const Duration(milliseconds: 1));
      expect(find.text('连接音频'), findsOneWidget);
      expect(find.text('已完成'), findsNWidgets(2));
      expect(find.text('进行中'), findsOneWidget);
      expect(find.text('等待'), findsOneWidget);
      expect(
        tester.getCenter(find.byType(VoiceAvatar)).dx,
        closeTo(
          tester.getCenter(find.byKey(const ValueKey('voice-fullscreen'))).dx,
          1,
        ),
      );
      expect(find.text('说完了'), findsNothing);
      expect(find.text('发送这句话'), findsNothing);
      expect(find.textContaining('我检查了，一共 42'), findsNothing);
      room.startGate!.complete();
      await tester.runAsync(flush);
      await tester.pump();
      expect(find.text('已完成'), findsNWidgets(3));
      expect(find.text('等待'), findsNothing);
      await tester.pump(const Duration(milliseconds: 1999));
      expect(find.text('正在启用麦克风'), findsNothing);
      await tester.pump(const Duration(milliseconds: 1));
      expect(find.text('正在启用麦克风'), findsOneWidget);
      expect(find.text('可以说话了'), findsNothing);
      room.microphoneGate!.complete();
      await tester.runAsync(() => starting);
      await tester.pumpAndSettle();
      expect(tester.element(fullscreen), same(page));
      expect(find.text('启用麦克风'), findsNothing);
      expect(find.text('可以说话了'), findsOneWidget);
      await tester.tap(find.byTooltip('最小化语音'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('voice-mini-bar')), findsOneWidget);
      expect(find.text('项目'), findsOneWidget);
      expect(room.starts, 1);
      await tester.tap(find.byTooltip('展开语音'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('voice-transcript-toggle')));
      await tester.pumpAndSettle();
      expect(find.textContaining('我检查了，一共 42'), findsOneWidget);
      expect(find.text('项目'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(c.dialogueActive, true);
      await tester.tap(find.byTooltip('展开语音'));
      await tester.pumpAndSettle();
      expect(find.text('收起文字'), findsOneWidget);
      expect(room.starts, 1);
      expect(room.recordings.length, 1);
      expect(api.submissions, isEmpty);
      await tester.tap(find.byKey(const ValueKey('voice-end')));
      await tester.runAsync(flush);
      await tester.pumpAndSettle();
      expect(c.dialogueActive, false);
      expect(find.byKey(const ValueKey('voice-fullscreen')), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
    },
  );

  testWidgets('voice stays fullscreen from sending through resync and reply', (
    tester,
  ) async {
    final api = _SlowVoiceSubmitApi(), room = VoicePageRoom();
    final c = voicePageChat(api, room);
    addTearDown(c.dispose);
    await tester.runAsync(c.restore);
    await tester.pumpWidget(XonApp(controller: c));
    await tester.runAsync(c.startVoiceConversation);
    await tester.pumpAndSettle();
    final page = find.byKey(const ValueKey('voice-fullscreen'));
    final pageElement = tester.element(page);
    final avatar = find.byType(VoiceAvatar);
    final idleCenter = tester.getCenter(avatar);
    void expectVoicePage() {
      expect(tester.element(page), same(pageElement));
      expect(find.byKey(const ValueKey('conversation-heading')), findsNothing);
      expect(find.text('待发送补充'), findsNothing);
      expect(tester.getCenter(avatar).dy, closeTo(idleCenter.dy, 1));
      expect(room.starts, 1);
    }

    await tester.runAsync(() async {
      room.recordings.single.complete('请检查这段代码');
      await flush();
    });
    await tester.pump();
    expect(c.sending, true);
    expect(c.draft, '请检查这段代码');
    expectVoicePage();

    await tester.runAsync(() async {
      api.submit.complete();
      await flush();
    });
    await tester.pump();
    expect(c.activeRun?['id'], 'r1');
    expectVoicePage();

    api.seq++;
    api.event('message.completed', {'messageId': 'm1', 'text': '已经检查。'});
    await tester.runAsync(flush);
    await tester.pump();
    expect(c.messages.any((m) => m['text'] == '已经检查。'), true);
    expectVoicePage();

    api.event('run.completed');
    await tester.runAsync(flush);
    room.state = 'playing';
    room.changed();
    await tester.pump();
    expect(find.text('Xon 正在讲解'), findsOneWidget);
    expectVoicePage();
    await tester.runAsync(c.endVoiceConversation);
    await tester.pumpAndSettle();
    expect(page, findsNothing);
  });

  testWidgets(
    'failed connection stays fullscreen with retry and rejects a late cancelled startup',
    (tester) async {
      final api = VoicePageApi(), room = VoicePageRoom()..failStart = true;
      final c = voicePageChat(api, room);
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.runAsync(c.startVoiceConversation);
      await tester.pumpAndSettle();
      expect(find.text('语音连接失败'), findsOneWidget);
      expect(find.text('连接音频'), findsOneWidget);
      expect(find.text('失败'), findsOneWidget);
      expect(find.text('等待'), findsOneWidget);
      expect(find.text('重试连接'), findsOneWidget);
      final back = find.widgetWithIcon(IconButton, Icons.arrow_back_rounded);
      expect(tester.widget<IconButton>(back).tooltip, '返回聊天');
      expect(find.byTooltip('最小化语音'), findsNothing);
      expect(find.widgetWithText(TextButton, '返回聊天'), findsOneWidget);
      expect(find.byKey(const ValueKey('voice-end')), findsNothing);
      await tester.tap(back);
      await tester.runAsync(flush);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('voice-fullscreen')), findsNothing);
      await tester.runAsync(c.startVoiceConversation);
      await tester.pumpAndSettle();
      expect(find.text('语音连接失败'), findsOneWidget);
      room.failStart = false;
      await tester.runAsync(() async {
        await tester.tap(find.text('重试连接'));
        await flush();
      });
      await tester.pumpAndSettle();
      expect(c.dialogueActive, true);
      expect(find.text('连接音频'), findsNothing);
      expect(room.starts, 3);
      await tester.runAsync(c.endVoiceConversation);
      await tester.pumpAndSettle();
      room.startGate = Completer<void>();
      room.failStart = true;
      late Future<void> pending;
      await tester.runAsync(() async {
        pending = c.startVoiceConversation();
        await flush();
      });
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消连接'));
      await tester.runAsync(flush);
      room.startGate!.complete();
      await tester.runAsync(() => pending);
      await tester.pumpAndSettle();
      expect(c.voiceConversation.pageVisible, false);
      expect(c.dialogueActive, false);
    },
  );

  testWidgets(
    'selecting a conversation while connecting closes presentation and rejects late results',
    (tester) async {
      final api = VoicePageApi(),
          room = VoicePageRoom()..startGate = Completer<void>();
      final c = voicePageChat(api, room);
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      await tester.pumpWidget(XonApp(controller: c));
      late Future<void> pending;
      await tester.runAsync(() async {
        pending = c.startVoiceConversation();
        await flush();
      });
      await tester.pumpAndSettle();
      await tester.runAsync(() => c.select('c1'));
      room.startGate!.complete();
      await tester.runAsync(() => pending);
      await tester.pumpAndSettle();
      expect(c.voiceConversation.pageVisible, false);
      expect(c.dialogueActive, false);
      expect(api.submissions, isEmpty);
    },
  );

  testWidgets(
    'voice history is read only, separates executor originals and labels interrupted narration',
    (tester) async {
      final api = VoicePageApi(), room = VoicePageRoom();
      api.narrations.single['status'] = 'cancelled';
      final c = voicePageChat(api, room);
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pumpAndSettle();
      expect(find.text('项目'), findsOneWidget);
      expect(find.textContaining('我检查了，一共 42'), findsNothing);
      await tester.tap(find.byTooltip('对话操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('语音记录'));
      await tester.pumpAndSettle();
      expect(find.text('检查结果怎么样？'), findsOneWidget);
      expect(find.byType(UserMessageBubble), findsOneWidget);
      expect(find.text('你'), findsNothing);
      expect(find.byTooltip('复制你的文字'), findsNothing);
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.longPress(find.text('检查结果怎么样？'));
      await tester.pumpAndSettle();
      if (find.text('全选').evaluate().isNotEmpty) {
        await tester.tap(find.text('全选'));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('复制'));
      await tester.pumpAndSettle();
      expect(copied, '检查结果怎么样？');
      expect(find.textContaining('我检查了，一共 42'), findsOneWidget);
      expect(find.text('讲解已中断，文字可能未全部播出。'), findsOneWidget);
      expect(find.text('项目'), findsNothing);
      expect(room.starts, 0);
      expect(room.spoken, isEmpty);
      expect(c.dialogueActive, false);
    },
  );

  testWidgets(
    'transcript retains scroll when minimized and streaming does not steal reading position',
    (tester) async {
      final api = VoicePageApi(), room = VoicePageRoom();
      for (var i = 0; i < 15; i++) {
        api.runs.add({
          'id': 'history$i',
          'voiceSessionId': 'old',
          'status': 'completed',
        });
        api.messages.add({
          'id': 'u$i',
          'runId': 'history$i',
          'role': 'user',
          'text': '第 $i 个问题',
        });
        api.narrations.add({
          'id': 'n$i',
          'runId': 'history$i',
          'text': '这是第 $i 段口语讲解。' * 8,
          'status': 'completed',
        });
      }
      final c = voicePageChat(api, room);
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.runAsync(c.startVoiceConversation);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('voice-transcript-toggle')));
      await tester.pumpAndSettle();
      final list = find.descendant(
        of: find.byType(VoiceTranscriptView),
        matching: find.byType(ListView),
      );
      // Start in the list padding, not a selectable text's own scrollable.
      final bounds = tester.getRect(list);
      final dragStart = Offset(bounds.left + 4, bounds.center.dy);
      await tester.dragFrom(dragStart, const Offset(0, 450));
      await tester.pumpAndSettle();
      final position = tester
          .state<ScrollableState>(
            find.descendant(of: list, matching: find.byType(Scrollable)).first,
          )
          .position;
      final before = position.pixels;
      expect(find.text('回到最新'), findsOneWidget);
      await tester.tap(find.byTooltip('最小化语音'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('展开语音'));
      await tester.pumpAndSettle();
      expect(position.pixels, closeTo(before, 1));
      api.event('narration.delta', {
        'narrationId': 'new',
        'text': '新的讲解。' * 30,
      });
      await tester.runAsync(flush);
      await tester.pumpAndSettle();
      expect(position.pixels, closeTo(before, 1));
      await tester.tap(find.text('回到最新'));
      await tester.pumpAndSettle();
      expect(position.extentAfter, lessThan(1));
      // Returning to the bottom by hand also resumes following new text.
      await tester.dragFrom(dragStart, const Offset(0, 160));
      await tester.pumpAndSettle();
      await tester.dragFrom(dragStart, const Offset(0, -900));
      await tester.pumpAndSettle();
      api.event('narration.delta', {
        'narrationId': 'new',
        'text': '继续补充。' * 30,
      });
      await tester.runAsync(flush);
      await tester.pumpAndSettle();
      expect(position.extentAfter, lessThan(1));
    },
  );

  testWidgets(
    'fullscreen approval requires explicit action; supplement editing preserves a manual draft',
    (tester) async {
      final api = VoicePageApi()..runs.add({'id': 'r1', 'status': 'running'}),
          room = VoicePageRoom();
      final c = voicePageChat(api, room);
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      await tester.pumpWidget(XonApp(controller: c));
      await tester.runAsync(c.startVoiceConversation);
      // The running task now has an intentionally continuous processing pulse.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      api.event('approval.requested', {
        'interaction': {
          'id': 'approval',
          'runId': 'r1',
          'kind': 'approval',
          'digest': 'test',
          'status': 'pending',
          'toolName': 'Bash',
          'input': {'command': 'pwd'},
        },
      });
      await tester.runAsync(flush);
      await tester.pumpAndSettle();
      expect(find.text('允许本次'), findsOneWidget);
      expect(api.responses, isEmpty);
      await tester.ensureVisible(find.text('允许本次'));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text('允许本次'));
        await flush();
      });
      if (room.speeches.isNotEmpty && !room.speeches.last.isCompleted) {
        room.speeches.last.complete(true);
      }
      await tester.runAsync(flush);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      expect(api.responses.single['allow'], true);
      room.onUtterance?.call('这条补充先保留');
      await tester.pumpAndSettle();
      expect(find.text('待发送补充'), findsOneWidget);
      await tester.tap(find.text('编辑补充'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '改为手动发送的内容');
      await tester.tap(find.text('转为手动发送'));
      await tester.runAsync(flush);
      await tester.pumpAndSettle();
      expect(c.dialogueActive, false);
      expect(c.draft, '改为手动发送的内容');
      expect(api.submissions, isEmpty);
      expect(c.activeRun?['status'], 'running');
    },
  );

  testWidgets(
    'voice controls fit a narrow screen with large text and reduced motion',
    (tester) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final api = VoicePageApi(),
          room = VoicePageRoom(),
          c = voicePageChat(api, room);
      addTearDown(c.dispose);
      await tester.runAsync(c.restore);
      await tester.runAsync(c.startVoiceConversation);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 720),
              textScaler: TextScaler.linear(1.7),
              disableAnimations: true,
            ),
            child: VoicePage(controller: c),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('结束语音'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('voice-transcript-toggle')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  test('voice projection omits text-only turns and never substitutes Markdown for missing narration', () {
    final turns = voiceTranscript(
      [
        {'id': 'q', 'runId': 'voice', 'role': 'user', 'text': '原始语音问题'},
        {'id': 'a', 'runId': 'voice', 'role': 'assistant', 'text': '|执行原文|'},
        {'id': 't', 'runId': 'text', 'role': 'user', 'text': '文字问题'},
      ],
      [
        {'id': 'voice', 'inputSource': 'voice_conversation'},
        {'id': 'text', 'inputSource': 'text'},
      ],
      [],
    );
    expect(turns.length, 1);
    expect(turns.single.userText, '原始语音问题');
    expect(turns.single.narrations, isEmpty);
  });
}
