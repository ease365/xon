import 'dart:async';
import 'dart:math';

import '../../connection_diagnostics.dart';
import '../../data.dart';
import '../../speech.dart';
import 'livekit_speech.dart';

class VoiceConversationContext {
  final String? conversationId;
  final String? workspaceId, agent;
  final int selectionGeneration;
  final ServerApi? api;
  final ServerIdentity? identity;
  final String draft;
  final bool online,
      configured,
      foreground,
      disposed,
      tracing,
      hasWorkspace,
      pending,
      sending,
      recoveryBlocked,
      hasDraft;
  final Json? activeRun;
  final List<Json> messages, interactions;
  const VoiceConversationContext({
    this.conversationId,
    this.workspaceId,
    this.agent,
    this.selectionGeneration = 0,
    this.draft = '',
    required this.api,
    required this.identity,
    required this.online,
    required this.configured,
    required this.foreground,
    required this.disposed,
    required this.tracing,
    required this.hasWorkspace,
    required this.pending,
    required this.sending,
    required this.recoveryBlocked,
    required this.hasDraft,
    required this.activeRun,
    required this.messages,
    required this.interactions,
  });
}

class _VoiceStartup {
  final String? callId;
  VoiceStartupStage? stage = VoiceStartupStage.conversation;
  bool cancelled = false;
  String? errorCode;
  _VoiceStartup(this.callId);
}

class VoiceConversationController {
  final SpeechController voice;
  final VoiceConversationContext Function() readContext;
  final void Function() notify;
  final void Function(String) setVoiceDraft;
  final Future<bool> Function() sendVoiceDraft;
  final Future<bool> Function(Json, Map<String, String>) respondToQuestion;
  final Future<void> Function(bool) saveAutoRead;
  // Presentation is ephemeral and never owns the room or coding task.
  bool pageVisible = false, pageMinimized = false, showTranscript = false;
  String? pageError;
  _VoiceStartup? _startup, _failedStartup;
  bool get voiceStarting => _startup?.cancelled == false;
  VoiceStartupStage? get startupStage =>
      (voiceStarting ? _startup : _failedStartup)?.stage;
  bool get callUnavailable =>
      _failedStartup?.callId != null &&
      unavailableAssistantCallCodes.contains(_failedStartup?.errorCode);
  String? get retryCallId => callUnavailable ? null : _failedStartup?.callId;
  bool get fullScreen => pageVisible && !pageMinimized;
  void _syncInputMeter() => unawaited(
    livekit.inputMeter.setEnabled(
      fullScreen && !showTranscript && pageError == null && context.foreground,
    ),
  );
  void openPresentation() {
    pageVisible = true;
    pageMinimized = false;
    showTranscript = false;
    pageError = null;
    _failedStartup = null;
    _syncInputMeter();
    notify();
  }

  void hidePresentation() {
    pageVisible = false;
    pageError = null;
    _failedStartup = null;
    _syncInputMeter();
  }

  void minimize() {
    pageMinimized = true;
    _syncInputMeter();
    notify();
  }

  void expand() {
    pageVisible = true;
    pageMinimized = false;
    _syncInputMeter();
    notify();
  }

  void toggleTranscript() {
    showTranscript = !showTranscript;
    _syncInputMeter();
    notify();
  }

  void presentationFailed(String note) {
    if (fullScreen && context.foreground) {
      pageError = note;
      _syncInputMeter();
    } else {
      hidePresentation();
    }
  }

  bool autoRead = false;
  bool livekitAvailable = false;
  bool narrationAvailable = false;
  final LiveKitSpeech livekit;
  final _duringSend = <String>[];
  ServerIdentity? _duringSendIdentity;
  String? _duringSendConversation;
  SpeechController get speech => dialogueActive ? livekit : voice;
  bool queuedVoice = false;
  bool get queued => dialogueActive && queuedVoice && context.hasDraft;
  void userEditedDraft() {
    if (queuedVoice) {
      queuedVoice = false;
      unawaited(endVoiceConversation('补充已转为手动发送。'));
    }
  }

  void cancelQueued() {
    queuedVoice = false;
    setVoiceDraft('');
    notify();
  }

  void _supplement(String text) {
    if (!dialogueActive) return;
    if (context.sending) {
      if (_duringSend.isEmpty) {
        _duringSendIdentity = context.identity;
        _duringSendConversation = context.conversationId;
      }
      _duringSend.add(text);
      return;
    }
    if (context.pending) {
      setVoiceDraft(
        [
          context.draft.trim(),
          text.trim(),
        ].where((s) => s.isNotEmpty).join('\n'),
      );
      unawaited(endVoiceConversation('发送尚未确认，补充已保留，请先核对。'));
      return;
    }
    if (context.hasDraft && !queuedVoice) return;
    queuedVoice = true;
    setVoiceDraft(
      [context.draft.trim(), text.trim()].where((s) => s.isNotEmpty).join('\n'),
    );
    notify();
  }

  VoiceConversationContext get context => readContext();
  VoiceConversationController({
    required this.voice,
    LiveKitSpeech? livekit,
    required this.readContext,
    required this.notify,
    required this.setVoiceDraft,
    required this.sendVoiceDraft,
    required this.respondToQuestion,
    required this.saveAutoRead,
  }) : livekit = livekit ?? LiveKitSpeech() {
    voice.addListener(_voiceChanged);
    this.livekit.addListener(_voiceChanged);
    this.livekit.onUtterance = _supplement;
    this.livekit.onFailure = () {
      if (dialogueActive) {
        unawaited(
          endVoiceConversation(this.livekit.error ?? '连续语音已暂停，请检查连接后重试。'),
        );
      }
    };
  }
  Json? get speechTrace => _speechTrace;
  set taskFailure(Json? value) => _voiceFailure = value;
  bool answering(String id) => _dialogueQuestion == id;
  void contextChanged() {
    _syncInputMeter();
    if (_duringSend.isNotEmpty &&
        (_duringSendIdentity != context.identity ||
            _duringSendConversation != context.conversationId)) {
      _duringSend.clear();
    }
    if (!context.sending && _duringSend.isNotEmpty) {
      final text = _duringSend.join('\n');
      _duringSend.clear();
      if (dialogueActive) {
        _supplement(text);
      } else {
        setVoiceDraft(
          [context.draft.trim(), text].where((s) => s.isNotEmpty).join('\n'),
        );
      }
    }
    if (_dialogueChanged?.isCompleted == false) _dialogueChanged!.complete();
    if (_dialogueQuestion != null &&
        !context.interactions.any((i) => i['id'] == _dialogueQuestion)) {
      _dialogueQuestion = null;
      unawaited(livekit.stopPlayback());
    }
  }

  void dispose() {
    _startup?.cancelled = true;
    dialogueActive = false;
    _dialogueGeneration++;
    if (_dialogueChanged?.isCompleted == false) _dialogueChanged!.complete();
    livekit.removeListener(_voiceChanged);
    livekit.dispose();
    voice.removeListener(_voiceChanged);
    voice.dispose();
  }

  Json? _speechTrace;
  String _lastSpeechState = '';
  String _progressNote = '';
  Json? _voiceFailure;
  bool dialogueActive = false;
  String dialoguePhase = '', dialogueNote = '';
  final dialogueAnswers = <String, String>{};
  final _spokenMessages = <String>{}, _announcedApprovals = <String>{};
  int _dialogueGeneration = 0;
  Future<void>? _voiceLoop;
  Completer<void>? _dialogueChanged;
  String? _dialogueQuestion, _dialogueAnswersInteraction;
  Map<String, String> spokenAnswersFor(Json interaction) =>
      interaction['id'] == _dialogueAnswersInteraction
      ? Map.of(dialogueAnswers)
      : {};
  bool assistantAvailable = false;
  bool get canStartDialogue => _startup == null && _canActivateDialogue;

  bool get _canActivateDialogue =>
      !dialogueActive &&
      context.online &&
      context.configured &&
      context.identity != null &&
      context.identity?.usingRelay != true &&
      context.hasWorkspace &&
      !context.pending &&
      !context.recoveryBlocked &&
      !context.sending &&
      _voiceLoop == null &&
      (!context.hasDraft || assistantAvailable);
  void _speechEvent(String phase, [String? errorCode]) {
    final trace = _speechTrace;
    if (!context.tracing ||
        trace == null ||
        context.api == null ||
        !context.online ||
        context.disposed) {
      return;
    }
    trace['step'] = (trace['step'] as int) + 1;
    final body = <String, dynamic>{
      'phase': phase,
      'purpose': trace['purpose'],
      'speechId': trace['speechId'],
      'step': trace['step'],
      'clientTime': DateTime.now().toUtc().toIso8601String(),
    };
    if (errorCode != null) body['errorCode'] = errorCode;
    unawaited(
      context.api!
          .request('POST', '/v1/runs/${trace['runId']}/speech-events', body)
          .then<void>((_) {}, onError: (Object _) {}),
    );
  }

  void _voiceChanged() {
    if (_dialogueChanged?.isCompleted == false) _dialogueChanged!.complete();
    if (dialogueActive) {
      if (dialogueNote == _progressNote || livekit.progressText.isNotEmpty) {
        dialogueNote = livekit.progressText;
      }
      _progressNote = livekit.progressText;
    }
    if (_lastSpeechState != speech.state) {
      _lastSpeechState = speech.state;
      if (speech.state == 'synthesizing') _speechEvent('synthesizing');
      if (speech.state == 'playing') _speechEvent('playing');
    }
    notify();
  }

  Future<bool> _speakTracked(String text, String? runId, String purpose) async {
    final trace = runId == null
        ? null
        : <String, dynamic>{
            'runId': runId,
            'purpose': purpose,
            'speechId':
                '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}',
            'step': 0,
          };
    _speechTrace = trace;
    _speechEvent('requested');
    try {
      if (dialogueActive) {
        livekit.runId = runId;
        livekit.purpose = purpose;
      }
      final done = await speech.speakAndWait(context.identity!, text);
      if (identical(_speechTrace, trace)) {
        _speechEvent(
          done
              ? 'completed'
              : speech.error == null
              ? 'cancelled'
              : 'failed',
          speech.errorCode,
        );
      }
      return done;
    } finally {
      if (identical(_speechTrace, trace)) _speechTrace = null;
    }
  }

  bool _dialogueValid(int generation) =>
      dialogueActive &&
      !context.disposed &&
      context.foreground &&
      context.online &&
      generation == _dialogueGeneration;

  Future<void> _waitForDialogueChange() {
    _dialogueChanged = Completer<void>();
    return _dialogueChanged!.future;
  }

  void _dialogueState(String phase) {
    dialoguePhase = phase;
    notify();
  }

  bool _livekitStarted = false;
  Future<void> connectVoice({
    String? callId,
    required Future<void> Function() ensureConversation,
    required Future<void> Function(String) refreshConversation,
    required void Function(String) onUnavailable,
    required ConnectionDiagnostics diagnostics,
  }) async {
    if (!canStartDialogue) return;
    final watch = Stopwatch()..start();
    final initial = context;
    final attempt = _VoiceStartup(callId);
    _startup = attempt;
    dialogueNote = '';
    openPresentation();

    final phases = <String, int>{};
    var previous = 0;
    void mark(String stage) {
      final elapsed = watch.elapsedMilliseconds;
      phases[stage] = elapsed - previous;
      previous = elapsed;
    }

    String? target;
    int? selection;
    bool current() {
      final now = context;
      return !attempt.cancelled &&
          !now.disposed &&
          now.online &&
          now.foreground &&
          now.identity == initial.identity &&
          now.api == initial.api &&
          now.workspaceId == initial.workspaceId &&
          now.agent == initial.agent &&
          (target == null || now.conversationId == target) &&
          (selection == null || now.selectionGeneration == selection);
    }

    var ready = false;
    try {
      await voice.cancel();
      mark('cancel_dictation');
      if (!current()) return;
      if (!livekitAvailable) {
        attempt.stage = null;
        final failure = ApiFailure('livekit_unavailable');
        onUnavailable(failure.toString());
        throw failure;
      }
      if (callId == null) await ensureConversation();
      mark('ensure_conversation');
      if (!current()) return;
      final conversation = target = context.conversationId;
      if (conversation == null) throw ApiFailure('connection_changed');
      await refreshConversation(conversation);
      mark('conversation_snapshot');
      if (!current()) return;
      selection = context.selectionGeneration;
      attempt.stage = VoiceStartupStage.room;
      notify();
      await prepareLiveKit(
        conversation,
        callId: callId,
        current: current,
        onStartupTiming: (stage, elapsed) => phases[stage] = elapsed,
        onStartupStage: (stage) {
          if (!current()) return;
          attempt.stage = stage;
          notify();
        },
      );
      if (!current()) return;
      await startVoiceConversation();
      ready = dialogueActive;
    } catch (failure) {
      if (!current()) return;
      if (failure is ApiFailure) attempt.errorCode = failure.code;
      await endVoiceConversation(
        failure is ApiFailure ? failure.toString() : '连续语音连接失败，请检查连接后重试。',
      );
    } finally {
      final relatedId = diagnostics.record(
        'voice_startup',
        stage: ready
            ? 'ready'
            : identical(_failedStartup, attempt)
            ? 'failed'
            : 'cancelled',
        elapsedMs: watch.elapsedMilliseconds,
      );
      for (final phase in phases.entries) {
        diagnostics.record(
          'voice_startup_stage',
          relatedId: relatedId,
          stage: phase.key,
          elapsedMs: phase.value,
        );
      }
      _startup = null;
      if (!ready && pageError == null) hidePresentation();
      notify();
    }
  }

  Future<void> prepareLiveKit(
    String conversationId, {
    String? callId,
    bool Function()? current,
    void Function(String, int)? onStartupTiming,
    void Function(VoiceStartupStage)? onStartupStage,
  }) async {
    if (!livekitAvailable) throw ApiFailure('livekit_unavailable');
    final api = context.api!, identity = context.identity!;
    String? sessionId;
    if (assistantAvailable) {
      final watch = Stopwatch()..start();
      final response = await api.request('POST', '/v1/assistant/sessions', {
        'conversationId': conversationId,
      });
      if (current?.call() == false ||
          context.identity != identity ||
          !context.foreground ||
          context.conversationId != conversationId ||
          !pageVisible) {
        throw ApiFailure('connection_changed');
      }
      sessionId = (response['session'] as Map)['id'] as String;
      onStartupTiming?.call('assistant_session', watch.elapsedMilliseconds);
    }
    if (current?.call() == false) return;
    livekit.requestedNarration = narrationAvailable && sessionId == null;
    livekit.onStartupTiming = onStartupTiming;
    livekit.onStartupStage = onStartupStage;
    try {
      if (sessionId == null) {
        await livekit.start(api, identity, conversationId);
      } else {
        await livekit.startAssistant(
          api,
          identity,
          conversationId,
          sessionId,
          callId: callId,
        );
      }
    } finally {
      livekit.onStartupTiming = null;
      livekit.onStartupStage = null;
    }
    if (current?.call() == false) {
      await livekit.close();
      return;
    }
    _livekitStarted = true;
  }

  Future<void> startVoiceConversation() async {
    if (!_canActivateDialogue || !context.foreground || context.disposed) {
      return;
    }
    final generation = ++_dialogueGeneration;
    dialogueActive = true;
    dialogueNote = '';
    queuedVoice = false;
    _voiceFailure = null;
    dialogueAnswers.clear();
    _spokenMessages
      ..clear()
      ..addAll(
        context.messages
            .where((m) => m['runId'] != context.activeRun?['id'])
            .map((m) => m['id'] as String),
      );
    _announcedApprovals.clear();
    _dialogueState('connecting');
    if (!_livekitStarted) {
      await endVoiceConversation('LiveKit 未连接，请重试。');
      return;
    }
    if (!_dialogueValid(generation)) return;
    if (livekit.assistantMode) {
      _dialogueState('listening');
      return;
    }
    final task = _runVoiceConversation(generation);
    _voiceLoop = task;
    unawaited(
      task.whenComplete(() {
        _voiceLoop = null;
        if (generation == _dialogueGeneration) dialogueActive = false;
        notify();
      }),
    );
  }

  Future<void> endVoiceConversation([
    String note = '',
    bool preservePage = true,
  ]) async {
    final attempt = _startup;
    attempt?.cancelled = true;
    dialogueActive = false;
    _dialogueGeneration++;
    _dialogueQuestion = null;
    dialoguePhase = '';
    final handoff = livekit.assistantMode && _livekitStarted && note.isEmpty
        ? livekit.assistantUnconfirmed
              ? '最后一句尚未确认收下，请查看助手记录。'
              : livekit.assistantHandoff
        : '';
    dialogueNote = note.isEmpty ? handoff : note;
    if (preservePage && note.isNotEmpty) {
      _failedStartup = attempt;
      presentationFailed(note);
    } else {
      hidePresentation();
    }
    notify();
    _livekitStarted = false;
    await livekit.close();
    queuedVoice = false;
  }

  Future<void> _runVoiceConversation(int generation) async {
    try {
      while (_dialogueValid(generation)) {
        if (_voiceFailure != null) {
          final failure = _voiceFailure!;
          _voiceFailure = null;
          _dialogueState('replying');
          await _speakTracked(
            failure['text'] as String,
            failure['runId'] as String?,
            'status',
          );
          if (_dialogueValid(generation)) {
            await endVoiceConversation(failure['text'] as String);
          }
          return;
        }
        if (context.pending) {
          await endVoiceConversation('发送状态待确认，请先核对或重试这条消息。');
          return;
        }
        if (context.sending) {
          _dialogueState('waiting');
          await _waitForDialogueChange();
          continue;
        }
        final approval = context.interactions
            .where((i) => i['kind'] == 'approval')
            .firstOrNull;
        if (approval != null) {
          _dialogueState('approval');
          if (_announcedApprovals.add(approval['id'] as String)) {
            await _speakTracked(
              '需要你确认操作，请查看屏幕选择允许本次、记住授权或拒绝。',
              approval['runId'] as String? ??
                  context.activeRun?['id'] as String?,
              'approval',
            );
            if (!_dialogueValid(generation)) return;
            if (speech.error != null) {
              await endVoiceConversation('播报失败，语音对话已暂停。');
              return;
            }
            continue;
          }
          await _waitForDialogueChange();
          continue;
        }
        final question = context.interactions
            .where((i) => i['kind'] == 'question')
            .firstOrNull;
        if (question != null) {
          await _answerVoiceQuestion(generation, question);
          continue;
        }
        if (context.activeRun != null) {
          _dialogueState('waiting');
          await _waitForDialogueChange();
          continue;
        }
        if (queuedVoice && context.hasDraft) {
          queuedVoice = false;
          _spokenMessages.addAll(
            context.messages
                .where((m) => m['role'] == 'assistant')
                .map((m) => m['id'] as String),
          );
          _dialogueState('waiting');
          if (!await sendVoiceDraft()) {
            await endVoiceConversation('补充未确认发送，已保留文字。');
            return;
          }
          continue;
        }
        final unread = context.messages
            .where(
              (m) =>
                  m['role'] == 'assistant' &&
                  !livekit.managedRuns.contains(m['runId']) &&
                  !_spokenMessages.contains(m['id']),
            )
            .toList();
        if (livekit.narrationBusy) {
          _dialogueState('replying');
          await _waitForDialogueChange();
          continue;
        }
        if (unread.isNotEmpty) {
          for (final message in unread) {
            _spokenMessages.add(message['id'] as String);
            _dialogueState('replying');
            await _speakTracked(
              message['text'] as String? ?? '',
              message['runId'] as String?,
              'reply',
            );
            if (!_dialogueValid(generation)) return;
            if (speech.error != null) {
              await endVoiceConversation('播报失败，语音对话已暂停，可以在屏幕查看回复。');
              return;
            }
          }
          continue;
        }
        _dialogueState('listening');
        final text = await speech.dictate(context.identity!, autoFinish: true);
        if (!_dialogueValid(generation)) return;
        if (text == null || text.trim().isEmpty) {
          await endVoiceConversation('语音对话已暂停，点击可继续。');
          return;
        }
        _dialogueState('waiting');
        setVoiceDraft(text);
        final sent = await sendVoiceDraft();
        if (!_dialogueValid(generation)) return;
        if (!sent) {
          await endVoiceConversation('消息未确认发送，已保留文字，请先检查。');
          return;
        }
      }
    } catch (_) {
      if (_dialogueValid(generation)) {
        await endVoiceConversation('语音对话已暂停，请检查连接后重试。');
      }
    }
  }

  Future<void> _answerVoiceQuestion(int generation, Json interaction) async {
    final id = interaction['id'] as String;
    bool valid() =>
        _dialogueValid(generation) &&
        context.interactions.any((i) => i['id'] == id);
    _dialogueQuestion = id;
    _dialogueAnswersInteraction = id;
    dialogueAnswers.clear();
    final questions = (interaction['input'] as Json)['questions'] as List;
    final answers = <String, String>{};
    for (final raw in questions) {
      final question = raw as Map;
      final text = question['question'] as String;
      final options = (question['options'] as List? ?? [])
          .map((o) => (o as Map)['label'])
          .join('、');
      _dialogueState('question');
      await _speakTracked(
        '$text${options.isEmpty ? '' : '。选项有：$options。也可以直接说出你的想法。'}',
        interaction['runId'] as String? ?? context.activeRun?['id'] as String?,
        'question',
      );
      if (!valid()) return;
      if (speech.error != null) {
        await endVoiceConversation('问题播报失败，请查看屏幕回答。');
        return;
      }
      _dialogueState('listening');
      final answer = await speech.dictate(context.identity!, autoFinish: true);
      if (!valid()) return;
      if (answer == null || answer.trim().isEmpty) {
        await endVoiceConversation('语音回答已暂停，可以重新进入或在屏幕回答。');
        return;
      }
      answers[text] = answer;
      dialogueAnswers[text] = answer;
      notify();
    }
    if (!valid()) return;
    _dialogueQuestion = null;
    _dialogueState('waiting');
    if (!await respondToQuestion(interaction, answers) &&
        _dialogueValid(generation)) {
      await endVoiceConversation('回答未确认，请检查连接后重试。');
    }
  }

  void setAutoRead(bool value) {
    autoRead = value;
    unawaited(saveAutoRead(value));
    if (!value && !dialogueActive) unawaited(voice.cancel());
    notify();
  }

  void readAutomatically(String text, [String? runId]) {
    if (!dialogueActive &&
        autoRead &&
        context.configured &&
        context.online &&
        context.foreground &&
        !voice.busy &&
        context.identity != null) {
      unawaited(_speakTracked(text, runId, 'reply'));
    }
  }

  Future<void> readMessage(Json message) async {
    if (!context.online ||
        context.identity == null ||
        voice.busy ||
        dialogueActive) {
      return;
    }
    await _speakTracked(
      message['text'] as String? ?? '',
      message['runId'] as String?,
      'manual',
    );
  }
}
