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
  int get generation => _generation;
  int invalidate() => ++_generation;
  bool current(int generation) => !_disposed && generation == _generation;
  Future<void> cancel() async {
    final previous = _subscription;
    _subscription = null;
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
    var failed = false;
    _subscription = api
        .events(id, seq)
        .listen(
          (event) {
            if (current(generation)) onEvent(event);
          },
          onError: (Object error) {
            failed = true;
            if (current(generation)) onFailure(error);
          },
          onDone: () {
            if (!failed && current(generation) && foreground()) {
              onFailure(EventConnectionFailure('events_closed'));
            }
          },
        );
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
