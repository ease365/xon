import test, { type TestContext } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { Coordinator } from '../src/domain/coordinator.js';
import { Store } from '../src/storage/store.js';
import { buildServer } from '../src/api/server.js';
import { FakeAdapter, testWorkspace, until } from './helpers.js';

class AssistantAdapter extends FakeAdapter {
  decide: (request: any) => object | Promise<object> = request => {
    if (request.mode === 'question') return { action: 'ask' };
    if (request.mode === 'result') return { action: 'complete', text: '验证已通过。' };
    return request.current.startsWith('执行')
      ? { action: 'dispatch', quote: request.current, reportBack: request.current.includes('告诉我') }
      : { action: 'say', text: '我们可以先讨论。' };
  };
  async openNarrator() {
    return {
      close: async () => {},
      generate: async (prompt: string, onText: (text: string) => void) => onText(JSON.stringify(await this.decide(JSON.parse(prompt)))),
    };
  }
}

async function fixture(t: TestContext) {
  const store = new Store(':memory:');
  const adapter = new AssistantAdapter();
  const coordinator = new Coordinator(store, [{ id: 'p', name: 'P', path: await testWorkspace(t) }], adapter);
  const device = store.pair(store.newPairing().secret, 'Phone');
  const conversation = store.createConversation('p', 'Assistant');
  const assistant = coordinator.assistant;
  const session = assistant.session(conversation.id, device.deviceId);
  t.after(async () => { await coordinator.shutdown(); store.close(); });
  return { store, adapter, coordinator, device, conversation, assistant, session };
}

test('committed assistant speech survives hangup, deduplicates and queues behind the current run', async t => {
  const { store, adapter, coordinator, device, conversation, assistant, session } = await fixture(t);
  const tasks = () => store.assistant.tasks(device.deviceId);
  const discussing = randomUUID();
  assistant.receive(session, discussing, '讨论一下');
  await until(() => store.assistant.turn(session.id, discussing)?.status === 'completed');
  assert.equal(tasks().length, 0);
  const existing = coordinator.submit(conversation.id, 'current', 'Existing', device.deviceId).run;
  await until(() => adapter.calls.length === 1);
  assistant.connect('room', session, { notice: () => {}, speak: async () => true });
  const id = randomUUID();
  assistant.receive(session, id, '执行 Android 验证，完成后告诉我', 'room');
  assistant.disconnect('room');
  assistant.receive(session, id, '执行 Android 验证，完成后告诉我');
  assert.throws(() => assistant.receive(session, id, 'another'), /request_id_conflict/);
  await until(() => tasks()[0]?.status === 'queued');
  assert.equal(tasks().length, 1);
  assert.equal(adapter.calls.length, 1);
  assert.throws(() => coordinator.deleteConversation(conversation.id), /conversation_busy/);
  adapter.emit({ type: 'session.bound', payload: { sessionId: 'precise-session' } });
  adapter.finish({ cancelled: false });
  await until(() => adapter.calls.length === 2);
  assert.equal(adapter.calls[1]!.sessionId, 'precise-session');
  assert.equal(store.run(existing.id).status, 'completed');
  assert.equal(tasks()[0]!.runIds.length, 1);
  adapter.emit({ type: 'message.completed', payload: { messageId: 'verified-result', text: '验证已通过。' } });
  adapter.finish({ cancelled: false });
  await until(() => assistant.offers(device.deviceId).calls.length === 1);
  assert.equal(tasks()[0]!.status, 'completed');
  const offer = assistant.offers(device.deviceId).calls[0]!;
  assert.equal(offer.kind, 'result');
  assistant.acceptCall(offer.id, device.deviceId);
  assistant.validateCall(offer.id, session);
  assistant.connect('callback', session, { notice: () => {}, speak: async () => true }, offer.id);
  await until(() => store.assistant.call(offer.id)?.status === 'handled');
  assert.throws(() => assistant.validateCall(offer.id, session), { code: 'assistant_call_handled' });
});

test('safe choices are recorded with evidence and approvals always reach the paired device', async t => {
  const { store, adapter, coordinator, device, conversation, assistant, session } = await fixture(t);
  const choose = '目标平台？';
  const approvals: unknown[] = [];
  const original = adapter.decide;
  adapter.decide = request => request.mode === 'question'
    ? { action: 'answer', quote: '只支持 Android', answers: { [choose]: 'Android' } }
    : original(request);
  assistant.receive(session, randomUUID(), '执行适配，只支持 Android');
  await until(() => adapter.calls.length === 1);
  const question = await adapter.ask({
    toolUseId: 'platform', toolName: 'AskUserQuestion',
    input: { questions: [{ question: choose, options: [{ label: 'Android' }, { label: 'iOS' }] }] },
  });
  assert.deepEqual(question, { allow: true, answers: { [choose]: 'Android' } });
  const task = assistant.snapshot(device.deviceId).tasks[0]!;
  assert.equal(task.answers[0]!.evidence, '只支持 Android');
  assert.equal(task.answers[0]!.source, 'assistant');
  const permission = adapter.ask({ toolUseId: 'check', toolName: 'Bash', input: { command: 'npm test' } }).then(answer => approvals.push(answer));
  await until(() => assistant.offers(device.deviceId).calls.length === 1);
  assert.deepEqual(approvals, []);
  const offer = assistant.offers(device.deviceId).calls[0]!;
  const interaction = store.snapshot(conversation.id, device.deviceId).interactions.find(item => item.status === 'pending')!;
  assert.ok(Date.parse(interaction.expiresAt) - Date.now() > 590000);
  assert.throws(() => assistant.acceptCall(offer.id, 'another'), /assistant_call_not_found/);
  assistant.acceptCall(offer.id, device.deviceId, true);
  assert.equal(assistant.offers(device.deviceId).calls.length, 0);
  assert.equal(store.interaction(interaction.id).status, 'pending');
  coordinator.respond(interaction.id, interaction.digest, { allow: false }, device.deviceId);
  await permission;
  assert.deepEqual(approvals, [{ allow: false }]);
  assert.equal(assistant.snapshot(device.deviceId).calls[0]!.status, 'handled');
  adapter.emit({ type: 'message.completed', payload: { messageId: 'verified-result', text: '验证已通过。' } });
  adapter.finish({ cancelled: false });
  await until(() => store.assistant.task(task.id)?.status === 'completed');
  assert.equal(assistant.offers(device.deviceId).calls.length, 0);
});

test('human response wins a pending model decision and record routes isolate paired devices', async t => {
  const { store, adapter, coordinator, device, conversation, assistant, session } = await fixture(t);
  const app = await buildServer(coordinator);

  const other = store.pair(store.newPairing().secret, 'Other');
  const start = adapter.decide;
  let decide!: (value: object) => void;
  adapter.decide = input => input.mode === 'question'
    ? new Promise(resolve => { decide = resolve; })
    : start(input);
  assistant.receive(session, randomUUID(), '执行适配，只支持 Android');
  await until(() => adapter.calls.length === 1);
  const question = adapter.ask({
    toolUseId: 'platform', toolName: 'AskUserQuestion',
    input: { questions: [{ question: '平台？', options: [{ label: 'Android' }, { label: 'iOS' }] }] },
  });
  await until(() => !!decide);
  const interaction = store.snapshot(conversation.id, device.deviceId).interactions.find(item => item.status === 'pending')!;
  coordinator.respond(interaction.id, interaction.digest, { allow: true, answers: { '平台？': 'iOS' } }, device.deviceId);
  decide({ action: 'answer', quote: '只支持 Android', answers: { '平台？': 'Android' } });
  assert.deepEqual(await question, { allow: true, answers: { '平台？': 'iOS' } });
  const otherHeaders = { authorization: `Bearer ${other.token}` };
  const lookup = await app.inject({ url: `/v1/assistant/snapshot?conversationId=${conversation.id}`, headers: otherHeaders });
  assert.deepEqual(lookup.json().tasks, []);
  assert.deepEqual(lookup.json().turns, []);
  const denied = await app.inject({ method: 'POST', url: `/v1/assistant/sessions/${session.id}/turns`,
    payload: { clientRequestId: randomUUID(), text: '执行' }, headers: otherHeaders });
  assert.equal(denied.statusCode, 404);
  assert.deepEqual(assistant.snapshot(device.deviceId).tasks[0]!.answers, []);
  assert.deepEqual(assistant.snapshot(device.deviceId).calls, []);
  await app.close();
});

test('restart marks received turns and accepted queued tasks interrupted without replay', async t => {
  const { store, adapter, coordinator, device, conversation, assistant, session } = await fixture(t);
  coordinator.submit(conversation.id, 'active', 'Existing', device.deviceId);
  await until(() => adapter.calls.length === 1);
  const id = randomUUID();
  assistant.receive(session, id, '执行验证');
  await until(() => store.assistant.tasks(device.deviceId)[0]?.status === 'queued');
  await coordinator.shutdown();
  const turnId = randomUUID();
  store.assistant.saveTurn({ id: turnId, sessionId: session.id, text: "未处理", status: "received", createdAt: new Date().toISOString() });
  store.recover();
  assert.equal(store.assistant.turn(session.id, turnId)?.status, "interrupted");
  assert.equal(store.assistant.tasks(device.deviceId)[0]!.status, 'interrupted');
  assert.equal(adapter.calls.length, 1);
});

test('helper input anchors the project name and speech never leaks sandbox paths', async t => {
  const { adapter, store, assistant, session } = await fixture(t);
  let seen: any;
  adapter.decide = request => {
    seen = request;
    return { action: 'say', text: '目录 /tmp/xon-narrator-XGeLMg 是空的，要不要我让 Coding Agent 列一下 /tmp/xon-narrator-XGeLMg？' };
  };
  const id = randomUUID();
  assistant.receive(session, id, '这个项目是空的吗？');
  await until(() => store.assistant.turn(session.id, id)?.status === 'completed');
  assert.equal(seen.project.name, 'P');
  const turn = store.assistant.turn(session.id, id)!;
  assert.doesNotMatch(turn.reply!, /xon-narrator|\/tmp\//u);
  assert.match(turn.reply!, /临时目录/u);
});

test('task summaries are scrubbed of sandbox paths', async t => {
  const { adapter, store, device, assistant, session } = await fixture(t);
  adapter.decide = request => request.mode === 'result'
    ? { action: 'complete', text: '已在 /tmp/xon-narrator-XGeLMg 里确认是空的。' }
    : { action: 'dispatch', quote: request.current, reportBack: false };
  assistant.receive(session, randomUUID(), '执行确认空目录');
  await until(() => adapter.calls.length === 1);
  adapter.emit({ type: 'message.completed', payload: { messageId: 'result', text: '确认完成。' } });
  adapter.finish({ cancelled: false });
  await until(() => store.assistant.tasks(device.deviceId)[0]?.status === 'completed');
  const task = store.assistant.tasks(device.deviceId)[0]!;
  assert.doesNotMatch(task.summary!, /xon-narrator|\/tmp\//u);
  assert.match(task.summary!, /临时目录/u);
});

test('a missed question expires without releasing approval and a later spoken choice resumes exactly once', async t => {
  const { store, adapter, device, assistant, session } = await fixture(t);
  const original = adapter.decide;
  adapter.decide = input => input.mode === 'turn' && input.questions
    ? { action: 'answer', quote: '选第二项', answers: { '界面颜色？': '蓝色' } }
    : original(input);
  assistant.receive(session, randomUUID(), '执行界面修改');
  await until(() => adapter.calls.length === 1);
  adapter.emit({ type: 'session.bound', payload: { sessionId: 'same-native' } });
  t.mock.timers.enable({ apis: ['setTimeout', 'Date'] });
  const answer = adapter.ask({
    toolUseId: 'color', toolName: 'AskUserQuestion',
    input: { questions: [{ question: '界面颜色？', options: [{ label: '红色' }, { label: '蓝色' }] }] },
  });
  await until(() => assistant.offers(device.deviceId).calls.length === 1);
  const call = assistant.offers(device.deviceId).calls[0]!;
  t.mock.timers.tick(600001);
  assert.deepEqual(await answer, { allow: false });
  adapter.finish({ cancelled: false });
  const runId = assistant.snapshot(device.deviceId).tasks[0]!.runIds[0]!;
  await until(() => store.run(runId).status === 'completed');
  assert.equal(assistant.offers(device.deviceId).calls.length, 0);
  assistant.acceptCall(call.id, device.deviceId);
  assistant.connect('callback', session, { speak: async () => true, notice: () => {} }, call.id);
  const id = randomUUID();
  assistant.receive(session, id, '选第二项', 'callback');
  assistant.receive(session, id, '选第二项', 'callback');
  await until(() => adapter.calls.length === 2);
  assert.equal(adapter.calls[1]!.sessionId, 'same-native');
  assert.match(adapter.calls[1]!.prompt, /蓝色/u);
  assert.equal(assistant.snapshot(device.deviceId).tasks[0]!.answers.length, 1);
});
