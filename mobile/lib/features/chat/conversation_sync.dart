import 'dart:async';

import '../../core/json.dart';
import '../../core/network/server_api.dart';

enum SyncEventAction { ignore, subscribed, resync, apply }

/// Owns the selection epoch, event subscription and sequence cursor.
class ConversationSync {
  String? conversationId;
  int _generation = 0, seq = 0;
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
    seq = next;
    return SyncEventAction.apply;
  }

  void dispose() {
    _disposed = true;
    ready = false;
    invalidate();
    unawaited(cancel());
  }
}
