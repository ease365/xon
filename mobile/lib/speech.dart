import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:record/record.dart';

import 'data.dart';

abstract class RecognitionChannel {
  Stream<Json> get events;
  void write(Uint8List bytes);
  void finish();
  Future<void> close();
}

abstract class SpeechTransport {
  Future<RecognitionChannel> recognize(ServerIdentity identity);
  Future<Uint8List> synthesize(ServerIdentity identity, String text);
  void cancelSynthesis();
}

class PinnedSpeechTransport implements SpeechTransport {
  final PinnedServerApi Function(ServerIdentity) makeApi;
  PinnedServerApi? _synthesis;

  PinnedSpeechTransport({this.makeApi = PinnedServerApi.new});
  @override
  Future<RecognitionChannel> recognize(ServerIdentity identity) async {
    final api = makeApi(identity);
    try {
      return _SocketRecognition(
        await api.connectSocket('/v1/speech/recognize'),
        api,
      );
    } catch (_) {
      api.close();
      rethrow;
    }
  }

  @override
  Future<Uint8List> synthesize(ServerIdentity identity, String text) async {
    final api = makeApi(identity);
    _synthesis = api;
    try {
      final value = await api.request('POST', '/v1/speech/synthesize', {
        'text': text,
      });
      return base64Decode(value['audio'] as String);
    } finally {
      if (identical(_synthesis, api)) _synthesis = null;
      api.close();
    }
  }

  @override
  void cancelSynthesis() {
    _synthesis?.close();
    _synthesis = null;
  }
}

class _SocketRecognition implements RecognitionChannel {
  final WebSocket socket;
  final PinnedServerApi api;
  _SocketRecognition(this.socket, this.api);
  @override
  Stream<Json> get events =>
      socket.map((event) => jsonDecode(event as String) as Json);
  @override
  void write(Uint8List bytes) {
    for (var offset = 0; offset < bytes.length; offset += 6400) {
      socket.add(
        Uint8List.sublistView(
          bytes,
          offset,
          (offset + 6400).clamp(0, bytes.length),
        ),
      );
    }
  }

  @override
  void finish() => socket.add(jsonEncode({'type': 'finish'}));
  @override
  Future<void> close() async {
    api.close();
    await socket.close();
  }
}

abstract class SpeechAudio {
  Future<bool> permission();
  Future<Stream<Uint8List>> record();
  Future<void> stopRecording();
  Future<void> cancelRecording();
  Future<void> play(Uint8List bytes);
  Future<void> stopPlaying();
  Stream<void> get playbackDone;
  Future<void> dispose();
}

class NativeSpeechAudio implements SpeechAudio {
  final recorder = AudioRecorder();
  final player = AudioPlayer();
  @override
  Future<bool> permission() => recorder.hasPermission();
  @override
  Future<Stream<Uint8List>> record() => recorder.startStream(
    const RecordConfig(
      encoder: AudioEncoder.pcm16bits,
      sampleRate: 16000,
      numChannels: 1,
      streamBufferSize: 6400,
      echoCancel: true,
      noiseSuppress: true,
    ),
  );
  @override
  Future<void> stopRecording() async {
    await recorder.stop();
  }

  @override
  Future<void> cancelRecording() => recorder.cancel();
  @override
  Future<void> play(Uint8List bytes) =>
      player.play(BytesSource(bytes, mimeType: 'audio/mpeg'));
  @override
  Future<void> stopPlaying() => player.stop();
  @override
  Stream<void> get playbackDone => player.onPlayerComplete;
  @override
  Future<void> dispose() async {
    await recorder.dispose();
    await player.dispose();
  }
}

// Raw audio stays in memory and is never written to the chat cache.
class SpeechController extends ChangeNotifier {
  final SpeechTransport transport;
  final SpeechAudio Function() audioFactory;
  SpeechAudio? _audio;
  SpeechAudio get audio => _audio ??= audioFactory();
  SpeechController({
    SpeechTransport? transport,
    SpeechAudio Function()? audioFactory,
  }) : transport = transport ?? PinnedSpeechTransport(),
       audioFactory = audioFactory ?? NativeSpeechAudio.new;
  String state = 'idle', transcript = '';
  String? error, errorCode;
  bool get busy => state != 'idle';
  bool get recording => state == 'recording';
  bool get playback => state == 'synthesizing' || state == 'playing';
  RecognitionChannel? _channel;
  StreamSubscription<Json>? _events;
  StreamSubscription<Uint8List>? _microphone;
  StreamSubscription<void>? _playback;
  Timer? _limit, _noInput, _silence;
  String? recordingEndReason;
  Completer<bool>? _ready;
  Completer<String?>? _result;
  Completer<void>? _microphoneDone;
  Completer<bool>? _playbackDone;
  Future<String?>? _dictation;
  bool _cancelled = false, _disposed = false;
  int _generation = 0;
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _fail(Object failure) {
    if (_cancelled || _disposed) return;
    errorCode = failure is ApiFailure ? failure.code : 'speech_client_error';
    error = failure is ApiFailure && failure.code == 'speech_no_input'
        ? '暂时没有听到你说话，点击语音对话可以继续。'
        : failure is ApiFailure
        ? failure.toString()
        : '语音连接失败，请检查网络后重试。';
    if (_ready?.isCompleted == false) _ready!.complete(false);
    if (_result?.isCompleted == false) _result!.complete(null);
    _notify();
  }

  Future<String?> dictate(ServerIdentity identity, {bool autoFinish = true}) {
    if (busy || _disposed) return Future.value(null);
    final task = _record(identity, autoFinish: autoFinish);
    _dictation = task;
    return task;
  }

  Future<String?> _record(
    ServerIdentity identity, {
    required bool autoFinish,
  }) async {
    final detector = autoFinish ? PcmTurnDetector() : null;
    final clock = Stopwatch()..start();
    var lastActivity = Duration.zero;
    _cancelled = false;
    transcript = '';
    error = null;
    errorCode = null;
    recordingEndReason = null;
    state = 'connecting';
    _ready = Completer<bool>();
    _result = Completer<String?>();
    _notify();
    try {
      if (!await audio.permission()) {
        if (!_cancelled) error = '请允许 Xon 使用麦克风，才能语音输入。';
        return null;
      }
      if (_cancelled) return null;
      _channel = await transport.recognize(identity);
      if (_cancelled) return null;
      _events = _channel!.events.listen(
        (event) {
          try {
            switch (event['type']) {
              case 'ready':
                if (!_ready!.isCompleted) _ready!.complete(true);
              case 'partial':
              case 'final':
                transcript = event['text'] as String;
                if (detector?.noteTranscript(transcript) == true) {
                  lastActivity = clock.elapsed;
                }
                _notify();
                if (event['type'] == 'final' && !_result!.isCompleted) {
                  if (transcript.trim().isEmpty) error = '没有识别到文字，请重新录音。';
                  _result!.complete(
                    transcript.trim().isEmpty ? null : transcript,
                  );
                }
              case 'error':
                _fail(ApiFailure(event['error'] as String));
            }
          } catch (failure) {
            _fail(failure);
          }
        },
        onError: (Object failure) => _fail(failure),
        onDone: () {
          if (!_result!.isCompleted) _fail(ApiFailure('speech_protocol_error'));
        },
      );
      if (!await _ready!.future.timeout(const Duration(seconds: 15)) ||
          _cancelled) {
        return null;
      }
      final stream = await audio.record();
      if (_cancelled || _result!.isCompleted) return null;
      _microphoneDone = Completer<void>();
      var recordedBytes = 0;
      _microphone = stream.listen(
        (bytes) {
          if (_cancelled) return;
          try {
            final remaining = 1920000 - recordedBytes;
            if (remaining <= 0) return;
            final accepted = bytes.length.clamp(0, remaining);
            _channel?.write(Uint8List.sublistView(bytes, 0, accepted));
            recordedBytes += accepted;
            if (recordedBytes == 1920000) unawaited(_finishRecording('limit'));
            if (detector != null && recording) {
              final end = detector.add(
                Uint8List.sublistView(bytes, 0, accepted),
              );
              if (detector.lastChunkVoiced) lastActivity = clock.elapsed;
              if (end == TurnEnd.silence) {
                unawaited(_finishRecording('silence'));
              }
              if (end == TurnEnd.noSpeech) _fail(ApiFailure('speech_no_input'));
            }
          } catch (failure) {
            _fail(failure);
          }
        },
        onError: (Object failure) => _fail(failure),
        onDone: () {
          if (_microphoneDone?.isCompleted == false) {
            _microphoneDone!.complete();
          }
        },
      );
      state = 'recording';
      if (detector != null) {
        // Some Android audio drivers stop delivering packets during silence.
        // Use elapsed time as well as PCM duration so those devices still finish.
        lastActivity = clock.elapsed;
        _silence = Timer.periodic(const Duration(milliseconds: 100), (_) {
          if (recording &&
              detector.hasSpeech &&
              clock.elapsed - lastActivity >=
                  const Duration(milliseconds: 1800)) {
            unawaited(_finishRecording('silence'));
          }
        });
        _noInput = Timer(const Duration(seconds: 12), () {
          if (recording && !detector.hasSpeech) {
            _fail(ApiFailure('speech_no_input'));
          }
        });
      }
      _notify();
      _limit = Timer(
        const Duration(seconds: 60),
        () => unawaited(_finishRecording('limit')),
      );
      return await _result!.future.timeout(const Duration(seconds: 75));
    } catch (failure) {
      _fail(failure);
      return null;
    } finally {
      _limit?.cancel();
      _noInput?.cancel();
      _silence?.cancel();
      await _microphone?.cancel();
      _microphone = null;
      await _audio?.cancelRecording();
      await _events?.cancel();
      _events = null;
      await _channel?.close();
      _channel = null;
      _dictation = null;
      state = 'idle';
      _notify();
    }
  }

  Future<void> finishRecording() => _finishRecording('manual');

  Future<void> _finishRecording(String reason) async {
    if (!recording) return;
    recordingEndReason = reason;
    state = 'recognizing';
    _limit?.cancel();
    _noInput?.cancel();
    _silence?.cancel();
    _notify();
    try {
      await audio.stopRecording();
      await _microphoneDone?.future.timeout(const Duration(seconds: 2));
      if (!_cancelled && _result?.isCompleted == false) _channel?.finish();
    } catch (failure) {
      _fail(failure);
    }
  }

  Future<void> speak(ServerIdentity identity, String text) async {
    await _speak(identity, text, wait: false);
  }

  // Continuous conversation must await the native playback completion event,
  // not just AudioPlayer.play(), which resolves as soon as playback starts.
  Future<bool> speakAndWait(ServerIdentity identity, String text) =>
      _speak(identity, text, wait: true);

  Future<bool> _speak(
    ServerIdentity identity,
    String text, {
    required bool wait,
  }) async {
    await cancel();
    if (_disposed) return false;
    final generation = ++_generation;
    final spoken = speechText(text);
    if (spoken.isEmpty) return true;
    error = null;
    errorCode = null;
    try {
      final chunks = wait ? speechChunks(spoken) : [spoken];
      for (final chunk in chunks) {
        state = 'synthesizing';
        _notify();
        final bytes = await transport.synthesize(identity, chunk);
        if (_disposed || generation != _generation) return false;
        await _playback?.cancel();
        final done = Completer<bool>();
        _playbackDone = done;
        _playback = audio.playbackDone.listen(
          (_) {
            if (!done.isCompleted) done.complete(true);
            if (generation == _generation && !wait) {
              state = 'idle';
              _notify();
            }
          },
          onError: (Object failure) {
            if (!done.isCompleted) done.complete(false);
            if (generation == _generation && !_disposed) {
              error = '语音播放失败，请稍后重试。';
              errorCode = 'speech_playback_failed';
              state = 'idle';
              _notify();
            }
          },
        );
        state = 'playing';
        _notify();
        await audio.play(bytes);
        if (generation != _generation) {
          await audio.stopPlaying();
          return false;
        }
        if (!wait) return true;
        if (!await done.future.timeout(const Duration(seconds: 90))) {
          return false;
        }
        if (_disposed || generation != _generation) return false;
      }
      state = 'idle';
      _notify();
      return true;
    } catch (failure) {
      if (generation == _generation && !_disposed) {
        error = failure is ApiFailure ? failure.toString() : '语音播报失败，请稍后重试。';
        errorCode = failure is ApiFailure
            ? failure.code
            : failure is TimeoutException
            ? 'speech_timeout'
            : 'speech_client_error';
        await _audio?.stopPlaying();
        state = 'idle';
        _notify();
      }
      return false;
    }
  }

  Future<void> cancel() async {
    ++_generation;
    _cancelled = true;
    _limit?.cancel();
    _noInput?.cancel();
    _silence?.cancel();
    if (_ready?.isCompleted == false) _ready!.complete(false);
    if (_result?.isCompleted == false) _result!.complete(null);
    transport.cancelSynthesis();
    if (_playbackDone?.isCompleted == false) _playbackDone!.complete(false);
    await _audio?.cancelRecording();
    await _dictation;
    await _playback?.cancel();
    _playback = null;
    await _audio?.stopPlaying();
    state = 'idle';
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(cancel().then((_) => _audio?.dispose()));
    super.dispose();
  }
}

String speechText(String text) {
  final plain = text
      .replaceAll(RegExp(r'```[\s\S]*?```'), '（代码请查看屏幕）')
      .replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]+\)'), (m) => m[1]!)
      .replaceAll(RegExp(r'[*#`>|]'), '')
      .trim();
  final runes = plain.runes.toList();
  return runes.length <= 1000
      ? plain
      : '${String.fromCharCodes(runes.take(980))}。后续内容请查看屏幕。';
}

// Endpoint detection consumes the actual 16 kHz signed PCM samples. A short
// impulse is insufficient to open a turn. ASR text also admits quiet speech.
enum TurnEnd { silence, noSpeech }

class PcmTurnDetector {
  int _samples = 0, _voiced = 0, _quiet = 0;
  double _noiseFloor = 0.004, _calibrationMinimum = double.infinity;
  bool lastChunkVoiced = false;
  bool heardText = false;
  String _lastText = '';
  bool get hasSpeech => heardText || _voiced >= 3200;
  bool noteTranscript(String text) {
    final meaningful = text.replaceAll(RegExp(r'[\s，。！？、；：,.!?;:]'), '');
    if (meaningful.isNotEmpty && meaningful != _lastText) {
      heardText = true;
      _quiet = 0;
      _lastText = meaningful;
      return true;
    }
    return false;
  }

  TurnEnd? add(Uint8List pcm) {
    final data = ByteData.sublistView(pcm);
    final count = pcm.length ~/ 2;
    lastChunkVoiced = false;
    // Fixed 20 ms windows prevent one click in a large driver buffer from
    // classifying the entire buffer as speech.
    for (var offset = 0; offset < count; offset += 320) {
      final samples = min(320, count - offset);
      var energy = 0.0;
      for (var i = offset; i < offset + samples; i++) {
        final value = data.getInt16(i * 2, Endian.little) / 32768;
        energy += value * value;
      }
      final rms = sqrt(energy / samples);
      if (_samples < 6400) {
        _calibrationMinimum = min(_calibrationMinimum, rms);
        _noiseFloor = _calibrationMinimum.clamp(0.002, 0.02);
      }
      final threshold = max(0.012, _noiseFloor * 2.5);
      final voiced = rms >= threshold;
      _samples += samples;
      if (voiced) {
        _voiced += samples;
        _quiet = 0;
        lastChunkVoiced = true;
      } else {
        _quiet += samples;
        _noiseFloor = (_noiseFloor * 0.98 + rms * 0.02).clamp(0.002, 0.02);
      }
      if (hasSpeech && _quiet >= 24000) return TurnEnd.silence;
      if (!hasSpeech && _samples >= 192000) return TurnEnd.noSpeech;
    }
    return null;
  }
}

List<String> speechChunks(String text) {
  final chunks = <String>[];
  var chunk = <int>[];
  for (final rune in text.runes) {
    chunk.add(rune);
    if (chunk.length >= 180 ||
        (chunk.length >= 60 && '。！？!?；;\n'.runes.contains(rune))) {
      chunks.add(String.fromCharCodes(chunk));
      chunk = [];
    }
  }
  if (chunk.isNotEmpty) chunks.add(String.fromCharCodes(chunk));
  return chunks;
}
