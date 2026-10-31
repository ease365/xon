import 'dart:async';
import 'dart:typed_data';

import 'package:xon/speech.dart';

// The first utterance is a known PCM fixture, to verify real ASR -> Claude ->
// TTS deterministically. The next turn opens the real Android microphone.
class FixtureThenMicrophone implements SpeechAudio {
  final native = NativeSpeechAudio();
  final Uint8List fixture;
  int recordings = 0, nativeBytes = 0, completions = 0;
  StreamController<Uint8List>? input;
  StreamSubscription<Uint8List>? microphone;
  Timer? feeder;
  FixtureThenMicrophone(this.fixture);
  @override
  Future<bool> permission() => native.permission();
  @override
  Future<Stream<Uint8List>> record() async {
    recordings++;
    final stream = StreamController<Uint8List>();
    input = stream;
    if (recordings == 1) {
      final pcm = Uint8List(fixture.length + 96000)..setAll(0, fixture);
      var offset = 0;
      feeder = Timer.periodic(const Duration(milliseconds: 200), (_) {
        if (offset >= pcm.length) {
          feeder?.cancel();
          unawaited(stream.close());
          return;
        }
        final end = (offset + 6400).clamp(0, pcm.length);
        stream.add(Uint8List.sublistView(pcm, offset, end));
        offset = end;
      });
    } else {
      microphone = (await native.record()).listen(
        (bytes) {
          nativeBytes += bytes.length;
          stream.add(bytes);
        },
        onError: stream.addError,
        onDone: () => unawaited(stream.close()),
      );
    }
    return stream.stream;
  }

  @override
  Future<void> stopRecording() async {
    feeder?.cancel();
    if (recordings > 1) {
      await native.stopRecording();
    } else {
      await input?.close();
    }
  }

  @override
  Future<void> cancelRecording() async {
    feeder?.cancel();
    await microphone?.cancel();
    microphone = null;
    await native.cancelRecording();
    final previous = input;
    input = null;
    if (previous != null && !previous.isClosed) unawaited(previous.close());
  }

  @override
  Future<void> play(Uint8List bytes) => native.play(bytes);
  @override
  Future<void> stopPlaying() => native.stopPlaying();
  @override
  Stream<void> get playbackDone => native.playbackDone.map((_) {
    completions++;
  });
  @override
  Future<void> dispose() async {
    await cancelRecording();
    await native.dispose();
  }
}

Future<void> waitFor(bool Function() ready, {int seconds = 120}) async {
  final deadline = DateTime.now().add(Duration(seconds: seconds));
  while (!ready()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Voice integration timed out');
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}
