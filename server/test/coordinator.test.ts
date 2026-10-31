import test from 'node:test';
import assert from 'node:assert/strict';
import { Coordinator } from '../src/domain/coordinator.js';
import { Store } from '../src/storage/store.js';
import type { Interaction } from '../src/domain/types.js';
import { FakeAdapter, until, testWorkspace } from './helpers.js';

async function fixture(t: { after(fn: () => Promise<void>): void }, timeout = 1000) {
  const store = new Store(':memory:');
  const adapter = new FakeAdapter();
  const coordinator = new Coordinator(store, [{ id: 'project', name: 'Project', path: await testWorkspace(t) }], adapter, timeout);
  const conversation = store.createConversation('project', 'Test');
  const { run } = coordinator.submit(conversation.id, 'r1', 'Do a task', 'phone');
  t.after(async () => { await coordinator.shutdown(); store.close(); });
  await until(() => store.run(run.id).status === 'running');
  return { store, adapter, coordinator, conversation, run };
}

test('an active run survives client resubmission and binds a precise native session', async t => {
  const { store, adapter, coordinator, conversation, run } = await fixture(t);
  assert.equal(coordinator.submit(conversation.id, 'r1', 'Do a task', 'phone').run.id, run.id);
  assert.equal(adapter.calls.length, 1);
  adapter.emit({ type: 'session.bound', payload: { sessionId: 'native-session' } });
  adapter.finish({ cancelled: false });
  await until(() => store.run(run.id).status === 'completed');
  assert.equal(store.conversation(conversation.id).providerSessionId, 'native-session');
  const next = coordinator.submit(conversation.id, 'r2', 'Continue', 'phone');
  await until(() => adapter.calls.length === 2);
  assert.equal(adapter.calls[1]!.sessionId, 'native-session');
  coordinator.cancel(next.run.id);
});

test('approvals bind device and digest, are idempotent, and resolve only once', async t => {
  const { store, adapter, coordinator, conversation } = await fixture(t);
  const answer = adapter.ask({ toolUseId: 'tool-1', toolName: 'Bash', input: { command: 'npm test' } });
  const interaction = store.snapshot(conversation.id).interactions[0]!;
  assert.throws(() => coordinator.respond(interaction.id, interaction.digest, { allow: true }, 'different-phone'), /device_mismatch/);
  assert.throws(() => coordinator.respond(interaction.id, 'bad', { allow: true }, 'phone'), /digest_mismatch/);
  const first = coordinator.respond(interaction.id, interaction.digest, { allow: true }, 'phone');
  assert.equal(first.status, 'resolved');
  assert.deepEqual(await answer, { allow: true });
  assert.equal(coordinator.respond(interaction.id, interaction.digest, { allow: true }, 'phone').status, 'resolved');
  assert.throws(() => coordinator.respond(interaction.id, interaction.digest, { allow: false }, 'phone'), /interaction_expired/);
});

test('questions require answers, and cancellation rejects pending interactions', async t => {
  const { store, adapter, coordinator, conversation, run } = await fixture(t);
  const answer = adapter.ask({ toolUseId: 'question-1', toolName: 'AskUserQuestion', input: { questions: [{ question: 'Color?', options: [{ label: 'Red' }, { label: 'Blue' }] }] } });
  const interaction = store.snapshot(conversation.id).interactions[0]!;
  assert.equal(store.run(run.id).status, 'waiting_input');
  assert.throws(() => coordinator.respond(interaction.id, interaction.digest, { allow: true }, 'phone'), /invalid_answers/);
  coordinator.cancel(run.id);
  assert.deepEqual(await answer, { allow: false });
  await until(() => store.run(run.id).status === 'cancelled');
  assert.throws(() => coordinator.respond(interaction.id, interaction.digest, { allow: true, answers: { 'Color?': 'Blue' } }, 'phone'), /interaction_expired/);
});

test('a successful mode acknowledgement preserves the native fallback in response and snapshot', async t => {
  const { adapter, coordinator, conversation } = await fixture(t);
  adapter.modeFallback = 'ask';
  const result = await coordinator.setApprovalMode(conversation.id, 'phone', 'assist', 0);
  assert.equal(result.mode, 'assist');
  assert.equal(result.effectiveMode, 'ask');
  assert.equal(coordinator.snapshot(conversation.id, 'phone').approval.effectiveMode, 'ask');
});

test('an unattended approval times out with a denial', async t => {
  const { store, adapter, conversation } = await fixture(t, 15);
  const answer = await adapter.ask({ toolUseId: 'tool-1', toolName: 'Write', input: { file_path: '/tmp/example' } });
  assert.deepEqual(answer, { allow: false });
  const interaction: Interaction = store.snapshot(conversation.id).interactions[0]!;
  assert.equal(interaction.status, 'expired');
});

test('streamed text is coalesced before durable writes and fully flushed before the run ends', async t => {
  const { store, adapter, conversation, run } = await fixture(t);
  for (let i = 0; i < 600; i++) adapter.emit({ type: 'message.delta', payload: { messageId: 'm1', text: '好' } });
  assert.equal(store.snapshot(conversation.id).messages.filter(m => m.role === 'assistant').length, 0);
  await until(() => store.snapshot(conversation.id).messages.some(m => m.role === 'assistant'));
  const deltas = store.events(conversation.id, 0).filter(e => e.type === 'message.delta');
  assert.equal(deltas.length, 1);
  assert.equal(deltas[0]!.payload.text, '好'.repeat(600));
  adapter.emit({ type: 'message.delta', payload: { messageId: 'm1', text: '。' } });
  adapter.finish({ cancelled: false });
  await until(() => store.run(run.id).status === 'completed');
  assert.equal(store.snapshot(conversation.id).messages.find(m => m.role === 'assistant')!.text, '好'.repeat(600) + '。');
  const events = store.events(conversation.id, 0);
  assert.equal(events.at(-1)!.type, 'run.completed');
  assert.equal(events.at(-2)!.type, 'files.summary');
  assert.equal(events.at(-3)!.type, 'message.delta');
});

test('remembered permissions require an explicit bound choice and apply only to this device and conversation', async t => {
  const { store, adapter, coordinator, conversation, run } = await fixture(t);
  const option = { id: 'a'.repeat(64), label: 'Bash(npm test *)', rules: [{ toolName: 'Bash', ruleContent: 'npm test *' }] };
  const answer = adapter.ask({ toolUseId: 'tool-1', toolName: 'Bash', input: { command: 'npm test' }, permissionOptions: [option] });
  const interaction = store.snapshot(conversation.id).interactions[0]!;
  assert.throws(() => coordinator.respond(interaction.id, interaction.digest, { allow: true, remember: 'b'.repeat(64) }, 'phone'), /invalid_permission_option/);
  assert.throws(() => coordinator.respond(interaction.id, interaction.digest, { allow: false, remember: option.id }, 'phone'), /invalid_permission_option/);
  assert.deepEqual(store.permissions(conversation.id, 'phone'), []);
  coordinator.respond(interaction.id, interaction.digest, { allow: true, remember: option.id }, 'phone');
  assert.deepEqual(await answer, { allow: true, remember: option.id });
  coordinator.respond(interaction.id, interaction.digest, { allow: true, remember: option.id }, 'phone');
  assert.deepEqual(store.permissions(conversation.id, 'phone'), [option]);
  assert.deepEqual(store.permissions(conversation.id, 'other-phone'), []);
  adapter.finish({ cancelled: false });
  await until(() => store.run(run.id).status === 'completed');
  const next = coordinator.submit(conversation.id, 'r2', 'Continue', 'phone');
  await until(() => adapter.calls.length === 2);
  assert.deepEqual(adapter.calls[1]!.permissionRules, option.rules);
  coordinator.cancel(next.run.id);
  await until(() => store.run(next.run.id).status === 'cancelled');
  const other = store.createConversation('project', 'Other conversation');
  const third = coordinator.submit(other.id, 'r3', 'Other conversation', 'phone');
  await until(() => adapter.calls.length === 3);
  assert.deepEqual(adapter.calls[2]!.permissionRules, []);
  coordinator.cancel(third.run.id);
  await until(() => store.run(third.run.id).status === 'cancelled');
  store.clearPermissions(conversation.id, 'phone');
  const fourth = coordinator.submit(conversation.id, 'r4', 'Cleared', 'phone');
  await until(() => adapter.calls.length === 4);
  assert.deepEqual(adapter.calls[3]!.permissionRules, []);
  coordinator.cancel(fourth.run.id);
});

test('a late permission callback cannot resurrect a finished run', async t => {
  const { store, adapter, conversation, run } = await fixture(t);
  adapter.finish({ cancelled: false });
  await until(() => store.run(run.id).status === 'completed');
  assert.deepEqual(await adapter.ask({ toolUseId: 'late', toolName: 'Bash', input: { command: 'npm test' } }), { allow: false });
  assert.equal(store.run(run.id).status, 'completed');
  assert.deepEqual(store.snapshot(conversation.id).interactions, []);
});

test('permission mode switches await CLI confirmation, persist per device, and do not approve pending cards', async t => {
  const { store, adapter, coordinator, conversation } = await fixture(t);
  const answer = adapter.ask({ toolUseId: 'tool', toolName: 'Bash', input: { command: 'npm test' } });
  const card = store.snapshot(conversation.id).interactions[0]!;
  const mode = await coordinator.setApprovalMode(conversation.id, 'phone', 'full', 0);
  assert.deepEqual(mode, { mode: 'full', revision: 1, live: true, effectiveMode: 'full' });
  assert.deepEqual(adapter.modes, ['full']);
  assert.equal(store.interaction(card.id).status, 'pending');
  assert.equal(coordinator.snapshot(conversation.id, 'phone').approval.effectiveMode, 'full');
  await coordinator.setApprovalMode(conversation.id, 'other-phone', 'ask', 0);
  assert.deepEqual(adapter.modes, ['full']);
  assert.equal(store.approval(conversation.id, 'phone').mode, 'full');
  coordinator.respond(card.id, card.digest, { allow: true }, 'phone');
  assert.deepEqual(await answer, { allow: true });
});

test('stale and overlapping mode changes cannot silently enable full access', async t => {
  const { store, adapter, coordinator, conversation } = await fixture(t);
  let release!: () => void;
  adapter.modeGate = new Promise(resolve => { release = resolve; });
  const changing = coordinator.setApprovalMode(conversation.id, 'phone', 'assist', 0);
  await assert.rejects(coordinator.setApprovalMode(conversation.id, 'phone', 'full', 0), /approval_mode_updating/);
  assert.equal(store.approval(conversation.id, 'phone').revision, 0);
  release();
  await changing;
  await assert.rejects(coordinator.setApprovalMode(conversation.id, 'phone', 'full', 0), /approval_mode_changed/);
  assert.deepEqual(store.approval(conversation.id, 'phone'), { mode: 'assist', revision: 1 });
  assert.deepEqual(adapter.modes, ['assist']);
});

test('rejected mode changes retain preferences; an unconfirmed change stops the run', async t => {
  const { store, adapter, coordinator, conversation, run } = await fixture(t);
  adapter.modeError = new Error('approval_mode_rejected');
  await assert.rejects(coordinator.setApprovalMode(conversation.id, 'phone', 'full', 0), /approval_mode_rejected/);
  assert.equal(store.run(run.id).status, 'running');
  assert.equal(store.approval(conversation.id, 'phone').mode, 'assist');
  adapter.modeError = new Error('approval_mode_timeout');
  await assert.rejects(coordinator.setApprovalMode(conversation.id, 'phone', 'full', 0), /approval_mode_unconfirmed/);
  await until(() => store.run(run.id).status === 'cancelled');
  assert.equal(store.approval(conversation.id, 'phone').mode, 'assist');
  assert.ok(store.events(conversation.id, 0).some(e => e.type === 'approval.mode_failed'));
});

test('new-mode runs retain their submitted mode for replay and legacy callers remain manual', async t => {
  const { store, adapter, coordinator, conversation, run } = await fixture(t);
  assert.equal(adapter.calls[0]!.approvalMode, 'ask');
  adapter.finish({ cancelled: false });
  await until(() => store.run(run.id).status === 'completed');
  const next = coordinator.submit(conversation.id, 'r2', 'Auto task', 'phone', 'text', 'assist');
  await until(() => adapter.calls.length === 2);
  assert.equal(adapter.calls[1]!.approvalMode, 'assist');
  assert.throws(() => coordinator.submit(conversation.id, 'r2', 'Auto task', 'phone', 'text', 'full'), /request_id_conflict/);
  assert.equal(coordinator.submit(conversation.id, 'r2', 'Auto task', 'phone', 'text', 'assist').run.id, next.run.id);
  coordinator.cancel(next.run.id);
});

test('thinking deltas are coalesced without losing a neighbouring answer delta or mixing blocks', async t => {
  const { store, adapter, conversation, run } = await fixture(t);
  for (let i = 0; i < 600; i++) adapter.emit({ type: 'reasoning.delta', payload: { messageId: 'm1', blockIndex: 0, text: '摘' } });
  await until(() => store.snapshot(conversation.id).reasoning.length === 1);
  assert.equal(store.events(conversation.id, 0).filter(e => e.type === 'reasoning.delta').length, 1);
  adapter.emit({ type: 'message.delta', payload: { messageId: 'm1', text: '答复' } });
  adapter.emit({ type: 'reasoning.completed', payload: { messageId: 'm1', blockIndex: 0, text: '摘'.repeat(600) } });
  adapter.emit({ type: 'reasoning.delta', payload: { messageId: 'm1', blockIndex: 1, text: '未完成摘要' } });
  adapter.finish({ cancelled: false });
  await until(() => store.run(run.id).status === 'completed');
  const snapshot = store.snapshot(conversation.id);
  assert.equal(snapshot.messages.find(m => m.role === 'assistant')!.text, '答复');
  assert.deepEqual(snapshot.reasoning.map(b => [b.text, b.complete]), [['摘'.repeat(600), 1], ['未完成摘要', 0]]);
});
