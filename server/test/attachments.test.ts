import { schemaVersion } from '../src/storage/migrations.js';
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { existsSync, readFileSync, unlinkSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { Store } from '../src/storage/store.js';
import { Coordinator } from '../src/domain/coordinator.js';
import { buildServer } from '../src/api/server.js';
import { attachmentLimit } from '../src/storage/attachments.js';
import { FakeAdapter, testWorkspace, until } from './helpers.js';

test('attachment upload is authenticated, conversation scoped, bounded, and idempotent', async t => {
  const store = new Store(':memory:');
  const coordinator = new Coordinator(store, [{ id: 'p', name: 'P', path: await testWorkspace(t) }], new FakeAdapter());
  const app = await buildServer(coordinator);
  t.after(async () => { await app.close(); store.close(); });
  const headers = { authorization: `Bearer ${store.pair(store.newPairing().secret, 'Phone').token}` };
  const c = store.createConversation('p', 'Files'), other = store.createConversation('p', 'Other');
  const id = randomUUID(), url = `/v1/conversations/${c.id}/attachments/${id}`;
  const payload = { name: '说明.txt', mediaType: 'text/plain', base64: Buffer.from('用户选中的文件').toString('base64') };
  assert.equal((await app.inject({ method: 'PUT', url, payload })).statusCode, 401);
  const first = await app.inject({ method: 'PUT', url, payload, headers });
  assert.equal(first.statusCode, 200);
  assert.equal(readFileSync(first.json().path).toString(), '用户选中的文件');
  assert.deepEqual((await app.inject({ method: 'PUT', url, payload, headers })).json(), first.json());
  assert.equal((await app.inject({ method: 'PUT', url, payload: { ...payload, base64: 'b3RoZXI=' }, headers })).statusCode, 409);
  assert.equal((await app.inject({ method: 'PUT', url: `/v1/conversations/${other.id}/attachments/${id}`, payload, headers })).statusCode, 409);
  for (const name of ['../secret', '..', 'x\\y', 'x\ny']) {
    assert.equal((await app.inject({ method: 'PUT', url: `/v1/conversations/${c.id}/attachments/${randomUUID()}`, payload: { ...payload, name }, headers })).statusCode, 400);
  }
  for (const base64 of ['', '!!!', 'a===', 'eA==extra']) {
    assert.equal((await app.inject({ method: 'PUT', url, payload: { ...payload, base64 }, headers })).statusCode, 400);
  }
  const oversize = Buffer.alloc(attachmentLimit + 1).toString('base64');
  assert.equal((await app.inject({ method: 'PUT', url, payload: { ...payload, base64: oversize }, headers })).statusCode, 413);
  assert.throws(() => store.attachments.resolve(other.id, [id]), /attachment_not_found/);
  assert.throws(() => store.attachments.resolve(c.id, [id, id]), /invalid_attachment/);
});

test('attachment-only turns reach the adapter; replay and reconnect retain metadata without duplicating runs', async t => {
  const store = new Store(':memory:');
  const adapter = new FakeAdapter();
  const coordinator = new Coordinator(store, [{ id: 'p', name: 'P', path: await testWorkspace(t) }], adapter);
  const app = await buildServer(coordinator);
  t.after(async () => { await app.close(); store.close(); });
  const device = store.pair(store.newPairing().secret, 'Phone');
  const headers = { authorization: `Bearer ${device.token}` };
  const c = store.createConversation('p', 'Files');
  const id = randomUUID();
  const attachment = store.attachments.put(c.id, id, 'photo.jpg', 'image/jpeg', 'aGVsbG8=');
  const payload = { clientRequestId: 'one', text: '', attachmentIds: [id] };
  const url = `/v1/conversations/${c.id}/runs`;
  const first = await app.inject({ method: 'POST', url, headers, payload });
  assert.equal(first.statusCode, 202);
  assert.equal((await app.inject({ method: 'POST', url, headers, payload })).statusCode, 200);
  await until(() => adapter.calls.length === 1);
  assert.ok(adapter.calls[0]!.prompt.includes(attachment.path));
  assert.ok(adapter.calls[0]!.prompt.includes('photo.jpg'));
  assert.equal(store.run(first.json().run.id).prompt, '');
  const snapshot = (await app.inject({ url: `/v1/conversations/${c.id}/snapshot`, headers })).json();
  assert.deepEqual(snapshot.messages[0].attachments, [attachment]);
  assert.deepEqual(snapshot.runs[0].attachments, [attachment]);
  const secondId = randomUUID();
  store.attachments.put(c.id, secondId, 'other.txt', 'text/plain', 'b3RoZXI=');
  assert.equal((await app.inject({ method: 'POST', url, headers, payload: { ...payload, attachmentIds: [secondId] } })).statusCode, 409);
  assert.equal((await app.inject({ method: 'POST', url, headers, payload: { clientRequestId: 'empty', text: '' } })).statusCode, 400);
  adapter.finish({ cancelled: false });
  await until(() => store.run(first.json().run.id).status === 'completed');
  unlinkSync(attachment.path);
  assert.equal((await app.inject({ method: 'POST', url, headers, payload })).statusCode, 200);
});

test('attachment migration, restart, missing files, and conversation deletion preserve workspace originals', async t => {
  const root = await testWorkspace(t), path = join(root, 'db.sqlite');
  const original = join(root, 'workspace-original.txt');
  writeFileSync(original, 'original');
  let store = new Store(path);
  const c = store.createConversation('p', 'Keep');
  const id = randomUUID();
  const attachment = store.attachments.put(c.id, id, 'original.txt', 'text/plain', 'aGVsbG8=');
  const run = store.submit(c.id, 'one', 'Question', undefined, 'ask', undefined, [attachment]).run;
  store.status(run.id, 'completed');
  store.close(); store = new Store(path);
  assert.deepEqual(store.run(run.id).attachments, [attachment]);
  assert.deepEqual(store.snapshot(c.id).messages[0]!.attachments, [attachment]);
  assert.equal(existsSync(attachment.path), true);
  unlinkSync(attachment.path);
  assert.throws(() => store.attachments.resolve(c.id, [id]), /attachment_unavailable/);
  writeFileSync(attachment.path, 'hello');
  store.deleteConversation(c.id);
  assert.equal(existsSync(attachment.path), false);
  assert.equal(readFileSync(original, 'utf8'), 'original');
  assert.equal(store.db.prepare('SELECT count(*) AS n FROM attachments').get()!.n, 0);
  // Simulate the pre-attachment schema, with existing text history.
  const old = store.createConversation('p', 'Old');
  const previous = store.submit(old.id, 'old', 'Original text').run;
  store.db.exec('DROP TABLE attachments; ALTER TABLE runs DROP COLUMN attachments; PRAGMA user_version=6');
  store.close(); store = new Store(path);
  assert.equal(store.run(previous.id).prompt, 'Original text');
  assert.deepEqual(store.run(previous.id).attachments, []);
  assert.equal(store.db.prepare('PRAGMA user_version').get()!.user_version, schemaVersion);
  store.close();
});
