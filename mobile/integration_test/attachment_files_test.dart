import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:xon/core/attachments/attachment_files.dart';
import 'package:xon/data.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Android removes only unreferenced managed copies', (
    tester,
  ) async {
    final root = await Directory.systemTemp.createTemp('xon-attachment-test-');
    final managed = Directory(
      p.join(p.dirname(await getDatabasesPath()), 'cache', 'attachments'),
    );
    await managed.create(recursive: true);
    // Treat any preexisting emulator files as retained, regardless of their
    // references in the isolated test database.
    final existing = managed.listSync().map((file) => file.path).toSet();
    final nonce = p.basename(root.path);
    final keptDraft = File(p.join(managed.path, 'selected-$nonce-draft.bin'));
    final keptPending = File(
      p.join(managed.path, 'selected-$nonce-pending.bin'),
    );
    final orphan = File(p.join(managed.path, 'selected-$nonce-orphan.bin'));
    final unrelated = File(p.join(managed.path, '$nonce-unknown.bin'));
    final outside = File(p.join(root.path, 'selected-$nonce-outside.bin'));
    final files = [keptDraft, keptPending, orphan, unrelated, outside];
    final db = await openDatabase(p.join(root.path, 'cache.sqlite'));
    try {
      for (final file in files) {
        await file.writeAsString('isolated fixture');
      }
      await db.execute(
        'CREATE TABLE cache (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
      );
      final cache = SqliteCache(db);
      await cache.write('attachments:host-a:draft:c1', [
        {'path': keptDraft.path},
      ]);
      await cache.write('host-b:agent:codex:pending:c2', {
        'attachments': [
          {'path': keptPending.path},
        ],
      });
      final attachmentFiles = AttachmentFiles(
        readSavedPaths: () async => {
          ...existing,
          ...await cache.attachmentPaths(),
        },
        onCleanupFailure: () => fail('native attachment cleanup failed'),
      );
      await attachmentFiles.prune(() => {});
      expect(await orphan.exists(), isFalse);
      expect(await keptDraft.exists(), isTrue);
      expect(await keptPending.exists(), isTrue);
      expect(await unrelated.exists(), isTrue);
      expect(await outside.exists(), isTrue);
    } finally {
      await db.close();
      for (final file in files) {
        if (await file.exists()) await file.delete();
      }
      await root.delete(recursive: true);
    }
  });
}
