import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Store } from '../src/storage/store.js';

test('request deduplication, conflicts, and the execution lock are atomic', t => {
  const store = new Store(':memory:'); t.after(() => store.close());
  const conversation = store.createConversation('project', 'Test');
  const first = store.submit(conversation.id, 'request-1', 'Change file');
  assert.equal(first.replayed, false);
  const replay = store.submit(conversation.id, 'request-1', 'Change file');
  assert.equal(replay.replayed, true);
  assert.equal(replay.run.id, first.run.id);
  assert.throws(() => store.submit(conversation.id, 'request-1', 'Different text'), /request_id_conflict/);
  assert.throws(() => store.submit(conversation.id, 'request-2', 'Other task'), /host_busy/);
  const snapshot = store.snapshot(conversation.id);
  assert.equal(snapshot.messages.length, 1);
  assert.equal(snapshot.runs.length, 1);
  assert.equal(snapshot.runs[0]!.fileChanges, null);
  assert.equal(snapshot.seq, 1);
});

test('complete messages replace streamed text; cursors replay only subsequent events', t => {
  const store = new Store(':memory:'); t.after(() => store.close());
  const conversation = store.createConversation('project', 'Test');
  const { run } = store.submit(conversation.id, 'r1', 'Hello');
  store.record(conversation.id, run.id, { type: 'message.delta', payload: { messageId: 'm1', text: 'Hel' } });
  store.record(conversation.id, run.id, { type: 'message.delta', payload: { messageId: 'm1', text: 'lo' } });
  const before = store.snapshot(conversation.id);
  assert.equal(before.messages[1]!.text, 'Hello');
  store.record(conversation.id, run.id, { type: 'message.completed', payload: { messageId: 'm1', text: 'Hello' } });
  assert.equal(store.snapshot(conversation.id).messages[1]!.text, 'Hello');
  const replay = store.events(conversation.id, before.seq);
  assert.equal(replay.length, 1);
  assert.equal(replay[0]!.seq, before.seq + 1);
});

test('restart recovery marks unfinished runs interrupted and never reruns them', t => {
  const store = new Store(':memory:'); t.after(() => store.close());
  const conversation = store.createConversation('project', 'Test');
  const { run } = store.submit(conversation.id, 'r1', 'Write');
  const events = store.recover();
  assert.equal(events.length, 1);
  assert.equal(events[0]!.type, 'run.interrupted');
  assert.equal(store.run(run.id).status, 'interrupted');
  assert.equal(store.recover().length, 0);
  assert.equal(store.submit(conversation.id, 'r1', 'Write').run.status, 'interrupted');
  assert.equal(store.snapshot(conversation.id).runs[0]!.endedAt, null);
});

test('snapshot timings come from durable run events, never completed reply segments', async t => {
  const root = await mkdtemp(join(tmpdir(), 'xon-timing-'));
  let store = new Store(join(root, 'state.sqlite'));
  t.after(async () => { store.close(); await rm(root, { recursive: true, force: true }); });
  const c = store.createConversation('project', 'Test');
  const { run } = store.submit(c.id, 'request', 'Question');
  const message = store.record(c.id, run.id, { type: 'message.completed', payload: { messageId: 'm1', text: 'More work to follow' } });
  const pending = store.snapshot(c.id).runs[0]!;
  assert.equal(pending.status, 'queued');
  assert.equal(pending.endedAt, null);
  assert.equal(pending.lastActivityAt, message.createdAt);
  assert.equal(pending.lastActivityType, 'message.completed');
  const end = store.transaction(() => {
    store.status(run.id, 'completed');
    return store.append(c.id, run.id, { type: 'run.completed', payload: {} });
  });
  // Interaction cleanup after completion must not change the finish time.
  store.append(c.id, run.id, { type: 'interaction.resolved', payload: { id: 'expired', status: 'expired' } });
  store.close();
  store = new Store(join(root, 'state.sqlite'));
  const snapshot = store.snapshot(c.id);
  assert.equal(snapshot.runs[0]!.endedAt, end.createdAt);
  assert.equal(snapshot.runs[0]!.createdAt, run.createdAt);
  assert.equal(snapshot.runs[0]!.status, 'completed');
  assert.ok(Date.parse(snapshot.serverTime) >= Date.parse(end.createdAt));
});

test('pairing is single use, expiring, and revocable; only digests persist', t => {
  const store = new Store(':memory:'); t.after(() => store.close());
  const replaced = store.newPairing();
  const pairing = store.newPairing();
  assert.equal(store.pairingStatus(replaced.secret, replaced.expiresAt), 'replaced');
  assert.equal(store.pairingStatus(pairing.secret, pairing.expiresAt), 'waiting');
  const device = store.pair(pairing.secret, 'Phone');
  assert.equal(store.pairingStatus(pairing.secret, pairing.expiresAt), 'paired');
  assert.equal(store.authenticate(device.token), device.deviceId);
  assert.throws(() => store.pair(pairing.secret, 'Other phone'), /invalid_pairing_secret/);
  assert.ok(!JSON.stringify(store.db.prepare('SELECT * FROM devices').all()).includes(device.token));
  store.revokeDevice(device.deviceId);
  assert.equal(store.authenticate(device.token), null);
  const expired = store.newPairing();
  store.db.prepare('UPDATE pairing SET expiresAt=?').run('2000-01-01T00:00:00.000Z');
  assert.throws(() => store.pair(expired.secret, 'Phone'), /invalid_pairing_secret/);
  assert.equal(store.pairingStatus(expired.secret, expired.expiresAt), 'expired');
  assert.equal(store.pairingStatus(pairing.secret, pairing.expiresAt), 'paired');
  assert.ok(!JSON.stringify(store.db.prepare('SELECT * FROM pairing_completions').all()).includes(pairing.secret));
});

test('recent conversations follow the most recent question rather than project or conversation creation', t => {
  const store = new Store(':memory:'); t.after(() => store.close());
  const a = store.createConversation('a', 'Old conversation');
  const b = store.createConversation('b', 'Newer conversation');
  store.db.prepare('UPDATE conversations SET createdAt=? WHERE id=?').run('2020-01-01', a.id);
  store.db.prepare('UPDATE conversations SET createdAt=? WHERE id=?').run('2021-01-01', b.id);
  assert.equal(store.conversations()[0]!.id, b.id);
  store.submit(a.id, 'new-question', 'Continue old conversation');
  assert.equal(store.conversations()[0]!.id, a.id);
});

test('conversation rules survive reopening and can be cleared without touching other devices', async t => {
  const root = await mkdtemp(join(tmpdir(), 'xon-rules-'));
  const path = join(root, 'store.sqlite');
  let store = new Store(path);
  t.after(async () => { store.close(); await rm(root, { recursive: true, force: true }); });
  const conversation = store.createConversation('project', 'Test');
  const rule = { id: 'a'.repeat(64), label: 'Bash(npm test *)', rules: [{ toolName: 'Bash', ruleContent: 'npm test *' }] };
  store.rememberPermission(conversation.id, 'phone', rule);
  store.rememberPermission(conversation.id, 'other-phone', rule);
  store.close();
  store = new Store(path);
  store.recover();
  assert.deepEqual(store.permissions(conversation.id, 'phone'), [rule]);
  store.clearPermissions(conversation.id, 'phone');
  assert.deepEqual(store.permissions(conversation.id, 'phone'), []);
  assert.deepEqual(store.permissions(conversation.id, 'other-phone'), [rule]);
});

test('approval preferences default to assist and are isolated, revision checked and persistent', async t => {
  const root = await mkdtemp(join(tmpdir(), 'xon-modes-store-'));
  const path = join(root, 'state.sqlite');
  let store = new Store(path);
  t.after(async () => { store.close(); await rm(root, { recursive: true, force: true }); });
  const c = store.createConversation('project', 'Test');
  assert.deepEqual(store.approval(c.id, 'phone'), { mode: 'assist', revision: 0 });
  store.setApproval(c.id, 'phone', 'full', 0);
  assert.throws(() => store.setApproval(c.id, 'phone', 'full', 0), /approval_mode_changed/);
  assert.deepEqual(store.approval(c.id, 'other'), { mode: 'assist', revision: 0 });
  store.close();
  store = new Store(path);
  assert.deepEqual(store.approval(c.id, 'phone'), { mode: 'full', revision: 1 });
  assert.deepEqual(store.approval(store.createConversation('project', 'New').id, 'phone'), { mode: 'assist', revision: 0 });
});

test('summary blocks persist separately from answers and remain available after reconnect and reopening', async t => {
  const root = await mkdtemp(join(tmpdir(), 'xon-thinking-store-'));
  const path = join(root, 'state.sqlite');
  let store = new Store(path);
  t.after(async () => { store.close(); await rm(root, { recursive: true, force: true }); });
  const c = store.createConversation('project', 'Test');
  const { run } = store.submit(c.id, 'request', 'Question');
  store.record(c.id, run.id, { type: 'reasoning.delta', payload: { messageId: 'm1', blockIndex: 0, text: '部分' } });
  const cursor = store.snapshot(c.id).seq;
  store.record(c.id, run.id, { type: 'reasoning.completed', payload: { messageId: 'm1', blockIndex: 0, text: '完整摘要' } });
  store.record(c.id, run.id, { type: 'message.completed', payload: { messageId: 'm1', text: '答复' } });
  store.close();
  store = new Store(path);
  const snapshot = store.snapshot(c.id);
  assert.equal(snapshot.reasoning[0]!.text, '完整摘要');
  assert.equal(snapshot.reasoning[0]!.complete, 1);
  assert.deepEqual(snapshot.messages.map(m => m.text), ['Question', '答复']);
  assert.deepEqual(store.events(c.id, cursor).map(e => e.type), ['reasoning.completed', 'message.completed']);
});
