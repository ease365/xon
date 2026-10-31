import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdir, writeFile, rm, symlink, rename, chmod } from 'node:fs/promises';
import { join } from 'node:path';
import { captureFiles, compareFiles } from '../src/domain/file-changes.js';
import { Store } from '../src/storage/store.js';
import { Coordinator } from '../src/domain/coordinator.js';
import { FakeAdapter, testWorkspace, until } from './helpers.js';

test('non-Git before/after detects files written by any tool and excludes unchanged prior changes', async t => {
  const root = await testWorkspace(t);
  await writeFile(join(root, 'already-dirty.txt'), 'existing user work');
  await writeFile(join(root, 'changed.txt'), 'before');
  await writeFile(join(root, 'removed.txt'), 'remove');
  await mkdir(join(root, 'node_modules'));
  await writeFile(join(root, 'node_modules', 'package.js'), 'cache');
  const before = await captureFiles(root);
  await writeFile(join(root, 'changed.txt'), 'changed in this run');
  await rm(join(root, 'removed.txt'));
  await mkdir(join(root, 'nested'));
  await writeFile(join(root, 'nested', '新增.txt'), 'new');
  await writeFile(join(root, 'node_modules', 'package.js'), 'ignored rebuild');
  const result = compareFiles(before, await captureFiles(root));
  assert.equal(result.state, 'available');
  assert.deepEqual(result.files.map(f => `${f.kind}:${f.path}`).sort(), ['added:nested/新增.txt', 'deleted:removed.txt', 'modified:changed.txt'].sort());
  assert.deepEqual([result.total, result.added, result.modified, result.deleted], [3, 1, 1, 1]);
  assert.ok(!JSON.stringify(result).includes('existing user work'));
});

test('metadata records permissions and link replacement without following external targets', async t => {
  const root = await testWorkspace(t), outside = await testWorkspace(t);
  await writeFile(join(outside, 'private'), 'not opened by capture');
  await symlink(outside, join(root, 'linked-directory'));
  await writeFile(join(root, 'script'), 'code');
  const before = await captureFiles(root);
  await writeFile(join(outside, 'private'), 'outside changes are outside scope');
  await chmod(join(root, 'script'), 0o700);
  const result = compareFiles(before, await captureFiles(root));
  assert.deepEqual(result.files, [{ path: 'script', kind: 'modified' }]);
  assert.equal(before.files.has('linked-directory/private'), false);
  await rename(join(root, 'script'), join(root, 'new-name'));
  const renamed = compareFiles(before, await captureFiles(root));
  assert.equal(renamed.deleted, 1);
  assert.equal(renamed.added, 1);
});

test('limits are explicit and incomplete scans never fabricate added/deleted files or a clean result', async t => {
  const root = await testWorkspace(t);
  await writeFile(join(root, 'one'), 'one');
  await writeFile(join(root, 'two'), 'two');
  const full = await captureFiles(root);
  const limited = await captureFiles(root, { maxFiles: 1, maxMs: 2000 });
  assert.equal(limited.complete, false);
  assert.equal(compareFiles(full, limited).state, 'partial');
  assert.equal(compareFiles(full, limited).deleted, 0);
  assert.equal(compareFiles(limited, full).added, 0);
  assert.equal(compareFiles(full, await captureFiles(root, { maxFiles: 10, maxMs: 0 })).state, 'unavailable');
  assert.equal(compareFiles(full, await captureFiles(join(root, 'missing'))).state, 'unavailable');
  const many = compareFiles({ files: new Map(), complete: true }, full, 1);
  assert.equal(many.total, 2);
  assert.equal(many.files.length, 1);
  assert.equal(many.truncated, true);
});

test('per-run results persist before completion and survive reopening, including cancellation', async t => {
  const root = await testWorkspace(t), state = await testWorkspace(t);
  const db = join(state, 'test.sqlite');
  let store = new Store(db);
  const adapter = new FakeAdapter();
  const coordinator = new Coordinator(store, [{ id: 'p', name: 'P', path: root }], adapter);
  t.after(async () => { if (store === coordinator.store) await coordinator.shutdown(); store.close(); });
  const c = store.createConversation('p', 'Test');
  const first = coordinator.submit(c.id, 'one', 'Edit', 'phone').run;
  await until(() => store.run(first.id).status === 'running');
  await writeFile(join(root, 'new.txt'), 'new');
  adapter.finish({ cancelled: false });
  await until(() => store.run(first.id).status === 'completed');
  assert.equal(store.events(c.id, 0).at(-2)!.type, 'files.summary');
  const second = coordinator.submit(c.id, 'two', 'Edit more', 'phone').run;
  await until(() => store.run(second.id).status === 'running');
  await writeFile(join(root, 'new.txt'), 'modified');
  coordinator.cancel(second.id);
  await until(() => store.run(second.id).status === 'cancelled');
  assert.deepEqual(store.snapshot(c.id).runs.map(r => r.fileChanges!.files), [
    [{ path: 'new.txt', kind: 'added' }], [{ path: 'new.txt', kind: 'modified' }],
  ]);
  await coordinator.shutdown();
  store.close(); store = new Store(db);
  assert.equal(store.snapshot(c.id).runs[1]!.fileChanges!.modified, 1);
  assert.equal(store.snapshot(c.id).runs[0]!.fileChanges!.added, 1);
});

test('a failed CLI run retains file changes made before failure', async t => {
  const root = await testWorkspace(t);
  const store = new Store(':memory:');
  class FailingAdapter extends FakeAdapter {
    override async start(...args: Parameters<FakeAdapter['start']>) {
      const handle = await super.start(...args);
      return { ...handle, done: handle.done.then(() => { throw new Error('claude_run_failed'); }) };
    }
  }
  const adapter = new FailingAdapter();
  const coordinator = new Coordinator(store, [{ id: 'p', name: 'P', path: root }], adapter);
  t.after(async () => { await coordinator.shutdown(); store.close(); });
  const c = store.createConversation('p', 'Test');
  const { run } = coordinator.submit(c.id, 'failed', 'Edit', 'phone');
  await until(() => store.run(run.id).status === 'running');
  await writeFile(join(root, 'partial.txt'), 'written before the failure');
  adapter.finish({ cancelled: false });
  await until(() => store.run(run.id).status === 'failed');
  assert.equal(store.run(run.id).error, 'claude_run_failed');
  assert.deepEqual(store.snapshot(c.id).runs[0]!.fileChanges!.files, [{ path: 'partial.txt', kind: 'added' }]);
});
