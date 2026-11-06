import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// A view of the already-open microphone, never a second recorder.
abstract class VoiceLevelSource {
  Future<void> start(
    void Function(List<double>) onLevels,
    void Function() onError,
  );
  Future<void> stop();
}

class VoiceInputFrame {
  final List<double> bands;
  final bool unavailable;
  const VoiceInputFrame(this.bands, {this.unavailable = false});
  static const quiet = VoiceInputFrame([0, 0, 0, 0, 0, 0, 0]);
}

/// Separate notifier: meter frames must not notify the chat controller.
class VoiceInputMeter extends ValueNotifier<VoiceInputFrame> {
  VoiceInputMeter() : super(VoiceInputFrame.quiet);
  // Display only. The server still decides when a voice turn starts or ends.
  static const _noiseFloor = .08;
  VoiceLevelSource? _source, _active;
  bool _enabled = false, _dead = false, _failed = false;
  int _generation = 0, _activeGeneration = -1, _age = 0;
  Future<void> _serial = Future.value();
  Timer? _timer;
  List<double> _target = List.filled(7, 0), _display = List.filled(7, 0);
  bool get enabled => _enabled;

  Future<void> attach(VoiceLevelSource? source) {
    if (_dead || identical(source, _source)) return _serial;
    _source = source;
    return _changed();
  }

  Future<void> setEnabled(bool enabled) {
    if (_dead || enabled == _enabled) return _serial;
    _enabled = enabled;
    return _changed();
  }

  Future<void> _changed() {
    _generation++;
    _failed = false;
    _reset();
    return _schedule();
  }

  void _reset() {
    _timer?.cancel();
    _timer = null;
    _target = List.filled(7, 0);
    _display = List.filled(7, 0);
    if (!_dead) value = VoiceInputFrame.quiet;
  }

  Future<void> _schedule() => _serial = _serial.then((_) => _reconcile());

  Future<void> _stop(VoiceLevelSource source) async {
    try {
      await source.stop();
    } catch (_) {
      // A display failure must never fail or interrupt the voice session.
    }
  }

  Future<void> _reconcile() async {
    final generation = _generation;
    final desired = _enabled && !_dead && !_failed ? _source : null;
    if (identical(_active, desired) && _activeGeneration == generation) return;
    final previous = _active;
    _active = null;
    if (previous != null) await _stop(previous);
    if (generation != _generation || desired == null || _dead) return;
    _active = desired;
    _activeGeneration = generation;
    bool current() => !_dead && _enabled && generation == _generation;
    void fail() {
      if (!current()) return;
      _generation++;
      _failed = true;
      _reset();
      value = const VoiceInputFrame([0, 0, 0, 0, 0, 0, 0], unavailable: true);
      unawaited(_schedule());
    }

    try {
      await desired.start((bands) {
        if (!current()) return;
        _age = 0;
        _target = List.generate(7, (i) {
          final sample = i < bands.length ? bands[i] : 0.0;
          if (!sample.isFinite || sample <= _noiseFloor) return 0.0;
          return math.sqrt(
            ((sample - _noiseFloor) / (1 - _noiseFloor)).clamp(0.0, 1.0),
          );
        });
      }, fail);
      if (!current()) {
        if (identical(_active, desired)) _active = null;
        await _stop(desired);
        return;
      }
      _age = 0;
      _timer = Timer.periodic(const Duration(milliseconds: 50), (_) {
        if (!current()) return;
        // No incoming audio frames must also settle to silence.
        if (++_age >= 5) _target = List.filled(7, 0);
        final next = List.generate(7, (i) {
          final factor = _target[i] > _display[i] ? .65 : .3;
          final level = _display[i] + (_target[i] - _display[i]) * factor;
          return level < .015 ? 0.0 : level;
        });
        final changed = List.generate(
          7,
          (i) =>
              (next[i] - _display[i]).abs() > .005 ||
              (next[i] == 0 && _display[i] != 0),
        ).any((change) => change);
        _display = next;
        if (changed) value = VoiceInputFrame(List.unmodifiable(next));
      });
    } catch (_) {
      fail();
    }
  }

  @override
  void dispose() {
    _dead = true;
    _enabled = false;
    _source = null;
    _generation++;
    _reset();
    unawaited(_schedule());
    super.dispose();
  }
}
