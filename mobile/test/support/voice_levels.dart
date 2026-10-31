import 'dart:async';

import 'package:xon/features/voice/voice_input_meter.dart';

class TestVoiceLevels implements VoiceLevelSource {
  int starts = 0, stops = 0;
  bool failStart = false;
  Completer<void>? startGate;
  void Function(List<double>)? _levels;
  void Function()? _error;
  void emit(List<double> levels) => _levels?.call(levels);
  void fail() => _error?.call();
  @override
  Future<void> start(
    void Function(List<double>) onLevels,
    void Function() onError,
  ) async {
    starts++;
    _levels = onLevels;
    _error = onError;
    await startGate?.future;
    if (failStart) throw StateError('synthetic visualizer failure');
  }

  @override
  Future<void> stop() async {
    stops++;
  }
}
