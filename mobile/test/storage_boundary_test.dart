import 'dart:async';
import 'dart:io';

import 'package:xon/controller.dart';
import 'package:xon/connection_diagnostics.dart';

import 'support/memory.dart';
import 'support/server_api.dart';

import 'package:xon/data.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class FailedSecureStorage extends FlutterSecureStorage {
  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => throw PlatformException(code: 'private-token');
  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => throw PlatformException(code: 'private-token');
}

class FailedCache extends MemoryCache {
  @override
  Future<void> write(String key, dynamic value) => guardStorage(
    FailureSource.cache,
    StorageOperation.write,
    () async => throw StateError('private cache text'),
  );
}

void main() {
  test('storage failures preserve their source and operation without private details', () async {
    final store = SecureIdentityStore(storage: FailedSecureStorage());
    final computer = ServerIdentity(Uri.parse('https://localhost'), 'A' * 64);
    for (final operation in [StorageOperation.read, StorageOperation.write]) {
      await expectLater(
        operation == StorageOperation.read
            ? store.read()
            : store.write(ComputerPairings([computer], computer.fingerprint)),
        throwsA(
          isA<StorageFailure>()
              .having((f) => f.source, 'source', FailureSource.identity)
              .having((f) => f.operation, 'operation', operation)
              .having(
                (f) => f.toString(),
                'safe code',
                isNot(contains('private-token')),
              ),
        ),
      );
    }
    await expectLater(
      guardStorage(
        FailureSource.cache,
        StorageOperation.read,
        () async => throw const FormatException('private cache text'),
      ),
      throwsA(
        isA<StorageFailure>().having(
          (f) => failureSource(f),
          'source',
          FailureSource.cache,
        ),
      ),
    );
  });
  test(
    'failure origins remain independent of display text and retry policy',
    () {
      expect(ApiFailure('unauthorized').toString(), '配对已失效，请重新配对。');
      expect(failureSource(ApiFailure('unauthorized')), FailureSource.request);
      expect(
        failureSource(const SocketException('private')),
        FailureSource.network,
      );
      expect(failureSource(TimeoutException('private')), FailureSource.network);
      expect(
        failureSource(EventConnectionFailure('events_closed')),
        FailureSource.network,
      );
      expect(failureSource(StateError('private')), FailureSource.unknown);
    },
  );
  testWidgets(
    'cache write failures preserve online HTTP and event readiness without retry',
    (tester) async {
      final api = Api(), journal = ConnectionDiagnostics();
      final c = ChatController(
        cache: FailedCache(),
        identities: MemoryIdentity()
          ..value = ServerIdentity(Uri.parse('https://192.168.0.1'), 'A' * 64),
        apiFactory: (_) => api,
        diagnostics: journal,
      );
      try {
        await c.restore();
        expect(
          journal.entries
              .where((e) => e['event'] == 'chat_cache_failed')
              .last['source'],
          'cache',
        );
        api.stream.add({'type': 'subscribed', 'conversationId': 'c1'});
        await tester.pump();
        expect(c.online, isTrue);
        expect(c.taskStateConfirmed, isTrue);
        expect(c.connection.retryCount, 0);
        expect(
          journal.entries.where((e) => e['event'] == 'retry_scheduled'),
          isEmpty,
        );
        expect(c.cacheNotice, contains('本地聊天缓存'));
        expect(c.error, isNull);
        journal.record('test', source: 'private exception text');
        expect(journal.entries.last.containsKey('source'), isFalse);
        expect(journal.export(), isNot(contains('private')));
      } finally {
        c.dispose();
      }
    },
  );
}
