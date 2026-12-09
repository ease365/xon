import 'dart:async';

import '../../core/json.dart';
import '../../core/network/server_api.dart';
import '../../core/protocol/models.dart';

enum SyncEventAction { ignore, subscribed, resync, apply }

/// Owns the selection epoch, event subscription and sequence cursor.
class ConversationSync {
  String? _conversationId;
  int _generation = 0, _seq = 0;
  final _historyRevisions = <String, int>{};
  String? get conversationId => _conversationId;
  set conversationId(String? value) {
    if (value == _conversationId) return;
    _conversationId = value;
    _seq = 0;
  }

  int get seq => _seq;
  int historyRevision(String scope) => _historyRevisions[scope] ?? 0;

  void clearHistoryRevisions() => _historyRevisions.clear();

  /// Cache, HTTP and websocket all advance the same conversation cursor.
  /// History imports can advance their revision without emitting an event.
  bool acceptSnapshot(String scope, ConversationSnapshot snapshot) {
    if (_disposed ||
        snapshot.conversation.id != conversationId ||
        snapshot.seq < _seq ||
        snapshot.historyRevision < historyRevision(scope)) {
      return false;
    }
    _seq = snapshot.seq;
    _historyRevisions[scope] = snapshot.historyRevision;
    return true;
  }

  bool ready = false;
  bool _disposed = false;
  StreamSubscription<Json>? _subscription;
  Object? _streamKey;
  void Function()? _abortHandoff;
  int get generation => _generation;
  int invalidate() {
    _abortHandoff?.call();
    return ++_generation;
  }

  bool current(int generation) => !_disposed && generation == _generation;
  Future<void> cancel() async {
    _abortHandoff?.call();
    final previous = _subscription;
    _subscription = null;
    _streamKey = null;
    await previous?.cancel();
  }

  void subscribe(
    ServerApi api,
    String id,
    int generation, {
    required void Function(Json event) onEvent,
    required void Function(Object error) onFailure,
    required bool Function() foreground,
  }) {
    unawaited(cancel());
    final streamKey = _streamKey = Object();
    bool active() => current(generation) && identical(_streamKey, streamKey);
    var failed = false;
    _subscription = api
        .events(id, seq)
        .listen(
          (event) {
            if (active()) onEvent(event);
          },
          onError: (Object error) {
            failed = true;
            if (active()) onFailure(error);
          },
          onDone: () {
            if (!failed && active() && foreground()) {
              onFailure(EventConnectionFailure('events_closed'));
            }
          },
        );
  }

  Future<bool> handoff(
    ServerApi api, {
    required bool Function() commit,
    required void Function(Json) onEvent,
    required void Function(Object) onFailure,
  }) async {
    final id = conversationId;
    final previous = _subscription;
    if (id == null || !ready || previous == null) return false;
    _abortHandoff?.call();
    final generation = _generation;
    var cursor = seq;
    final results = Completer<bool>();
    final buffer = <Json>[];
    final streamKey = Object();
    var subscribed = false;
    var promoted = false;
    late final StreamSubscription<Json> next;

    void cancelHandoff() {
      if (results.isCompleted) return;
      results.complete(false);
      unawaited(next.cancel());
    }

    void failure(Object error) {
      if (promoted && current(generation) && _streamKey == streamKey) {
        onFailure(error);
      } else {
        cancelHandoff();
      }
    }

    next = api
        .events(id, cursor)
        .listen(
          (event) {
            if (!current(generation) || conversationId != id) return;
            if (promoted) {
              if (_streamKey == streamKey) onEvent(event);
              return;
            }
            if (results.isCompleted) return;
            final type = event['type'];
            if (type == 'subscribed') {
              if (event['conversationId'] != id || event['seq'] != cursor) {
                cancelHandoff();
                return;
              }
              subscribed = true;
            } else if (type == 'conversation.title_notice') {
              buffer.add(event);
            } else if (event['conversationId'] == id &&
                event['seq'] == cursor + 1) {
              cursor++;
              buffer.add(event);
            } else {
              cancelHandoff();
              return;
            }
            if (buffer.length > 1000) {
              cancelHandoff();
              return;
            }
            if (!subscribed || cursor < seq) return;
            if (!identical(_subscription, previous) || !commit()) {
              cancelHandoff();
              return;
            }
            promoted = true;
            _streamKey = streamKey;
            _subscription = next;
            results.complete(true);
            unawaited(previous.cancel());
            for (final event in buffer) {
              if (current(generation) && _streamKey == streamKey) {
                onEvent(event);
              }
            }
            buffer.clear();
          },
          onError: failure,
          onDone: () => failure(EventConnectionFailure('events_closed')),
        );
    _abortHandoff = cancelHandoff;
    final timer = Timer(const Duration(seconds: 3), cancelHandoff);
    try {
      return await results.future;
    } finally {
      timer.cancel();
      if (identical(_abortHandoff, cancelHandoff)) _abortHandoff = null;
    }
  }

  SyncEventAction accept(Json event) {
    final type = event['type'];
    if (type == 'subscribed') {
      if (event['conversationId'] != null &&
          event['conversationId'] != conversationId) {
        return SyncEventAction.ignore;
      }
      ready = true;
      return SyncEventAction.subscribed;
    }
    if (type == 'sync_required' || type == 'error') {
      return SyncEventAction.resync;
    }
    final next = event['seq'];
    if (event['conversationId'] != conversationId ||
        next is! int ||
        next <= seq) {
      return SyncEventAction.ignore;
    }
    if (next != seq + 1) return SyncEventAction.resync;
    _seq = next;
    return SyncEventAction.apply;
  }

  void dispose() {
    _disposed = true;
    ready = false;
    invalidate();
    unawaited(cancel());
  }
}
