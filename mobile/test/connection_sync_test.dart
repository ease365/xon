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

  test('handoff keeps the old stream until the candidate catches up', () async {
    final relay = Api(), direct = Api();
    final sync = ConversationSync()..conversationId = 'c1';
    final applied = <int>[];
    var commits = 0;
    void accept(Map<String, dynamic> event) {
      if (sync.accept(event) == SyncEventAction.apply) {
        applied.add(event['seq'] as int);
      }
    }

    Map<String, dynamic> event(String type, int seq) => {
      'type': type,
      'conversationId': 'c1',
      'seq': seq,
    };
    sync.subscribe(
      relay,
      'c1',
      sync.generation,
      onEvent: accept,
      onFailure: (error) => fail('$error'),
      foreground: () => true,
    );
    relay.stream.add(event('subscribed', 0));
    await Future<void>.delayed(Duration.zero);

    final switched = sync.handoff(
      direct,
      commit: () {
        commits++;
        return true;
      },
      onEvent: accept,
      onFailure: (error) => fail('$error'),
    );
    relay.stream.add(event('message.delta', 1));
    relay.stream.add(event('message.delta', 2));
    await Future<void>.delayed(Duration.zero);
    direct.stream.add(event('message.delta', 1));
    direct.stream.add(event('subscribed', 1));
    await Future<void>.delayed(Duration.zero);
    expect(commits, 0);
    expect(applied, [1, 2]);
    direct.stream.add(event('message.delta', 2));
    expect(await switched, isTrue);
    relay.stream.add(event('message.delta', 3));
    direct.stream.add(event('message.delta', 3));
    await Future<void>.delayed(Duration.zero);
    expect(commits, 1);
    expect(applied, [1, 2, 3]);

    final stale = sync.handoff(
      relay,
      commit: () {
        commits++;
        return true;
      },
      onEvent: accept,
      onFailure: (error) => fail('$error'),
    );
    sync.invalidate();
    relay.stream.add(event('subscribed', 3));
    expect(await stale, isFalse);
    expect(commits, 1);
    sync.dispose();
    relay.close();
    direct.close();
  });
}
