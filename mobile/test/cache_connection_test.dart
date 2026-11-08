import 'dart:async';

import 'package:xon/controller.dart';
import 'package:xon/connection_diagnostics.dart';
import 'package:xon/data.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory.dart';
import 'support/server_api.dart';

class SelectivelyFailedCache extends MemoryCache {
  String? blockedRead, blockedWrite;
  @override
  Future<dynamic> read(String key) async {
    if (key == blockedRead) {
      throw const StorageFailure(FailureSource.cache, StorageOperation.read);
    }
    return super.read(key);
  }

  @override
  Future<void> write(String key, dynamic value) async {
    if (key == blockedWrite) {
      throw const StorageFailure(FailureSource.cache, StorageOperation.write);
    }
    return super.write(key, value);
  }
}

class RacingCache extends MemoryCache {
  String? target;
  int reads = 0;
  final first = Completer<dynamic>();
  @override
  Future<dynamic> read(String key) async {
    if (key == target) {
      reads++;
      if (reads == 1) return first.future;
      throw const StorageFailure(FailureSource.cache, StorageOperation.read);
    }
    return super.read(key);
  }
}

class LockedIdentity extends MemoryIdentity {
  bool locked = true;
  int writes = 0;
  @override
  Future<ComputerPairings> read() async {
    if (locked) {
      throw const StorageFailure(FailureSource.identity, StorageOperation.read);
    }
    return super.read();
  }

  @override
  Future<void> write(ComputerPairings value) async {
    writes++;
    await super.write(value);
  }
}

ServerIdentity identity() =>
    ServerIdentity(Uri.parse('https://192.168.0.1'), 'A' * 64);
void main() {
  test('unread pending blocks new submission, survives failed read, recovers same request', () async {
    final api = Api(), cache = SelectivelyFailedCache();
    final prefix = identity().fingerprint,
        key = '${identity().fingerprint}:pending:c1';
    final pending = {
      'clientRequestId': 'stable-original',
      'text': 'Original',
      'draftKey': '$prefix:draft:c1',
    };
    cache.values[key] = pending;
    cache.blockedRead = key;
    final c = ChatController(
      cache: cache,
      identities: MemoryIdentity()..value = identity(),
      apiFactory: (_) => api,
    );
    try {
      await c.restore();
      api.stream.add({'type': 'subscribed', 'conversationId': 'c1'});
      await Future<void>.delayed(Duration.zero);
      expect(c.online, isTrue);
      expect(c.taskStateConfirmed, isTrue);
      expect(c.localRecoveryBlocked, isTrue);
      c.setDraft('Do not duplicate');
      expect(await c.send(), isFalse);
      expect(api.submissions, isEmpty);
      expect(cache.values[key], pending);
      cache.blockedRead = null;
      await c.reconnect();
      expect(c.localRecoveryBlocked, isFalse);
      expect(c.pending?['clientRequestId'], 'stable-original');
      await c.retryPending();
      expect(api.submissions.single['clientRequestId'], 'stable-original');
    } finally {
      c.dispose();
    }
  });

  test(
    'failed draft read is not overwritten by autosave or background',
    () async {
      final api = Api(), cache = SelectivelyFailedCache();
      final key = '${identity().fingerprint}:draft:c1';
      cache.values[key] = 'Saved original';
      cache.blockedRead = key;
      final c = ChatController(
        cache: cache,
        identities: MemoryIdentity()..value = identity(),
        apiFactory: (_) => api,
      );
      try {
        await c.restore();
        c.setDraft('New temporary text');
        await Future<void>.delayed(const Duration(milliseconds: 300));
        await c.foreground(false);
        expect(cache.values[key], 'Saved original');
        expect(c.localRecoveryBlocked, isTrue);
        cache.blockedRead = null;
        await c.foreground(true);
        expect(c.draft, 'Saved original');
        expect(c.localRecoveryBlocked, isFalse);
      } finally {
        c.dispose();
      }
    },
  );

  test('pending persistence failure never submits until the same request is durable', () async {
    final api = Api(),
        cache = SelectivelyFailedCache(),
        journal = ConnectionDiagnostics();
    final key = '${identity().fingerprint}:pending:c1';
    final c = ChatController(
      cache: cache,
      identities: MemoryIdentity()..value = identity(),
      apiFactory: (_) => api,
      diagnostics: journal,
    );
    try {
      await c.restore();
      api.stream.add({'type': 'subscribed', 'conversationId': 'c1'});
      await Future<void>.delayed(Duration.zero);
      cache.blockedWrite = key;
      c.setDraft('Test');
      expect(await c.send(), isFalse);
      final request = c.pending!['clientRequestId'];
      expect(c.online, isTrue);
      expect(c.taskStateConfirmed, isTrue);
      expect(api.submissions, isEmpty);
      await c.retryPending();
      expect(api.submissions, isEmpty);
      expect(c.pending!['clientRequestId'], request);
      cache.blockedWrite = null;
      await c.retryPending();
      expect(api.submissions.single['clientRequestId'], request);
      expect(
        journal.entries.where((e) => e['event'] == 'retry_scheduled'),
        isEmpty,
      );
    } finally {
      c.dispose();
    }
  });

  test(
    'identity read failure preserves pairing and explicit retry restores it',
    () async {
      final api = Api(), identities = LockedIdentity()..value = identity();
      var created = 0;
      final c = ChatController(
        cache: MemoryCache(),
        identities: identities,
        apiFactory: (_) {
          created++;
          return api;
        },
      );
      try {
        await c.restore();
        expect(created, 0);
        expect(identities.writes, 0);
        expect(c.error, contains('没有被清除'));
        expect(c.connection.retryCount, 0);
        identities.locked = false;
        await c.reconnect();
        expect(created, 1);
        expect(c.online, isTrue);
        expect(identities.writes, 0);
      } finally {
        c.dispose();
      }
    },
  );

  test('unread nonessential cache still reaches Server and active task stays active', () async {
    final api = Api()..runs.add({'id': 'running', 'status': 'running'}),
        cache = SelectivelyFailedCache();
    cache.blockedRead = '${identity().fingerprint}:conversations';
    final c = ChatController(
      cache: cache,
      identities: MemoryIdentity()..value = identity(),
      apiFactory: (_) => api,
    );
    try {
      await c.restore();
      api.stream.add({'type': 'subscribed', 'conversationId': 'c1'});
      await Future<void>.delayed(Duration.zero);
      expect(c.online, isTrue);
      expect(c.taskStateConfirmed, isTrue);
      expect(c.activeRun?['id'], 'running');
      expect(c.activeRun?['status'], 'running');
      expect(c.connection.retryCount, 0);
    } finally {
      c.dispose();
    }
  });
  test(
    'late successful local read cannot unblock a newer failed recovery',
    () async {
      final cache = RacingCache(), api = Api();
      final c = ChatController(
        cache: cache,
        identities: MemoryIdentity()..value = identity(),
        apiFactory: (_) => api,
      );
      try {
        await c.restore();
        cache.target = '${identity().fingerprint}:pending:c1';
        final oldSelection = c.select('c1');
        while (cache.reads == 0) {
          await Future<void>.delayed(Duration.zero);
        }
        c.setDraft('Do not submit while reading');
        expect(await c.send(), isFalse);
        await c.select('c1');
        expect(c.localRecoveryBlocked, isTrue);
        cache.first.complete(null);
        await oldSelection;
        expect(c.localRecoveryBlocked, isTrue);
        c.setDraft('Do not submit');
        expect(await c.send(), isFalse);
        expect(api.submissions, isEmpty);
      } finally {
        c.dispose();
      }
    },
  );
}
