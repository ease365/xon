import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:logging/logging.dart' show hierarchicalLoggingEnabled;

import '../../data.dart';
import '../../speech.dart';
import 'livekit_transport.dart';
import 'livekit_input_levels.dart';
import 'voice_input_meter.dart';

String voiceRandomId() => List.generate(
  16,
  (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
).join();

// Assistant turns are accepted on the host. Legacy voice still sends from the phone.
enum VoiceStartupStage { conversation, room, audio, microphone }

const unavailableAssistantCallCodes = {
  'assistant_call_handled',
  'assistant_call_changed',
  'assistant_call_not_found',
};

class LiveKitSpeech extends SpeechController {
  final inputMeter = VoiceInputMeter();
  // Null preserves reported-playback fallback before SDK speaker telemetry.
  bool? remoteSpeaking;
  lk.Room? _room;
  lk.EventsListener<lk.RoomEvent>? _listener;
  ServerApi? _api;
  String? _sessionId, _speechId;
  Completer<String?>? _utterance;
  Completer<bool>? _spoken;
  final _seen = <String>{};
  bool _open = false, _gone = false;
  bool xonNarrationAvailable = false, narrationBusy = false;
  bool requestedNarration = false;
  bool assistantMode = false;
  final assistantTurns = <Json>[];
  String assistantHandoff = '';
  bool assistantUnconfirmed = false;
  String? _narrationRunId;
  String progressText = '';
  final managedRuns = <String>{}, _narrationDone = <String>{};
  String? get voiceSessionId =>
      xonNarrationAvailable && _open ? _sessionId : null;
  void expectNarration(String id) {
    if (!xonNarrationAvailable) return;
    managedRuns.add(id);
    if (_narrationDone.contains(id)) return;
    _narrationRunId = id;
    narrationBusy = true;
    _noInput?.cancel();
  }

  void _notify() {
    if (!_gone) notifyListeners();
  }

  int _epoch = 0;
  Future<void>? _closing;
  Timer? _noInput;
  void Function(String)? onUtterance;
  void Function()? onFailure;
  String? runId;
  String purpose = 'reply';
  void Function(String, int)? onStartupTiming;
  void Function(VoiceStartupStage)? onStartupStage;
  String connectionStage = 'idle';
  String connectionFailureKind = '';
  Future<void> start(
    ServerApi api,
    ServerIdentity identity,
    String conversationId,
  ) => _start(api, identity, conversationId);

  Future<void> startAssistant(
    ServerApi api,
    ServerIdentity identity,
    String conversationId,
    String sessionId, {
    String? callId,
  }) => _start(
    api,
    identity,
    conversationId,
    assistantSessionId: sessionId,
    callId: callId,
  );

  Future<void> _start(
    ServerApi api,
    ServerIdentity identity,
    String conversationId, {
    String? assistantSessionId,
    String? callId,
  }) async {
    if (identity.usingRelay) throw ApiFailure('relay_voice_unavailable');
    final report = onStartupTiming, progress = onStartupStage;
    final watch = Stopwatch()..start();
    void mark(String stage) {
      final elapsed = watch.elapsedMilliseconds;
      watch.reset();
      report?.call(stage, elapsed);
    }

    hierarchicalLoggingEnabled = true;
    lk.disableLogging();
    final closing = close();
    final closingEpoch = _epoch;
    await closing;
    if (_gone || closingEpoch != _epoch) return;
    mark('close_previous_audio');
    final epoch = ++_epoch;
    assistantMode = assistantSessionId != null;
    assistantTurns.clear();
    assistantHandoff = '';
    assistantUnconfirmed = false;
    _api = api;
    final id = _sessionId = voiceRandomId();
    _open = true;
    state = 'connecting';
    error = null;
    errorCode = null;
    _seen.clear();
    _notify();
    try {
      connectionStage = 'session';
      final session = await api.request('POST', '/v1/voice/sessions', {
        'id': id,
        'conversationId': conversationId,
        if (requestedNarration) 'xonNarration': true,
        'assistantSessionId': ?assistantSessionId,
        'callId': ?callId,
      });
      if (!_open || epoch != _epoch) {
        // Older hosts can finish creating a room after the first DELETE.
        await _deleteSession(api, id);
        return;
      }
      mark('create_session_http');
      if (session['startupMs'] case final Map timings) {
        for (final phase in const [
          'availability',
          'previous_room',
          'vad',
          'create_room',
          'agent_join',
          'agent_start',
          'total',
        ]) {
          final value = timings[phase];
          if (value is int && value >= 0 && value <= 120000) {
            report?.call('server_$phase', value);
          }
        }
      }
      xonNarrationAvailable = session['xonNarration'] == true;
      connectionStage = 'signal';
      progress?.call(VoiceStartupStage.audio);
      await withLiveKitPin(identity, () async {
        final joinWatch = Stopwatch();
        final room = pinnedLiveKitRoom(
          identity,
          onJoinMilestone: (stage) =>
              report?.call(stage, joinWatch.elapsedMilliseconds),
        );
        _room = room;
        _listener = room.createListener()
          ..on<lk.DataReceivedEvent>((event) {
            if (event.topic != 'xon.voice' || !_open || epoch != _epoch) {
              return;
            }
            try {
              receive(jsonDecode(utf8.decode(event.data)) as Json);
            } catch (_) {
              _fail();
            }
          })
          ..on<lk.RoomDisconnectedEvent>((_) {
            if (_open && epoch == _epoch) _fail();
          })
          ..on<lk.RoomReconnectingEvent>((_) {
            if (_open && epoch == _epoch) _fail();
          })
          ..on<lk.ActiveSpeakersChangedEvent>((event) {
            if (!_open || epoch != _epoch) return;
            final speaking = event.speakers.any(
              (p) => p is lk.RemoteParticipant,
            );
            if (remoteSpeaking != speaking) {
              remoteSpeaking = speaking;
              _notify();
            }
          });
        joinWatch.start();
        await room.connect(
          identity.url
              .replace(scheme: 'wss', path: session['path'] as String)
              .toString(),
          session['token'] as String,
        );
        if (!_open || epoch != _epoch) return;
        mark('join_room');
        connectionStage = 'sync';
        final sync = await control({'type': 'sync'});
        if (!_open || epoch != _epoch) return;
        mark('sync_room');
        connectionStage = 'audio';
        progress?.call(VoiceStartupStage.microphone);
        await lk.AudioManager.instance.setSpeakerOutputPreferred(true);
        if (!_open || epoch != _epoch) return;
        final microphone = await room.localParticipant!.setMicrophoneEnabled(
          true,
        );
        if (!_open || epoch != _epoch) return;
        final track = microphone?.track;
        if (track is! lk.LocalAudioTrack) {
          throw ApiFailure('livekit_audio_failed');
        }
        mark('enable_microphone');
        unawaited(inputMeter.attach(LiveKitInputLevels(track)));
        if (!assistantMode) {
          for (final event in sync['pending'] as List? ?? []) {
            receive(Map<String, dynamic>.from(event as Map));
          }
        }
      });
      if (_open && epoch == _epoch) {
        if (error != null) throw ApiFailure('livekit_unavailable');
        if (state == 'connecting') state = 'recording';
        _notify();
      }
    } catch (failure) {
      mark(
        failure is lk.MediaConnectException
            ? 'failed_media'
            : 'failed_$connectionStage',
      );
      if (_gone || epoch != _epoch) return;
      connectionFailureKind = failure.runtimeType.toString();
      if (failure is lk.ConnectException) {
        connectionFailureKind =
            '${failure.runtimeType}:${failure.reason.name}:${failure.statusCode}';
      }
      _fail();
      await close();
      if (failure is ApiFailure &&
          unavailableAssistantCallCodes.contains(failure.code)) {
        rethrow;
      }
      throw ApiFailure(
        failure is lk.MediaConnectException
            ? 'livekit_media_failed'
            : 'livekit_${connectionStage}_failed',
      );
    }
  }

  Future<Json> control(Json value) async {
    if (!_open || _api == null || _sessionId == null) {
      throw ApiFailure('livekit_unavailable');
    }
    return _api!.request(
      'POST',
      '/v1/voice/sessions/$_sessionId/control',
      value,
    );
  }

  void receive(Json event) {
    if (!_open) return;
    switch (event['type']) {
      case 'narration.start':
        final id = event['runId'] as String;
        if (_narrationDone.contains(id)) return;
        expectNarration(id);
        state = 'synthesizing';
        _notify();
      case 'narration.playing':
        if (event['runId'] == _narrationRunId && narrationBusy) {
          progressText = '';
          state = 'playing';
          _notify();
        }
      case 'narration.progress':
        if (event['runId'] == _narrationRunId && narrationBusy) {
          progressText = event['text'] as String? ?? '';
          _notify();
        }
      case 'narration.done':
        final id = event['runId'] as String;
        managedRuns.add(id);
        _narrationDone.add(id);
        if (event['runId'] == _narrationRunId) {
          narrationBusy = false;
          progressText = '';
          state = 'recording';
          if (event['status'] == 'failed') {
            errorCode = 'narration_failed';
            error = 'Xon 讲解暂时不可用，请查看执行原文。';
            _notify();
            onFailure?.call();
          } else {
            _notify();
          }
        }
      case 'speech.empty':
        final waiter = _utterance;
        if (waiter != null) _armNoInput(waiter);
        if (transcript.isNotEmpty) {
          transcript = '';
          _notify();
        }
      case 'speech.start':
        _noInput?.cancel();
        if (assistantMode) assistantUnconfirmed = true;
      case 'partial':
        _noInput?.cancel();
        transcript = event['text'] as String? ?? '';
        _notify();
      case 'assistant.received':
        assistantUnconfirmed = false;
        transcript = '';
        assistantHandoff = '听到了，我想想。';
        assistantTurns.add({'id': event['turnId'], 'user': event['text']});
        state = 'synthesizing';
        _notify();
      case 'assistant.turn':
        assistantHandoff = event['taskId'] != null
            ? '好，我记下了，挂断后也会继续做。'
            : event['status'] == 'failed'
            ? '这句没处理好，稍后到助手记录里看看。'
            : '好，说完了。';
        _notify();
      case 'assistant.reply':
        _speechId = event['speechId'] as String;
        assistantTurns.add({'id': _speechId, 'reply': event['text']});
        state = 'synthesizing';
        _notify();
      case 'final':
        _noInput?.cancel();
        final id = event['turnId'] as String,
            text = (event['text'] as String).trim();
        if (_seen.add(id) && text.isNotEmpty) {
          if (_seen.length > 512) {
            _fail();
            return;
          }
          transcript = '';
          final waiter = _utterance;
          _utterance = null;
          if (waiter != null && !waiter.isCompleted) {
            waiter.complete(text);
          } else {
            onUtterance?.call(text);
          }
        }
        unawaited(
          control({'type': 'ack', 'turnId': id}).catchError((_) {
            _fail();
            return <String, dynamic>{};
          }),
        );
      case 'playing':
        if (event['speechId'] == _speechId) {
          state = 'playing';
          _notify();
        }
      case 'speech.done':
        if (event['speechId'] == _speechId) {
          if (_spoken?.isCompleted == false) {
            _spoken!.complete(event['completed'] == true);
          }
          state = 'recording';
          _notify();
        }
      case 'error':
        _fail();
    }
  }

  void _fail() {
    if (!_open) return;
    unawaited(inputMeter.attach(null));
    errorCode = 'livekit_unavailable';
    error = '连续语音已暂停，请检查连接后重试。';
    if (_utterance?.isCompleted == false) _utterance!.complete(null);
    if (_spoken?.isCompleted == false) _spoken!.complete(false);
    _notify();
    onFailure?.call();
  }

  @override
  Future<String?> dictate(ServerIdentity identity, {bool autoFinish = true}) {
    if (!_open) return Future.value(null);
    _utterance ??= Completer<String?>();
    state = 'recording';
    _notify();
    final waiter = _utterance!;
    _noInput?.cancel();
    _armNoInput(waiter);
    return waiter.future;
  }

  void _armNoInput(Completer<String?> waiter) {
    _noInput?.cancel();
    _noInput = Timer(const Duration(seconds: 12), () {
      if (identical(_utterance, waiter) && !waiter.isCompleted) {
        _utterance = null;
        waiter.complete(null);
      }
    });
  }

  @override
  Future<bool> speakAndWait(ServerIdentity identity, String text) async {
    final spoken = speechText(text);
    if (spoken.isEmpty) return true;
    await stopPlayback();
    final done = Completer<bool>();
    _spoken = done;
    _speechId = voiceRandomId();
    state = 'synthesizing';
    _notify();
    try {
      await control({
        'type': 'speak',
        'speechId': _speechId,
        'text': spoken,
        'purpose': purpose,
        if (runId != null) 'runId': runId,
      });
      return await done.future.timeout(const Duration(minutes: 8));
    } catch (_) {
      _fail();
      return false;
    }
  }

  @override
  Future<void> finishRecording() async {
    if (_open) await control({'type': 'finish'});
  }

  @override
  Future<void> cancel() async {
    await _stop('skip');
  }

  Future<void> stopPlayback() => _stop('stop');

  Future<void> _stop(String controlType) async {
    final previousSpeechId = _speechId;
    _noInput?.cancel();
    if (_utterance?.isCompleted == false) _utterance!.complete(null);
    _utterance = null;
    if (_spoken?.isCompleted == false) _spoken!.complete(false);
    _spoken = null;
    _speechId = null;
    if (_open) {
      try {
        await control({
          'type': controlType,
          if (controlType == 'stop' && previousSpeechId != null)
            'speechId': previousSpeechId,
        });
      } catch (_) {}
    }
    state = _open ? 'recording' : 'idle';
    _notify();
  }

  Future<void> close() {
    _epoch++;
    return _closing ??= _close().whenComplete(() => _closing = null);
  }

  Future<void> _close() async {
    unawaited(inputMeter.attach(null));
    remoteSpeaking = null;
    _noInput?.cancel();
    final api = _api, id = _sessionId;
    final listener = _listener, room = _room;
    _listener = null;
    _room = null;
    _open = false;
    xonNarrationAvailable = false;
    narrationBusy = false;
    _narrationRunId = null;
    progressText = '';
    managedRuns.clear();
    _narrationDone.clear();
    _sessionId = null;
    if (_utterance?.isCompleted == false) _utterance!.complete(null);
    if (_spoken?.isCompleted == false) _spoken!.complete(false);
    _utterance = null;
    _spoken = null;
    try {
      await listener?.dispose();
    } catch (_) {}
    try {
      await room?.disconnect();
    } catch (_) {}
    try {
      await room?.dispose();
    } catch (_) {}
    if (api != null && id != null) await _deleteSession(api, id);
    state = 'idle';
  }

  Future<void> _deleteSession(ServerApi api, String id) async {
    try {
      await api.request('DELETE', '/v1/voice/sessions/$id');
    } catch (_) {}
  }

  @override
  void dispose() {
    _gone = true;
    inputMeter.dispose();
    onFailure = null;
    onUtterance = null;
    unawaited(close());
    super.dispose();
  }
}
