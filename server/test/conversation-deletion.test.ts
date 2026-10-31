import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, writeFile, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Store } from '../src/storage/store.js';
import { Coordinator } from '../src/domain/coordinator.js';
import { activeStatuses } from '../src/domain/types.js';
import { buildServer } from '../src/api/server.js';
import { FakeAdapter, until, testWorkspace } from './helpers.js';

const tables = ['interactions', 'reasoning_blocks', 'messages', 'events', 'conversation_permissions', 'conversation_approval', 'runs'];

test('deletion removes all Xon records and persists without touching unrelated files or conversations', async t => {
  const directory = await mkdtemp(join(tmpdir(), 'xon-delete-'));
  const path = join(directory, 'xon.sqlite');
  const marker = join(directory, 'native-history-and-project-file');
  await writeFile(marker, 'preserved');
  const store = new Store(path);
  t.after(async () => { store.close(); await rm(directory, { recursive: true, force: true }); });
  const conversation = store.createConversation('project', 'Delete');
  const keep = store.createConversation('project', 'Keep');
  store.setSession(conversation.id, 'native-session');
  const { run } = store.submit(conversation.id, 'r1', 'Question');
  store.record(conversation.id, run.id, { type: 'message.completed', payload: { messageId: 'm1', text: 'Answer' } });
  store.record(conversation.id, run.id, { type: 'reasoning.completed', payload: { messageId: 'm1', blockIndex: 0, text: 'Summary' } });
  store.saveInteraction({ id: 'i1', runId: run.id, conversationId: conversation.id, deviceId: 'phone', kind: 'approval', digest: 'a'.repeat(64), status: 'resolved', response: { allow: true }, expiresAt: new Date().toISOString(), toolName: 'Bash', toolUseId: 't1', input: {} });
  for (const device of ['phone', 'other']) {
    store.rememberPermission(conversation.id, device, { id: 'b'.repeat(64), label: 'Read', rules: [{ toolName: 'Read', ruleContent: '' }] });
    store.setApproval(conversation.id, device, 'assist', 0);
  }
  store.status(run.id, 'completed');
  for (const table of tables) assert.ok(Number(store.db.prepare(`SELECT count(*) AS n FROM ${table} WHERE conversationId=?`).get(conversation.id)!.n) > 0, table);
  store.deleteConversation(conversation.id);
  store.deleteConversation(conversation.id);
  for (const table of tables) assert.equal(store.db.prepare(`SELECT count(*) AS n FROM ${table} WHERE conversationId=?`).get(conversation.id)!.n, 0, table);
  assert.deepEqual(store.db.prepare('PRAGMA foreign_key_check').all(), []);
  assert.equal(store.conversation(keep.id).title, 'Keep');
  assert.equal(await readFile(marker, 'utf8'), 'preserved');
  const reopened = new Store(path);
  try { assert.throws(() => reopened.conversation(conversation.id), /conversation_not_found/); }
  finally { reopened.close(); }
});

test('every active status blocks deletion and a database error rolls back all removals', t => {
  const store = new Store(':memory:'); t.after(() => store.close());
  const conversation = store.createConversation('project', 'Protected');
  const { run } = store.submit(conversation.id, 'r1', 'Question');
  for (const status of activeStatuses) {
    store.status(run.id, status);
    assert.throws(() => store.deleteConversation(conversation.id), /conversation_busy/, status);
    assert.equal(store.snapshot(conversation.id).messages.length, 1);
  }
  store.status(run.id, 'completed');
  store.db.exec("CREATE TRIGGER deletion_failure BEFORE DELETE ON runs BEGIN SELECT RAISE(ABORT,'test_failure'); END");
  assert.throws(() => store.deleteConversation(conversation.id), /test_failure/);
  assert.equal(store.snapshot(conversation.id).messages.length, 1);
  assert.equal(store.snapshot(conversation.id).seq, 1);
  assert.equal(store.run(run.id).status, 'completed');
});

test('paired deletion is idempotent, validates IDs and never cancels a running task', async t => {
  const store = new Store(':memory:');
  const adapter = new FakeAdapter();
  const coordinator = new Coordinator(store, [{ id: 'project', name: 'Project', path: await testWorkspace(t) }], adapter);
  const app = await buildServer(coordinator);
  t.after(async () => { await app.close(); store.close(); });
  const phone = store.pair(store.newPairing().secret, 'Phone');
  const headers = { authorization: `Bearer ${phone.token}` };
  const current = store.createConversation('project', 'Running');
  const other = store.createConversation('project', 'Delete');
  assert.equal((await app.inject({ url: '/v1/host', headers })).json().capabilities.conversationDeletion, true);
  const { run } = coordinator.submit(current.id, 'active', 'Question', phone.deviceId);
  await until(() => adapter.calls.length === 1 && store.run(run.id).status === 'running');
  const request = { method: 'DELETE' as const, url: `/v1/conversations/${current.id}`, headers };
  assert.equal((await app.inject({ ...request, headers: {} })).statusCode, 401);
  assert.equal((await app.inject({ ...request, url: '/v1/conversations/invalid' })).statusCode, 400);
  assert.equal((await app.inject(request)).json().error, 'conversation_busy');
  assert.equal(store.run(run.id).status, 'running');
  const removeOther = { ...request, url: `/v1/conversations/${other.id}` };
  assert.equal((await app.inject(removeOther)).statusCode, 200);
  assert.equal((await app.inject(removeOther)).statusCode, 200);
  assert.equal((await app.inject({ url: `/v1/conversations/${other.id}/snapshot`, headers })).statusCode, 404);
  assert.equal((await app.inject({ url: '/v1/conversations', headers })).json().conversations.length, 1);
  adapter.finish({ cancelled: false });
  await until(() => store.run(run.id).status === 'completed');
  assert.equal((await app.inject(request)).statusCode, 200);
});
