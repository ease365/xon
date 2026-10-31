import test from 'node:test';
import assert from 'node:assert/strict';
import { Store } from '../src/storage/store.js';
import { RunEventWriter } from '../src/services/run-event-writer.js';
import { RunExecutor } from '../src/services/run-executor.js';
import { InteractionService } from '../src/services/interaction-service.js';
import { TitleService } from '../src/services/title-service.js';
import type { AgentHandle, ServerEvent } from '../src/domain/types.js';
import { FakeAdapter, testWorkspace, until } from './helpers.js';

async function runtime(t: { after(fn: () => Promise<void>): void }, adapter = new FakeAdapter()) {
  const path = await testWorkspace(t), store = new Store(':memory:');
  const workspace = { id: 'p', name: 'Project', path };
  const published: ServerEvent[] = [];
  const writer = new RunEventWriter(store, event => {
    // Subscribers only see already committed envelopes and projections.
    assert.deepEqual(store.events(event.conversationId, event.seq - 1, 1)[0], event);
    if (event.type === 'run.queued') assert.equal(runs.ownedRun(event.conversationId, 'phone')?.id, event.runId);
    published.push(event);
  });
  const interactions = new InteractionService(store, writer);
  const finished: string[] = [];
  const runs = new RunExecutor(store, adapter, writer, interactions, () => workspace, run => finished.push(run.id));
  const conversation = store.createConversation('p', 'Test');
  t.after(async () => { await runs.shutdown(); store.close(); });
  return { store, adapter, writer, interactions, runs, conversation, published, finished };
}

test('standalone runtime keeps queued ownership, parallel waiters and terminal output in durable order', async t => {
  const { store, adapter, interactions, runs, conversation, published, finished } = await runtime(t);
  const submitted = store.submit(conversation.id, 'one', 'Task');
  const run = submitted.run;
  runs.start(run, 'phone', submitted.event);
  await until(() => store.run(run.id).status === 'running');
  assert.equal(runs.hasHandleFor(new Set([conversation.id])), true);
  assert.equal(runs.ownedRun(conversation.id, 'other-phone'), undefined);
  const first = adapter.ask({ toolUseId: 'first', toolName: 'Bash', input: { command: 'first' } });
  const second = adapter.ask({ toolUseId: 'second', toolName: 'Bash', input: { command: 'second' } });
  const [a, b] = store.snapshot(conversation.id).interactions;
  assert.ok(a && b);
  interactions.respond(a.id, a.digest, { allow: true }, 'phone');
  assert.deepEqual(await first, { allow: true });
  assert.equal(store.run(run.id).status, 'waiting_approval');
  assert.equal(store.interaction(b.id).status, 'pending');
  adapter.emit({ type: 'message.delta', payload: { messageId: 'm', text: '完成前的最后一段' } });
  const shuttingDown = runs.shutdown();
  assert.deepEqual(await second, { allow: false });
  await shuttingDown;
  assert.equal(store.run(run.id).status, 'cancelled');
  assert.equal(store.interaction(b.id).status, 'expired');
  assert.equal(store.snapshot(conversation.id).messages.at(-1)!.text, '完成前的最后一段');
  assert.deepEqual(published.slice(-3).map(event => event.type), ['message.delta', 'files.summary', 'run.cancelled']);
  assert.equal(runs.handle(run.id), undefined);
  assert.equal(runs.ownedRun(conversation.id, 'phone'), undefined);
  assert.deepEqual(finished, [run.id]);
});

test('shutdown waits for a starting adapter and interrupts its late handle exactly once', async t => {
  const adapter = new FakeAdapter();
  const start = adapter.start.bind(adapter);
  let release!: () => void;
  const gate = new Promise<void>(resolve => { release = resolve; });
  let interrupted = 0;
  adapter.start = async (...args) => {
    const handle = await start(...args);
    await gate;
    return { ...handle, interrupt() { interrupted++; handle.interrupt(); } } satisfies AgentHandle;
  };
  const { store, runs, conversation, published } = await runtime(t, adapter);
  const submitted = store.submit(conversation.id, 'one', 'Task');
  runs.start(submitted.run, 'phone', submitted.event);
  await until(() => adapter.calls.length === 1);
  const stopped = runs.shutdown();
  assert.equal(store.run(submitted.run.id).status, 'cancelling');
  release(); await stopped;
  assert.equal(interrupted, 1);
  assert.equal(store.run(submitted.run.id).status, 'cancelled');
  assert.equal(published.some(event => event.type === 'run.started'), false);
  assert.equal(published.at(-1)!.type, 'run.cancelled');
});

test('a rejected terminal event rolls back status and cannot be published', t => {
  const store = new Store(':memory:'); t.after(() => store.close());
  const c = store.createConversation('p', 'Test');
  const { run } = store.submit(c.id, 'one', 'Task');
  const published: ServerEvent[] = [];
  const writer = new RunEventWriter(store, event => published.push(event));
  store.db.exec(`CREATE TRIGGER reject_terminal BEFORE INSERT ON events
    WHEN json_extract(NEW.data,'$.type')='run.completed'
    BEGIN SELECT RAISE(ABORT,'injected_write_failure'); END`);
  assert.throws(() => writer.transition(run, 'completed', 'run.completed'), /injected_write_failure/);
  assert.equal(store.run(run.id).status, 'queued');
  assert.equal(store.snapshot(c.id).seq, 1);
  assert.equal(published.length, 0);
  store.db.exec('DROP TRIGGER reject_terminal');
  writer.transition(run, 'completed', 'run.completed');
  assert.equal(published[0]!.seq, 2);
});

test('standalone title jobs share request work, enforce global concurrency and stop without modifying coding tasks', async t => {
  const store = new Store(':memory:'); t.after(() => store.close());
  const adapter = new FakeAdapter();
  let calls = 0;
  adapter.generateTitle = (_, signal) => {
    calls++;
    return new Promise((_, reject) => signal.addEventListener('abort', () => reject(new Error('cancelled')), { once: true }));
  };
  const titles = new TitleService(store, adapter, () => assert.fail('suggestions must not publish'), () => ({ id: 'p', name: 'P', path: '/unused' }));
  const conversations = ['A', 'B', 'C'].map(name => {
    const c = store.createConversation('p', name);
    const run = store.submit(c.id, 'one', 'Question').run;
    store.status(run.id, 'completed');
    return c;
  });
  const a = titles.suggestTitle(conversations[0]!.id, 'phone', 'one', 0, 'default');
  const b = titles.suggestTitle(conversations[1]!.id, 'phone', 'one', 0, 'default');
  assert.equal(titles.suggestTitle(conversations[0]!.id, 'phone', 'one', 0, 'default'), a);
  assert.throws(() => titles.suggestTitle(conversations[2]!.id, 'phone', 'one', 0, 'default'), /title_suggestion_busy/);
  const rejected = [assert.rejects(a, /title_suggestion_cancelled/), assert.rejects(b, /title_suggestion_cancelled/)];
  await until(() => calls === 2);
  titles.stop(); await titles.settled(); await Promise.all(rejected);
  assert.throws(() => titles.suggestTitle(conversations[2]!.id, 'phone', 'one', 0, 'default'), /host_stopping/);
  assert.equal(adapter.calls.length, 0);
  assert.deepEqual(store.conversations().map(c => c.title).sort(), ['A', 'B', 'C']);
  assert.equal(store.runQueries.activeIds().length, 0);
});
