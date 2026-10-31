import 'dart:async';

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
  // Mutable facade properties remain compatible with the current UI test setup.
  bool online = false, connecting = false, failed = false;
  bool foreground = true;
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
  void resetCycle() {
    _retryCount = 0;
    failed = false;
    _recovering = false;
  }

  ConnectionAttempt? begin(Object target, {bool retry = false}) {
    if (!canBegin || (retry && exhausted)) return null;
    if (retry) _retryCount++;
    _target = target;
    _timer?.cancel();
    _timer = null;
    _retryRequested = false;
    connecting = true;
    return ConnectionAttempt(++_generation, target);
  }

  bool current(ConnectionAttempt attempt, Object? target) =>
      !_disposed &&
      foreground &&
      attempt.generation == _generation &&
      identical(attempt.target, target);
  bool finish(ConnectionAttempt attempt) {
    if (attempt.generation != _generation) return false;
    connecting = false;
    if (_retryRequested) schedule();
    return true;
  }

  void invalidate() {
    _generation++;
    connecting = false;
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
    online = false;
    _recovering = true;
    if (exhausted) return false;
    _retryRequested = true;
    schedule();
    return true;
  }

  void reject() {
    online = false;
    _retryRequested = false;
    _recovering = false;
    _timer?.cancel();
    _timer = null;
  }

  void stop() {
    invalidate();
    online = false;
    failed = true;
    _recovering = false;
  }

  void reset() {
    invalidate();
    resetCycle();
    online = false;
    _target = null;
  }

  void dispose() {
    _disposed = true;
    invalidate();
  }
}
