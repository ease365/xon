import 'package:xon/data.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/voice_conversation.dart';

void main() {
  test(
    'remembering a permission sends only the explicitly selected option',
    () async {
      final api = ConversationApi();
      final voice = ConversationRoom();
      final c = create(api, voice);
      addTearDown(c.dispose);
      await c.restore();
      final approval = {
        'id': 'a1',
        'kind': 'approval',
        'toolName': 'Bash',
        'digest': 'digest',
        'input': {'command': 'npm test'},
        'permissionOptions': [
          {'id': 'rule-id', 'label': 'Bash(npm test *)'},
        ],
      };
      expect(api.responses, isEmpty);
      await c.rememberApproval(approval, 'rule-id');
      expect(api.responses.single, {
        'digest': 'digest',
        'allow': true,
        'remember': 'rule-id',
      });
    },
  );
  test(
    'a stale failed snapshot does not cancel a newly submitted voice question',
    () async {
      final api = ConversationApi(), voice = ConversationRoom();
      final c = create(api, voice);
      addTearDown(c.dispose);
      await c.restore();
      await c.cache.write('${c.identity!.fingerprint}:snapshot:c1', {
        'conversation': {'id': 'c1', 'workspaceId': 'project'},
        'seq': 0,
        'messages': [],
        'interactions': [],
        'toolEvents': [],
        'runs': [
          {'id': 'old-run', 'status': 'failed'},
        ],
      });
      await c.startVoiceConversation();
      await flush();
      voice.recordings.single.complete('新的提问');
      await flush();
      expect(c.dialogueActive, true);
      expect(voice.spoken, isEmpty);
      api.event('message.completed', {'messageId': 'm1', 'text': '新任务成功'});
      api.event('run.completed');
      await flush();
      expect(voice.spoken.single, '新任务成功');
      await c.endVoiceConversation();
    },
  );

  test('an event disconnect pauses audio and reports the safe close code after reconnect', () async {
    final api = ConversationApi()..enableTracing = true;
    api.runs.add({'id': 'r1', 'status': 'running'});
    final voice = ConversationRoom();
    final c = create(api, voice);
    addTearDown(c.dispose);
    await c.restore();
    await c.startVoiceConversation();
    api.stream.addError(EventConnectionFailure('events_closed', 1006));
    await flush();
    expect(c.dialogueActive, false);
    await c.reconnect();
    await flush();
    expect(
      api.speechEvents.any(
        (e) => e['errorCode'] == 'events_closed' && e['connectionCode'] == 1006,
      ),
      true,
    );
  });
  test('three manual approvals still lead to spoken reply with correlated telemetry', () async {
    final api = ConversationApi()..enableTracing = true;
    api.runs.add({'id': 'r1', 'status': 'running'});
    final voice = ConversationRoom();
    final chat = create(api, voice);
    addTearDown(chat.dispose);
    await chat.restore();
    await chat.startVoiceConversation();
    for (var i = 0; i < 3; i++) {
      final approval = <String, dynamic>{
        'id': 'a$i',
        'runId': 'r1',
        'kind': 'approval',
        'digest': 'digest$i',
        'status': 'pending',
        'toolName': 'Bash',
        'input': {'command': 'pwd'},
      };
      api.event('approval.requested', {'interaction': approval});
      await flush();
      expect(voice.spoken.last, contains('需要你确认'));
      voice.speeches.last.complete(true);
      await flush();
      await chat.respond(approval, true);
      await flush();
    }
    api.event('message.completed', {'messageId': 'm1', 'text': '这是最终回复。'});
    api.event('run.completed');
    await flush();
    expect(voice.spoken.last, '这是最终回复。');
    voice.speeches.last.complete(true);
    await flush();
    expect(api.responses.length, 3);
    expect(
      api.speechEvents
          .where((e) => e['purpose'] == 'approval' && e['phase'] == 'completed')
          .length,
      3,
    );
    expect(
      api.speechEvents.any(
        (e) =>
            e['purpose'] == 'reply' &&
            e['phase'] == 'completed' &&
            e['runId'] == 'r1',
      ),
      true,
    );
    expect(chat.dialogueActive, true);
    expect(voice.recordings.length, 1);
    await chat.endVoiceConversation();
  });

  test('failed CLI output is announced without presenting the partial text as a finished answer', () async {
    final api = ConversationApi()..enableTracing = true;
    api.runs.add({'id': 'r1', 'status': 'running'});
    final voice = ConversationRoom();
    final c = create(api, voice);
    addTearDown(c.dispose);
    await c.restore();
    await c.startVoiceConversation();
    api.event('message.delta', {'messageId': 'm1', 'text': '尚未完成的回复'});
    api.event('run.failed', {'reason': 'invalid_cli_output'});
    await flush();
    expect(voice.spoken.single, contains('电脑任务未正常完成'));
    expect(voice.spoken.single, isNot(contains('尚未完成的回复')));
    expect(c.messages.single['complete'], 0);
    voice.speeches.single.complete(true);
    await flush();
    expect(c.dialogueActive, false);
    expect(c.dialogueNote, contains('文字可能不完整'));
    expect(
      api.speechEvents.any(
        (e) => e['purpose'] == 'status' && e['phase'] == 'completed',
      ),
      true,
    );
    expect(voice.recordings, isEmpty);
  });
  test(
    'final speech sends once; listening resumes only after playback ends',
    () async {
      final api = ConversationApi()..enableTracing = true;
      final voice = ConversationRoom();
      final c = create(api, voice);
      addTearDown(c.dispose);
      await c.restore();
      await c.startVoiceConversation();
      await flush();
      expect(voice.recordings.length, 1);
      voice.recordings.last.complete('我想做邮箱登录');
      await flush();
      expect(api.submissions.single['text'], '我想做邮箱登录');
      expect(api.submissions.single['inputSource'], 'voice_conversation');
      api.event('message.completed', {'messageId': 'm1', 'text': '需要验证码还是密码？'});
      api.event('run.completed');
      await flush();
      expect(voice.spoken.single, '需要验证码还是密码？');
      expect(voice.recordings.length, 1);
      voice.speeches.last.complete(true);
      await flush();
      expect(voice.recordings.length, 2);
      await c.endVoiceConversation();
      await flush();
      expect(api.submissions.length, 1);
    },
  );

  test(
    'clarification answers submit, but tool approval waits for a tap',
    () async {
      final api = ConversationApi()
        ..runs.add({'id': 'r1', 'status': 'running'});
      final voice = ConversationRoom();
      final c = create(api, voice);
      addTearDown(c.dispose);
      await c.restore();
      await c.startVoiceConversation();
      api.event('question.requested', {
        'interaction': {
          'id': 'q1',
          'kind': 'question',
          'digest': 'question-digest',
          'status': 'pending',
          'input': {
            'questions': [
              {
                'question': '登录方式？',
                'options': [
                  {'label': '邮箱'},
                  {'label': '手机'},
                ],
              },
            ],
          },
        },
      });
      await flush();
      expect(voice.spoken.single, contains('登录方式'));
      voice.speeches.last.complete(true);
      await flush();
      voice.recordings.last.complete('用邮箱');
      await flush();
      expect(api.responses.single['answers'], {'登录方式？': '用邮箱'});
      final approval = {
        'id': 'a1',
        'kind': 'approval',
        'digest': 'approval-digest',
        'status': 'pending',
        'toolName': 'Write',
        'input': {'file_path': 'login.dart'},
      };
      api.event('approval.requested', {'interaction': approval});
      await flush();
      voice.speeches.last.complete(true);
      await flush();
      expect(c.dialoguePhase, 'approval');
      expect(api.responses.length, 1);
      expect(voice.recordings.length, 1);
      await c.respond(approval, true);
      await flush();
      expect(api.responses.length, 2);
      expect(api.responses.last['allow'], true);
      expect(c.dialogueActive, true);
      await c.endVoiceConversation();
    },
  );

  test(
    'backgrounding discards a late recognition without sending it',
    () async {
      final api = ConversationApi(),
          voice = ConversationRoom()..completeOnCancel = false;
      final c = create(api, voice);
      addTearDown(c.dispose);
      await c.restore();
      await c.startVoiceConversation();
      await flush();
      await c.foreground(false);
      voice.recordings.last.complete('不能发送这个迟到的结果');
      await flush();
      expect(api.submissions, isEmpty);
      expect(c.dialogueActive, false);
    },
  );

  test('lost send response pauses and keeps the original request for reconciliation', () async {
    final api = ConversationApi()..loseSubmission = true,
        voice = ConversationRoom();
    final c = create(api, voice);
    addTearDown(c.dispose);
    await c.restore();
    await c.startVoiceConversation();
    await flush();
    voice.recordings.last.complete('请开发');
    await flush();
    expect(c.dialogueActive, false);
    expect(c.pending?['text'], '请开发');
    expect(api.submissions.length, 1);
    expect(voice.recordings.length, 1);
  });

  test('an existing draft prevents automatic voice overwriting', () async {
    final api = ConversationApi(), voice = ConversationRoom();
    final c = create(api, voice);
    addTearDown(c.dispose);
    await c.restore();
    c.setDraft('保留这个草稿');
    await c.startVoiceConversation();
    expect(voice.recordings, isEmpty);
    expect(c.draft, '保留这个草稿');
  });
  test(
    'duplicate resumed lifecycle notifications keep an active voice turn',
    () async {
      final api = ConversationApi(), voice = ConversationRoom();
      final c = create(api, voice);
      addTearDown(c.dispose);
      await c.restore();
      await c.startVoiceConversation();
      await flush();
      await c.foreground(true);
      await flush();
      expect(c.dialogueActive, true);
      expect(voice.recordings.length, 1);
      expect(voice.recordings.single.isCompleted, false);
      await c.endVoiceConversation();
    },
  );
}
