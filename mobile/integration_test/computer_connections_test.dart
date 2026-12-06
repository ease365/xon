import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:xon/data.dart';
import 'package:xon/main.dart';

import '../test/support/computers.dart';
import '../test/support/pairing_scanner.dart';

Future<void> waitFor(WidgetTester tester, bool Function() ready) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    if (ready()) {
      await tester.pumpAndSettle();
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    await tester.pump();
  }
  fail('Computer connection did not reach the expected state');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('native migration, relay pairing, switching and removal', (
    tester,
  ) async {
    const storage = FlutterSecureStorage(
      aOptions: AndroidOptions(storageNamespace: 'xon-integration-computers'),
    );
    final store = SecureIdentityStore(storage: storage);
    final db = await openDatabase(
      inMemoryDatabasePath,
      version: 1,
      onCreate: (db, _) => db.execute(
        'CREATE TABLE cache (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
      ),
    );
    final cache = SqliteCache(db);
    final work = ComputerBackend(
      'work.test',
      'A' * 64,
      '工作电脑',
      relay: RelayIdentity(Uri.https('relay.example.test'), 'a' * 64, 'r' * 43),
    );
    final home = ComputerBackend(
      'home.test',
      'B' * 64,
      '家里电脑',
      relay: RelayIdentity(Uri.https('relay.example.test'), 'b' * 64, 's' * 43),
    );
    await storage.write(
      key: 'xon_host',
      value: jsonEncode(work.identity.toJson()),
    );
    await cache.write('${work.prefix}:agent', 'claude');
    final c = computerController(cache, store, [work, home]);
    try {
      await c.restore();
      expect(c.savedComputers, hasLength(1));
      expect(c.identity?.deviceId, work.identity.deviceId);
      c.setDraft('工作草稿');
      await tester.pumpWidget(XonApp(controller: c));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('header-connection')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Xon 中继'));
      await waitFor(tester, () => c.identity?.usingRelay == true && c.online);
      expect((await store.read()).active?.transport, 'relay');
      expect(c.draft, '工作草稿');
      expect(c.savedComputers, hasLength(1));
      await tester.tap(find.text('局域网/VPN'));
      await waitFor(tester, () => c.identity?.usingRelay == false && c.online);
      await tester.tap(find.text('添加开发主机'));
      await tester.pumpAndSettle();
      await scanPairingCode(tester, home.relayPairing);
      await waitFor(tester, () => find.text('开始使用').evaluate().isNotEmpty);
      expect(c.identity?.fingerprint, home.prefix);
      expect(c.identity?.usingRelay, isTrue);
      expect(c.online, isTrue);
      await tester.tap(find.text('开始使用'));
      await tester.pumpAndSettle();
      expect(
        (await store.read()).computers.map((computer) => computer.fingerprint),
        [work.prefix, home.prefix],
      );
      await tester.tap(find.text('Codex'));
      await waitFor(tester, () => c.selectedAgent == 'codex' && c.online);
      c.setDraft('家里草稿');

      await tester.tap(find.byKey(const ValueKey('header-connection')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('工作电脑'));
      await waitFor(
        tester,
        () => c.identity?.fingerprint == work.prefix && c.online,
      );
      expect(c.draft, '工作草稿');
      expect(find.text('Agent：Claude Code'), findsOneWidget);
      await tester.tap(find.text('家里电脑'));
      await waitFor(
        tester,
        () => c.identity?.fingerprint == home.prefix && c.online,
      );
      expect(c.draft, '家里草稿');
      expect(find.text('Agent：Codex'), findsOneWidget);
      await tester.tap(find.text('工作电脑'));
      await waitFor(
        tester,
        () => c.identity?.fingerprint == work.prefix && c.online,
      );
      expect(home.calls.where((call) => call == 'POST /v1/pair'), hasLength(1));

      final pending = '${home.prefix}:agent:codex:pending:other';
      await cache.write(pending, {'clientRequestId': 'fake'});
      expect(await cache.hasPendingSends(home.prefix), isTrue);
      expect(await cache.hasPendingSends(work.prefix), isFalse);
      await cache.write(pending, null);
      await cache.write(
        'attachments:${home.prefix}:agent:codex:draft:new:codex-project',
        [],
      );
      await tester.tap(find.byTooltip('管理家里电脑'));
      await tester.pumpAndSettle();
      final menu = find.byKey(const ValueKey('action-menu-surface'));
      expect(
        find.descendant(
          of: menu,
          matching: find.byIcon(Icons.delete_outline_rounded),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('移除此主机'));
      await tester.pumpAndSettle();
      expect(find.text('移除这台主机？'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, '移除'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(c.savedComputers, hasLength(2));
      await tester.tap(find.byTooltip('管理家里电脑'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('移除此主机'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('移除'));
      await waitFor(
        tester,
        () => c.savedComputers.length == 1 && !c.changingComputer,
      );
      expect((await store.read()).active?.fingerprint, work.prefix);
      expect(await cache.read('${work.prefix}:draft:claude-c'), '工作草稿');
      expect(
        await cache.read('${home.prefix}:agent:codex:draft:new:codex-project'),
        isNull,
      );
      expect(
        await cache.read(
          'attachments:${home.prefix}:agent:codex:draft:new:codex-project',
        ),
        isNull,
      );
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
      await storage.delete(key: 'xon_host');
      await db.close();
    }
  });
}
