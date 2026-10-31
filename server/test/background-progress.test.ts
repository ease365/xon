import test from 'node:test';
import assert from 'node:assert/strict';
import { ClaudeBackgroundProgress } from '../src/adapters/claude/background-progress.js';
import { Store } from '../src/storage/store.js';
import { readFileSync } from 'node:fs';

test('background names and generic kinds match the anonymous mobile contract and update without a count change', () => {
  const fixture = JSON.parse(readFileSync(new URL('../../test/shared/background-v1.json', import.meta.url), 'utf8'));
  const p = new ClaudeBackgroundProgress();
  const tasks = fixture.tasks.map((task: any) => ({ task_id: task.id, task_type: 'local_bash', description: task.name, command: 'PRIVATE_COMMAND' }));
  p.consume({ type: 'system', subtype: 'background_tasks_changed', tasks });
  assert.deepEqual(p.details, fixture.tasks);
  const before = p.fingerprint;
  tasks[0].description = 'LiveKit Server（更新）';
  p.consume({ type: 'system', subtype: 'background_tasks_changed', tasks });
  assert.equal(p.count, 4);
  assert.notEqual(p.fingerprint, before);
  assert.equal(p.details[0]!.name, 'LiveKit Server（更新）');
  assert.ok(!JSON.stringify(p.details).includes('PRIVATE_COMMAND'));
  p.consume({ type: 'system', subtype: 'background_tasks_changed', tasks: [null, { task_id: '' }, { task_id: 'secret', task_type: 'unknown', description: 'Start\n token=PRIVATE_TOKEN Bearer PRIVATE_AUTH' }] });
  assert.equal(p.count, 1);
  assert.equal(p.details[0]!.kind, 'task');
  assert.ok(!JSON.stringify(p.details).includes('PRIVATE_TOKEN'));
  assert.ok(!JSON.stringify(p.details).includes('PRIVATE_AUTH'));
});

test('authoritative background levels replace stale bookends and exclude ambient watchers', () => {
  const p = new ClaudeBackgroundProgress();
  p.consume({ type: 'system', subtype: 'task_started', task_id: 'old' });
  p.consume({ type: 'system', subtype: 'background_tasks_changed', tasks: [{ task_id: 'service' }, { task_id: 'watcher', ambient: true }] });
  assert.deepEqual(p.taskIds, ['service']);
  p.consume({ type: 'system', subtype: 'task_started', task_id: 'watcher' });
  assert.equal(p.count, 1);
  p.consume({ type: 'system', subtype: 'background_tasks_changed', tasks: [] });
  p.consume({ type: 'system', subtype: 'task_started', task_id: 'old' });
  assert.equal(p.count, 0);
});

test('background lifecycle counts native tasks, not completed tool calls or reply fragments', () => {
  const p = new ClaudeBackgroundProgress();
  const start = (id: string) => p.consume({ type: 'system', subtype: 'task_started', task_id: id });
  const end = (id: string, status = 'completed') => p.consume({ type: 'system', subtype: 'task_notification', task_id: id, status });
  const stream = (event: unknown) => p.consume({ type: 'stream_event', event });
  start('b1'); start('b1'); start('b2');
  assert.deepEqual(p.consume({ type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: 'b1' }] } }), []);
  assert.deepEqual(stream({ type: 'message_delta', delta: { stop_reason: 'tool_use' } }), []);
  assert.deepEqual(stream({ type: 'message_stop' }), []);
  stream({ type: 'message_delta', delta: { stop_reason: 'end_turn' } });
  assert.deepEqual(stream({ type: 'message_stop' }), [{ type: 'run.progress', payload: { phase: 'waiting_background', backgroundTasks: 2 } }]);
  assert.equal(end('b1', 'unknown').length, 0);
  assert.equal(end('b1')[0]!.payload.backgroundTasks, 1);
  assert.equal(end('b1')[0]!.payload.backgroundTasks, 1);
  assert.deepEqual(start('b1'), []);
  assert.deepEqual(end('b2', 'failed'), [{ type: 'run.progress', payload: { phase: 'finalizing', backgroundTasks: 0 } }]);
  assert.deepEqual(stream({ type: 'message_start' }), [{ type: 'run.progress', payload: { phase: 'working', backgroundTasks: 0 } }]);
  assert.deepEqual(stream({ type: 'message_stop' }), []);
});

test('assistant envelope ordering, new model turns and subagents cannot leave stale background waiting', () => {
  const p = new ClaudeBackgroundProgress();
  const start = { type: 'system', subtype: 'task_started', task_id: 'b1' };
  assert.deepEqual(p.consume({ ...start, parent_tool_use_id: 'subagent' }), []);
  const reply = { type: 'assistant', message: { stop_reason: 'end_turn', content: [{ type: 'text', text: 'Ready' }] } };
  assert.deepEqual(p.consume(reply), []);
  p.consume(start);
  assert.equal(p.consume(reply)[0]!.payload.phase, 'waiting_background');
  assert.equal(p.consume({ type: 'stream_event', event: { type: 'message_start' } })[0]!.payload.phase, 'working');
  assert.equal(p.consume(reply)[0]!.payload.phase, 'waiting_background');
  assert.equal(p.consume({ type: 'result' })[0]!.payload.phase, 'finalizing');
});

test('snapshot retains background progress without releasing the execution slot; terminal state wins', t => {
  const store = new Store(':memory:'); t.after(() => store.close());
  const c = store.createConversation('project', 'Test');
  const { run } = store.submit(c.id, 'r1', 'Start service');
  store.status(run.id, 'running');
  const payload = { phase: 'waiting_background', backgroundTasks: 3 };
  store.record(c.id, run.id, { type: 'run.progress', payload });
  const pending = store.snapshot(c.id).runs[0]!;
  assert.deepEqual(pending.progress, payload);
  assert.equal(pending.lastActivityType, 'run.progress');
  assert.equal(pending.status, 'running');
  assert.equal(pending.endedAt, null);
  assert.throws(() => store.submit(c.id, 'r2', 'Other task'), /host_busy/);
  store.status(run.id, 'cancelled');
  store.record(c.id, run.id, { type: 'run.cancelled', payload: {} });
  const stopped = store.snapshot(c.id).runs[0]!;
  assert.equal(stopped.progress, null);
  assert.equal(stopped.status, 'cancelled');
  assert.ok(stopped.endedAt);
});
