import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { Store } from '../src/storage/store.js';
import { Coordinator } from '../src/domain/coordinator.js';
import { buildServer } from '../src/api/server.js';
import { FakeAdapter, testWorkspace, until } from './helpers.js';

// Shared samples constrain required wire fields; additive server fields remain valid.
function matchesSample(actual: unknown, sample: unknown, path = 'response'): void {
  if (sample === null) { assert.equal(actual, null, path); return; }
  if (Array.isArray(sample)) {
    assert.ok(Array.isArray(actual), path);
    if (sample.length) { assert.ok(actual.length, path); matchesSample(actual[0], sample[0], `${path}[0]`); }
  } else if (typeof sample === 'object') {
    assert.ok(actual && typeof actual === 'object', path);
    for (const [key, value] of Object.entries(sample)) matchesSample((actual as Record<string, unknown>)[key], value, `${path}.${key}`);
  } else assert.equal(typeof actual, typeof sample, path);
}

test('Server and snapshot responses conform to the mobile shared wire samples', async t => {
  const fixture = async (name: string) => JSON.parse(await readFile(new URL(`../../test/shared/${name}-v1.json`, import.meta.url), 'utf8'));
  const store = new Store(':memory:');
  const adapter = new FakeAdapter();
  const coordinator = new Coordinator(store, [{id:'project', name:'项目', path:await testWorkspace(t)}], adapter);
  const app = await buildServer(coordinator);
  t.after(async () => {await app.close(); store.close();});
  const phone = store.pair(store.newPairing().secret, 'Test phone');
  const headers = {authorization:`Bearer ${phone.token}`};
  const host = (await app.inject({url:'/v1/host', headers})).json();
  matchesSample(host, await fixture('server'));
  assert.equal(host.protocolVersion, 1);
  const conversation = store.createConversation('project', '检查项目');
  const {run} = coordinator.submit(conversation.id, 'request-1', '检查项目', phone.deviceId);
  await until(() => adapter.calls.length === 1);
  const beforeReply = store.eventCursor(conversation.id);
  adapter.emit({type:'message.completed', payload:{messageId:'m1', text:'检查完成'}});
  const answered = adapter.ask({
    toolUseId: 'test-question', toolName: 'AskUserQuestion',
    input: { questions: [{ question: '继续检查？', options: [{ label: '继续' }] }] },
  });
  const question = store.snapshot(conversation.id).interactions[0]!;
  const decision = { allow: true, answers: { '继续检查？': '继续' } };
  coordinator.respond(question.id, question.digest, decision, phone.deviceId);
  assert.deepEqual(await answered, decision);
  assert.equal(store.run(run.id).status, 'running');
  adapter.finish({cancelled:false});
  await until(() => store.run(run.id).status === 'completed');
  const snapshot = (await app.inject({url:`/v1/conversations/${conversation.id}/snapshot`, headers})).json();
  matchesSample(snapshot, await fixture('snapshot'));
  assert.equal(snapshot.conversation.id, conversation.id);
  assert.equal(snapshot.runs[0].requestId, 'request-1');
  assert.equal(snapshot.runs[0].status, 'completed');
  assert.equal(snapshot.messages.find((m: {role:string}) => m.role === 'assistant').text, '检查完成');
  const { events } = (await app.inject({ url: `/v1/conversations/${conversation.id}/events?afterSeq=${beforeReply}`, headers })).json();
  const sample = await fixture('run-events');
  assert.deepEqual(events.map((event: { type: string }) => event.type), sample.map((event: { type: string }) => event.type));
  for (const [index, example] of sample.entries()) {
    matchesSample(events[index], example);
    assert.equal(events[index].seq, beforeReply + example.seq);
    assert.equal(events[index].runId, run.id);
  }
  assert.equal(events[1].payload.interaction.id, events[2].payload.id);
});
