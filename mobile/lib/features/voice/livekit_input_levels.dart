import 'dart:async';

import 'package:livekit_client/livekit_client.dart' as lk;

import 'voice_input_meter.dart';

class LiveKitInputLevels implements VoiceLevelSource {
  final lk.LocalAudioTrack track;
  LiveKitInputLevels(this.track);
  lk.AudioVisualizer? _visualizer;
  lk.EventsListener<lk.AudioVisualizerEvent>? _listener;

  @override
  Future<void> start(
    void Function(List<double>) onLevels,
    void Function() onError,
  ) {
    final started = Completer<void>();
    // SDK's native EventChannel listener has no error handler. Keep display
    // errors inside this zone, rather than allowing them to fail the app.
    runZonedGuarded(
      () async {
        try {
          final visualizer = lk.createVisualizer(
            track,
            options: const lk.AudioVisualizerOptions(smoothTransition: false),
          );
          _visualizer = visualizer;
          _listener = visualizer.createListener()
            ..on<lk.AudioVisualizerEvent>((event) {
              onLevels(
                event.event.map((v) => v is num ? v.toDouble() : 0.0).toList(),
              );
            });
          await visualizer.start();
          if (!started.isCompleted) started.complete();
        } catch (_) {
          onError();
          if (!started.isCompleted) started.complete();
        }
      },
      (_, _) {
        onError();
        if (!started.isCompleted) started.complete();
      },
    );
    return started.future;
  }

  @override
  Future<void> stop() async {
    final listener = _listener, visualizer = _visualizer;
    _listener = null;
    _visualizer = null;
    await listener?.dispose();
    try {
      await visualizer?.stop();
    } finally {
      await visualizer?.dispose();
    }
  }
}
