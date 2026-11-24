import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:xon/data.dart';

import 'support/computers.dart';
import 'support/memory.dart';

class WriteFailedIdentity extends MemoryIdentity {
  bool failWrite = false;

  @override
  Future<void> write(ComputerPairings pairings) async {
    if (failWrite) {
      throw const StorageFailure(
        FailureSource.identity,
        StorageOperation.write,
      );
    }
    await super.write(pairings);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ComputerBackend work, home;
  late MemoryCache cache;
  late WriteFailedIdentity store;

  setUp(() async {
    work = ComputerBackend('work.test', 'A' * 64, '工作电脑');
    home = ComputerBackend('home.test', 'B' * 64, '家里电脑');
    cache = MemoryCache();
    await cache.write('${work.prefix}:agent', 'claude');
    store = WriteFailedIdentity()..value = work.identity;
  });

  test('transport switching preserves the device, draft and selected conversation and is blocked by unknown sends', () async {
    work = ComputerBackend(
      'work.test',
      'A' * 64,
      '工作电脑',
      relay: RelayIdentity(Uri.https('relay.example.test'), 'a' * 64, 'r' * 43),
    );
    store.value = work.identity;
    final c = computerController(cache, store, [work]);
    addTearDown(c.dispose);
    await c.restore();
    c.setDraft('切换前的草稿');
    final conversation = c.conversationId, device = c.identity!.deviceId;
    await c.selectTransport('relay');
    expect(c.identity!.usingRelay, true);
    expect(c.identity!.deviceId, device);
    expect(c.conversationId, conversation);
    expect(c.draft, '切换前的草稿');
    expect(c.savedComputers, hasLength(1));
    expect(c.livekitAvailable, false);
    c.setDraft('');
    c.voiceConfigured = true;
    expect(c.canStartDialogue, false);
    c.setDraft('切换前的草稿');
    await cache.write('${work.prefix}:pending:other', {
      'clientRequestId': 'unknown',
    });
    await expectLater(c.selectTransport('lan'), throwsA(isA<ApiFailure>()));
    expect(c.identity!.usingRelay, true);
    await cache.write('${work.prefix}:pending:other', null);
    await c.selectTransport('lan');
    expect(c.identity!.usingRelay, false);
    expect(c.draft, '切换前的草稿');
    expect(work.calls, isNot(contains('POST /v1/pair')));
  });

  test('adding keeps both credentials and switching restores each view and draft without pairing again', () async {
    final c = computerController(cache, store, [work, home]);
    addTearDown(c.dispose);
    await c.restore();
    c.setDraft('工作草稿');
    await c.pair(home.pairing);
    expect(c.savedComputers, hasLength(2));
    expect(c.identity?.fingerprint, home.prefix);
    expect(c.selectedAgent, isNull);
    await c.selectAgent('codex');
    await c.newConversation('codex-project');
    c.setDraft('家里草稿');

    await c.switchComputer(work.prefix);
    expect(c.selectedAgent, 'claude');
    expect(c.conversationId, 'claude-c');
    expect(c.draft, '工作草稿');
    await c.switchComputer(home.prefix);
    expect(c.selectedAgent, 'codex');
    expect(c.workspaceId, 'codex-project');
    expect(c.conversationId, isNull);
    expect(c.draft, '家里草稿');
    expect(home.calls.where((call) => call == 'POST /v1/pair'), hasLength(1));
    expect(work.calls, isNot(contains('POST /v1/pair')));

    final reopened = computerController(cache, store, [work, home]);
    addTearDown(reopened.dispose);
    await reopened.restore();
    expect(reopened.identity?.fingerprint, home.prefix);
    expect(reopened.draft, '家里草稿');
    expect(reopened.savedComputerLabel(work.identity), '工作电脑');
  });

  test('a failed pair, failed secure write and a pending send leave the active computer in place', () async {
    final c = computerController(cache, store, [work, home]);
    addTearDown(c.dispose);
    await c.restore();
    c.setDraft('保留');
    final pendingKey = '${work.prefix}:agent:codex:pending:other-chat';
    await cache.write(pendingKey, {'clientRequestId': 'unconfirmed'});
    await expectLater(c.pair(home.pairing), throwsA(isA<ApiFailure>()));
    expect(home.calls, isEmpty);
    await cache.write(pendingKey, null);

    home.offline = true;
    await expectLater(c.pair(home.pairing), throwsA(isA<ApiFailure>()));
    home.offline = false;
    store.failWrite = true;
    await expectLater(c.pair(home.pairing), throwsA(isA<StorageFailure>()));
    expect(c.identity, work.identity);
    expect(c.online, isTrue);
    expect(c.draft, '保留');
    expect(store.pairings.computers, [work.identity]);
  });

  test(
    'a late host response cannot change the newly selected computer',
    () async {
      store.pairings = ComputerPairings([
        work.identity,
        home.identity,
      ], work.prefix);
      final c = computerController(cache, store, [work, home]);
      addTearDown(c.dispose);
      await c.restore();
      home.hostRequested = Completer<void>();
      home.hostGate = Completer<void>();
      final connecting = c.switchComputer(home.prefix);
      await home.hostRequested!.future;
      await c.switchComputer(work.prefix);
      home.hostGate!.complete();
      await connecting;
      expect(c.computerLabel, '工作电脑');
      expect(c.identity, work.identity);
      expect(c.online, isTrue);
    },
  );

  test('removal only clears the selected computer including its attachment and Agent keys', () async {
    store.pairings = ComputerPairings([
      work.identity,
      home.identity,
    ], work.prefix);
    await cache.write('${work.prefix}:draft:claude-c', '保留');
    await cache.write('${home.prefix}:agent:pi:draft:new:pi-project', '移除');
    await cache.write('attachments:${home.prefix}:draft:claude-c', []);
    await cache.write('voice:autoRead', true);
    final c = computerController(cache, store, [work, home]);
    addTearDown(c.dispose);
    await c.restore();
    await c.removeComputer(home.prefix);
    expect(c.identity, work.identity);
    expect(c.savedComputers, [work.identity]);
    expect(c.online, isTrue);
    expect(await cache.read('${work.prefix}:draft:claude-c'), '保留');
    expect(await cache.read('voice:autoRead'), isTrue);
    expect(
      await cache.read('${home.prefix}:agent:pi:draft:new:pi-project'),
      isNull,
    );
    expect(
      await cache.read('attachments:${home.prefix}:draft:claude-c'),
      isNull,
    );
  });
}
