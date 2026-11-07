import test from 'node:test';
import assert from 'node:assert/strict';
import { chmod, mkdir, rename, rm, symlink, writeFile } from 'node:fs/promises';
import { execFileSync } from 'node:child_process';
import { join } from 'node:path';
import { captureFiles, compareFiles } from '../src/domain/file-changes.js';
import { buildFileDiffs, captureDiffBaseline } from '../src/domain/file-diffs.js';
import { ignoredProjectPaths, openProjectRoot, readProjectText } from '../src/domain/project-text.js';
import { Store } from '../src/storage/store.js';
import { Coordinator } from '../src/domain/coordinator.js';
import { buildServer } from '../src/api/server.js';
import { FakeAdapter, testWorkspace, until } from './helpers.js';

const linux = { skip: process.platform !== 'linux' };

test('Git ignore decisions use the active project path and preserve unusual names', async t => {
  const root = await testWorkspace(t);
  execFileSync('git', ['init', '-q', root]);
  const sub = join(root, 'sub');
  await mkdir(sub);
  await writeFile(join(root, '.gitignore'), '/sub/private folder/\n*.local\n');
  assert.deepEqual(
    await ignoredProjectPaths(sub, ['private folder/file.txt', 'test.local', 'ok.txt'], AbortSignal.timeout(2000)),
    new Set(['private folder/file.txt', 'test.local']),
  );
});

test('an opted-in non-Git run retains the net content diff through failure and cancellation', linux, async t => {
  const root = await testWorkspace(t);
  await writeFile(join(root, 'already-dirty.txt'), 'existing user work\n');
  await writeFile(join(root, 'changed.txt'), 'context\nunsaved-before\nend\n');
  await writeFile(join(root, 'removed.txt'), 'removed line\n');
  class FailingFirstAdapter extends FakeAdapter {
    override async start(...args: Parameters<FakeAdapter['start']>) {
      const handle = await super.start(...args);
      return this.calls.length === 1
        ? { ...handle, done: handle.done.then(() => { throw new Error('claude_run_failed'); }) }
        : handle;
    }
  }
  const store = new Store(':memory:');
  const adapter = new FailingFirstAdapter();
  const coordinator = new Coordinator(store, [{ id: 'p', name: 'P', path: root, fileDiff: true }], adapter);
  t.after(async () => { await coordinator.shutdown(); store.close(); });
  const conversation = store.createConversation('p', 'Test');
  const first = coordinator.submit(conversation.id, 'one', 'Edit', 'phone').run;
  await until(() => store.run(first.id).status === 'running');
  execFileSync('sh', ['-c', 'printf "temporary\\n" > changed.txt; printf "context\\nafter\\nend\\n" > changed.txt'], { cwd: root });
  await writeFile(join(root, 'new.txt'), 'new line\n');
  await rm(join(root, 'removed.txt'));
  adapter.finish({ cancelled: false });
  await until(() => store.run(first.id).status === 'failed');
  const changes = store.snapshot(conversation.id).runs[0]!.fileChanges!;
  assert.deepEqual(changes.files.map(f => [f.path, f.diff]), [
    ['changed.txt', { state: 'available', added: 1, deleted: 1 }],
    ['new.txt', { state: 'available', added: 1, deleted: 0 }],
    ['removed.txt', { state: 'available', added: 0, deleted: 1 }],
  ]);
  const get = (runId: string, index: number) => store.fileDiffs.get(conversation.id, runId, index, 'phone').patch;
  assert.match(get(first.id, 0), / context\n-unsaved-before\n\+after\n end\n/);
  assert.doesNotMatch(get(first.id, 0), /temporary/);
  assert.match(get(first.id, 1), /^--- \/dev\/null\n/);
  assert.match(get(first.id, 2), /\n\+\+\+ \/dev\/null\n/);
  assert.equal(store.events(conversation.id, 0).at(-2)!.type, 'files.summary');
  assert.equal(store.run(first.id).error, 'claude_run_failed');

  const second = coordinator.submit(conversation.id, 'two', 'Edit again', 'phone').run;
  await until(() => store.run(second.id).status === 'running');
  await writeFile(join(root, 'new.txt'), 'latest line\n');
  coordinator.cancel(second.id);
  await until(() => store.run(second.id).status === 'cancelled');
  assert.match(get(second.id, 0), /-new line\n\+latest line\n/);
});

test('only safe in-budget text yields a patch and missing baselines stay explicit', linux, async t => {
  const root = await testWorkspace(t), outside = await testWorkspace(t);
  execFileSync('git', ['init', '-q', root]);
  await writeFile(join(root, '.gitignore'), 'ignored.txt\n');
  await mkdir(join(root, 'nested'));
  await writeFile(join(outside, 'source'), 'external content');
  for (const name of ['.env', 'runtime.env', 'key.pem', 'data.sqlite-wal', 'ignored.txt', 'nested/source', 'mode.txt', 'missing.txt']) {
    await writeFile(join(root, name), 'before');
  }
  await writeFile(join(root, 'secret-in-code.ts'), 'const apiKey = "example_only_abcdef";');
  await writeFile(join(root, 'large.txt'), 'x'.repeat(256 * 1024 + 1));
  await writeFile(join(root, 'patch-too-large.txt'), 'x'.repeat(129 * 1024));
  await writeFile(join(root, 'binary.txt'), Buffer.from([0, 255]));
  const before = await captureFiles(root);
  const base = await captureDiffBaseline(root, before, new AbortController().signal);
  assert.ok(base.files.delete('missing.txt'));
  for (const name of ['.env', 'runtime.env', 'key.pem', 'data.sqlite-wal', 'ignored.txt', 'secret-in-code.ts', 'large.txt', 'binary.txt', 'missing.txt', 'patch-too-large.txt']) {
    await writeFile(join(root, name), 'after');
  }
  await chmod(join(root, 'mode.txt'), 0o700);
  const after = await captureFiles(root);
  // Swap the ancestor after the scan. A leaf-only no-follow open would resolve outside the workspace.
  await rename(join(root, 'nested'), join(root, 'moved'));
  await symlink(outside, join(root, 'nested'));
  const directory = (await openProjectRoot(root))!;
  try {
    assert.equal(await readProjectText(directory, 'nested/source', after.files.get('nested/source')!, 1024), 'unreadable');
  } finally { await directory.close(); }
  const changes = compareFiles(before, after);
  const patches = await buildFileDiffs(root, base, after, changes);
  assert.deepEqual(patches, []);
  assert.deepEqual(Object.fromEntries(changes.files.map(f => [f.path, f.diff?.state])), {
    '.env': 'excluded', 'runtime.env': 'excluded', 'key.pem': 'excluded', 'data.sqlite-wal': 'excluded',
    'ignored.txt': 'excluded', 'secret-in-code.ts': 'excluded', 'large.txt': 'limit', 'patch-too-large.txt': 'limit',
    'binary.txt': 'binary', 'missing.txt': 'missing_baseline', 'mode.txt': 'unchanged',
  });
  const limited = await captureFiles(root, { maxFiles: 1, maxMs: 2000 });
  const partial = compareFiles(before, limited);
  await buildFileDiffs(root, base, limited, partial);
  assert.equal(partial.state, 'partial');
  assert.deepEqual([partial.added, partial.deleted], [0, 0]);
});

test('patch is device- and run-scoped, omitted from sync and trace, survives restart and expires', async t => {
  const root = await testWorkspace(t);
  const path = join(root, 'state.sqlite');
  let store = new Store(path);
  const phone = store.pair(store.newPairing().secret, 'Phone');
  const other = store.pair(store.newPairing().secret, 'Other');
  const conversation = store.createConversation('p', 'Demo');
  const unrelated = store.createConversation('p', 'Other');
  const { run } = store.submit(conversation.id, 'one', 'Edit');
  const patch = '--- a/file\n+++ b/file\n@@ -1 +1 @@\n-old-fixture\n+new-fixture\n';
  store.recordFileChanges(run, phone.deviceId, {
    state: 'available', method: 'metadata', total: 1, added: 0, deleted: 0, modified: 1, truncated: false,
    files: [{ path: 'file', kind: 'modified', diff: { state: 'available', added: 1, deleted: 1 } }],
  }, [{ fileIndex: 0, patch }]);
  store.status(run.id, 'completed');
  store.close();
  store = new Store(path);
  const coordinator = new Coordinator(store, [{ id: 'p', name: 'P', path: root }], new FakeAdapter());
  const app = await buildServer(coordinator);
  t.after(async () => { await app.close(); store.close(); });
  const prefix = `/v1/conversations/${conversation.id}`;
  const url = `${prefix}/runs/${run.id}/file-diffs/0`;
  const headers = { authorization: `Bearer ${phone.token}` };
  const otherHeaders = { authorization: `Bearer ${other.token}` };
  assert.equal((await app.inject(url)).statusCode, 401);
  assert.equal((await app.inject({ url, headers: otherHeaders })).statusCode, 404);
  assert.equal((await app.inject({ url: url.replace(conversation.id, unrelated.id), headers })).statusCode, 404);
  assert.equal((await app.inject({ url: url.replace(/\/0$/, '/200'), headers })).statusCode, 400);
  const reply = await app.inject({ url, headers });
  assert.equal(reply.headers['cache-control'], 'no-store');
  assert.deepEqual(reply.json(), { patch });
  for (const url of [`${prefix}/snapshot`, `${prefix}/events`, `/v1/traces?sessionId=${conversation.id}&traceId=${run.id}`]) {
    const response = await app.inject({ url, headers });
    assert.equal(response.statusCode, 200);
    assert.match(response.body, /"diff":\{"state":"available","added":1,"deleted":1\}/);
    assert.doesNotMatch(response.body, /new-fixture|"patch":/);
  }
  store.db.prepare('UPDATE run_file_diffs SET expiresAt=0').run();
  assert.equal((await app.inject({ url, headers })).statusCode, 410);
  store.fileDiffs.prune();
  assert.equal(store.db.prepare('SELECT patch FROM run_file_diffs').get()?.patch, null);
  assert.equal((await app.inject({ url, headers })).json().error, 'file_diff_expired');
  store.deleteWorkspaceConversations('p');
  assert.equal(store.db.prepare('SELECT COUNT(*) AS count FROM run_file_diffs').get()?.count, 0);
});
