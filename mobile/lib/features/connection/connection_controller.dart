import 'dart:async';

import 'package:flutter/foundation.dart';

enum ConnectionPhase {
  offline,
  connecting,
  retrying,
  connected,
  waitingRetry,
  exhausted,
  background,
  disposed,
}

class ConnectionAttempt {
  final int generation;
  final Object target;
  const ConnectionAttempt(this.generation, this.target);
}

/// Owns connection attempts and the retry budget. It never reads chat state.
class ConnectionController {
  static const maxRetries = 3;
  final Future<void> Function() onRetry;
  final void Function(int delayMs) onRetryScheduled;
  ConnectionController({required this.onRetry, required this.onRetryScheduled});
  bool _online = false, _connecting = false, _failed = false;
  bool _foreground = true;
  bool get online => _online;
  bool get connecting => _connecting;
  bool get failed => _failed;
  bool get foreground => _foreground;
  bool _recovering = false, _retryRequested = false, _disposed = false;
  int _generation = 0, _retryCount = 0;
  Object? _target;
  Timer? _timer;
  int get retryCount => _retryCount;
  bool get recovering => _recovering;
  bool get exhausted => _retryCount >= maxRetries;
  bool get canBegin => !connecting && foreground && !_disposed && !failed;
  ConnectionPhase get phase => _disposed
      ? ConnectionPhase.disposed
      : !foreground
      ? ConnectionPhase.background
      : connecting
      ? (_retryCount > 0
            ? ConnectionPhase.retrying
            : ConnectionPhase.connecting)
      : failed
      ? ConnectionPhase.exhausted
      : online
      ? ConnectionPhase.connected
      : _recovering
      ? ConnectionPhase.waitingRetry
      : ConnectionPhase.offline;
  void hostReachable() => _online = true;
  void goOffline() => _online = false;
  void setForeground(bool value) => _foreground = value;

  @visibleForTesting
  void setStateForTesting({bool? online, bool? connecting, bool? failed}) {
    _online = online ?? _online;
    _connecting = connecting ?? _connecting;
    _failed = failed ?? _failed;
  }

  void resetCycle() {
    _retryCount = 0;
    _failed = false;
    _recovering = false;
  }

  ConnectionAttempt? begin(Object target, {bool retry = false}) {
    if (!canBegin || (retry && exhausted)) return null;
    if (retry) _retryCount++;
    _target = target;
    _timer?.cancel();
    _timer = null;
    _retryRequested = false;
    _connecting = true;
    return ConnectionAttempt(++_generation, target);
  }

  bool current(ConnectionAttempt attempt, Object? target) =>
      !_disposed &&
      foreground &&
      attempt.generation == _generation &&
      identical(attempt.target, target);
  bool finish(ConnectionAttempt attempt) {
    if (attempt.generation != _generation) return false;
    _connecting = false;
    if (_retryRequested) schedule();
    return true;
  }

  void invalidate() {
    _generation++;
    _connecting = false;
    _retryRequested = false;
    _timer?.cancel();
    _timer = null;
  }

  void schedule() {
    if (connecting ||
        !foreground ||
        _disposed ||
        _target == null ||
        failed ||
        (_timer?.isActive ?? false)) {
      return;
    }
    final delay = 1 << _retryCount;
    _timer = Timer(Duration(seconds: delay), () {
      _timer = null;
      unawaited(onRetry());
    });
    onRetryScheduled(delay * 1000);
  }

  void ready() {
    resetCycle();
    _retryRequested = false;
    _timer?.cancel();
    _timer = null;
  }

  bool failure() {
    _online = false;
    _recovering = true;
    if (exhausted) return false;
    _retryRequested = true;
    schedule();
    return true;
  }

  void reject() {
    _online = false;
    _retryRequested = false;
    _recovering = false;
    _timer?.cancel();
    _timer = null;
  }

  void stop() {
    invalidate();
    _online = false;
    _failed = true;
    _recovering = false;
  }

  void reset() {
    invalidate();
    resetCycle();
    _online = false;
    _target = null;
  }

  void dispose() {
    _disposed = true;
    invalidate();
  }
}
