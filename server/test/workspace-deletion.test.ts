import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdir, writeFile, readFile, stat, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { Store } from '../src/storage/store.js';
import { Coordinator } from '../src/domain/coordinator.js';
import { WorkspaceRegistry } from '../src/workspaces.js';
import { loadConfig, type Config } from '../src/config.js';
import { buildServer } from '../src/api/server.js';
import { FakeAdapter, testWorkspace } from './helpers.js';

async function fixture(t: test.TestContext) {
  const root = await testWorkspace(t), configFile = join(root, 'config.json');
  for (const id of ['p1', 'p2']) { await mkdir(join(root, id)); await writeFile(join(root, id, 'keep.txt'), `original-${id}`); }
  const config: Config = { host: '127.0.0.1', port: 8765, claudeBinary: '/usr/bin/claude', dataDir: root, tls: { key: '/test.key', cert: '/test.crt' }, workspaces: ['p1', 'p2'].map(id => ({ id, name: id, path: join(root, id) })) };
  await writeFile(configFile, JSON.stringify(config));
  const store = new Store(join(root, 'db.sqlite')), registry = new WorkspaceRegistry(configFile, config.workspaces);
  const coordinator = new Coordinator(store, config.workspaces, new FakeAdapter());
  const app = await buildServer(coordinator, undefined, undefined, registry);
  const device = store.pair(store.newPairing().secret, 'Test');
  t.after(async () => { await app.close(); store.close(); });
  return { root, configFile, config, store, registry, coordinator, app, headers: { authorization: `Bearer ${device.token}` } };
}

test('paired project deletion removes only its Xon records, preserves files and survives restart/retry', async t => {
  const f = await fixture(t);
  const c = f.store.createConversation('p1', 'Delete'), second = f.store.createConversation('p1', 'Delete too'), other = f.store.createConversation('p2', 'Keep');
  const run = f.store.submit(c.id, 'r1', 'Test').run; f.store.status(run.id, 'completed');
  f.store.record(c.id, run.id, { type: 'reasoning.completed', payload: { messageId: 'm', blockIndex: 0, text: 'Public' } });
  assert.equal((await f.app.inject({ method: 'DELETE', url: '/v1/workspaces/p1' })).statusCode, 401);
  const response = await f.app.inject({ method: 'DELETE', url: '/v1/workspaces/p1', headers: f.headers });
  assert.equal(response.statusCode, 200); assert.deepEqual(new Set(response.json().conversationIds), new Set([c.id, second.id]));
  assert.throws(() => f.store.conversation(c.id), /conversation_not_found/); assert.equal(f.store.conversation(other.id).title, 'Keep');
  for (const table of ['runs', 'messages', 'events', 'reasoning_blocks', 'interactions', 'conversation_permissions', 'conversation_approval']) {
    assert.equal(f.store.db.prepare(`SELECT count(*) AS n FROM ${table} WHERE conversationId=?`).get(c.id)!.n, 0);
  }
  assert.equal(await readFile(join(f.root, 'p1', 'keep.txt'), 'utf8'), 'original-p1');
  assert.equal((await stat(join(f.root, 'p1'))).isDirectory(), true);
  assert.deepEqual((await loadConfig(f.configFile)).workspaces.map(w => w.id), ['p2']);
  assert.equal((await f.app.inject({ method: 'DELETE', url: '/v1/workspaces/p1', headers: f.headers })).statusCode, 200);
  assert.equal(f.coordinator.workspaces.length, 1);
  await assert.rejects(f.registry.add({ id: 'p1', name: 'Old request', path: join(f.root, 'p1'), create: false }), { code: 'workspace_deleted' });
  await f.registry.add({ id: 'new-id', name: 'Register again', path: join(f.root, 'p1'), create: false });
  assert.equal(f.coordinator.workspace('new-id').path, join(f.root, 'p1'));
});

test('all active statuses block project deletion before config changes, and new work is blocked during async removal', async t => {
  const f = await fixture(t), c = f.store.createConversation('p1', 'Busy');
  const run = f.store.submit(c.id, 'r', 'Wait').run;
  for (const status of ['queued', 'starting', 'running', 'waiting_approval', 'waiting_input', 'cancelling'] as const) {
    f.store.status(run.id, status);
    assert.equal((await f.app.inject({ method: 'DELETE', url: '/v1/workspaces/p1', headers: f.headers })).statusCode, 409);
    assert.equal((await loadConfig(f.configFile)).workspaces.length, 2);
  }
  f.store.status(run.id, 'completed');
  let release!: () => void;
  const gate = new Promise<void>(r => { release = r; }), original = f.registry.remove.bind(f.registry);
  f.registry.remove = async (id, cleanup) => { await gate; return original(id, cleanup); };
  const removal = f.coordinator.deleteWorkspace('p1', f.registry);
  assert.throws(() => f.coordinator.workspace('p1'), { code: 'workspace_busy' });
  const create = await f.app.inject({ method: 'POST', url: '/v1/conversations', headers: f.headers, payload: { workspaceId: 'p1', title: 'Race' } });
  assert.equal(create.statusCode, 409);
  release(); await removal;
});

test('DB cleanup failure keeps a durable deletion journal and startup recovery finishes only the intended project', async t => {
  const f = await fixture(t), c = f.store.createConversation('p1', 'Delete'), other = f.store.createConversation('p2', 'Keep');
  f.store.db.exec("CREATE TRIGGER fail_project_delete BEFORE DELETE ON conversations BEGIN SELECT RAISE(ABORT,'test failure'); END;");
  await assert.rejects(f.coordinator.deleteWorkspace('p1', f.registry));
  let saved = await loadConfig(f.configFile);
  assert.deepEqual(saved.pendingWorkspaceDeletions, ['p1']); assert.deepEqual(saved.workspaces.map(w => w.id), ['p2']);
  assert.equal(f.store.conversation(c.id).id, c.id);
  f.store.db.exec('DROP TRIGGER fail_project_delete');
  const restarted = new WorkspaceRegistry(f.configFile, saved.workspaces);
  await restarted.finishPendingDeletions(id => f.store.deleteWorkspaceConversations(id));
  assert.throws(() => f.store.conversation(c.id)); assert.equal(f.store.conversation(other.id).id, other.id);
  saved = await loadConfig(f.configFile); assert.deepEqual(saved.pendingWorkspaceDeletions, []);
  assert.equal(await readFile(join(f.root, 'p1', 'keep.txt'), 'utf8'), 'original-p1');
});

test('removing a registration does not require its folder to still exist', async t => {
  const f = await fixture(t); await rm(join(f.root, 'p1'), { recursive: true });
  assert.equal((await f.app.inject({ method: 'DELETE', url: '/v1/workspaces/p1', headers: f.headers })).statusCode, 200);
  assert.deepEqual((await loadConfig(f.configFile)).workspaces.map(w => w.id), ['p2']);
});
