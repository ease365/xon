import 'package:flutter_test/flutter_test.dart';
import 'package:xon/features/connection/connection_controller.dart';
import 'package:xon/features/chat/conversation_sync.dart';

import 'support/server_api.dart';

void main() {
  testWidgets('retry budget survives background and ignores stale completion', (
    tester,
  ) async {
    final delays = <int>[];
    var retries = 0;
    final c = ConnectionController(
      onRetry: () async {
        retries++;
      },
      onRetryScheduled: delays.add,
    );
    final target = Object();
    final first = c.begin(target)!;
    c.failure();
    c.finish(first);
    expect(delays, [1000]);
    await tester.pump(const Duration(seconds: 1));
    expect(retries, 1);
    final retry = c.begin(target, retry: true)!;
    c.setForeground(false);
    c.invalidate();
    expect(c.current(retry, target), isFalse);
    expect(c.finish(retry), isFalse);
    expect(c.retryCount, 1);
    c.setForeground(true);
    final resumed = c.begin(target, retry: true)!;
    expect(c.retryCount, 2);
    c.failure();
    c.finish(resumed);
    expect(delays.last, 4000);
    await tester.pump(const Duration(seconds: 4));
    final last = c.begin(target, retry: true)!;
    expect(c.failure(), isFalse);
    c.stop();
    expect(c.finish(last), isFalse);
    await tester.pump(const Duration(minutes: 1));
    expect(retries, 2);
    expect(c.phase, ConnectionPhase.exhausted);
    c.dispose();
  });

  test('sequence cursor rejects duplicates and gaps, including unknown event types', () {
    final s = ConversationSync()..conversationId = 'c1';
    expect(
      s.accept({'type': 'subscribed', 'conversationId': 'other'}),
      SyncEventAction.ignore,
    );
    expect(s.ready, isFalse);
    expect(
      s.accept({'type': 'subscribed', 'conversationId': 'c1'}),
      SyncEventAction.subscribed,
    );
    expect(
      s.accept({'type': 'future.event', 'conversationId': 'c1', 'seq': 1}),
      SyncEventAction.apply,
    );
    expect(
      s.accept({'type': 'future.event', 'conversationId': 'c1', 'seq': 1}),
      SyncEventAction.ignore,
    );
    expect(
      s.accept({'type': 'future.event', 'conversationId': 'c1', 'seq': 3}),
      SyncEventAction.resync,
    );
    expect(s.seq, 1);
    expect(
      s.accept({'type': 'future.event', 'conversationId': 'other', 'seq': 2}),
      SyncEventAction.ignore,
    );
    s.dispose();
  });

  test('old event subscriptions cannot affect the next selection', () async {
    final api = Api(), s = ConversationSync();
    var events = 0, failures = 0;
    final generation = s.invalidate();
    s.subscribe(
      api,
      'c1',
      generation,
      onEvent: (_) {
        events++;
      },
      onFailure: (_) {
        failures++;
      },
      foreground: () => true,
    );
    s.invalidate();
    api.stream.add({'type': 'subscribed'});
    api.stream.addError(StateError('old socket'));
    await Future<void>.delayed(Duration.zero);
    await api.stream.close();
    expect(events, 0);
    expect(failures, 0);
    s.dispose();
  });
}
