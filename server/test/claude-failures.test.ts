import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, writeFile, chmod, rm, realpath } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { ClaudeAdapter } from '../src/adapters/claude/adapter.js';
import { AgentRegistry } from '../src/adapters/registry.js';
import { Coordinator } from '../src/domain/coordinator.js';
import { Store } from '../src/storage/store.js';
import { FakeAdapter, until } from './helpers.js';

test('native budget and turn limits become durable safe reasons without a default cost cap', async t => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'xon-failure-')));
  t.after(() => rm(root, { recursive: true, force: true }));
  for (const [subtype, reason] of [['error_max_budget_usd', 'claude_budget_exceeded'], ['error_max_turns', 'claude_turn_limit_exceeded'], ['unknown_failure', 'claude_run_failed']]) {
    const binary = join(root, subtype!);
    await writeFile(binary, `#!/usr/bin/env node
const assert = require('node:assert/strict');
const { createInterface } = require('node:readline');
assert.ok(!process.argv.includes('--max-budget-usd'));
assert.ok(!process.argv.includes('--max-turns'));
// Stay alive until the usual shutdown signal, with a deadline for a hung test.
process.once('SIGINT', () => process.exit(1));
setTimeout(() => process.exit(1), 10000);
const input = createInterface({ input: process.stdin });
input.once('line', line => {
  const request = JSON.parse(line);
  assert.equal(request.type, 'user');
  process.stdout.write(JSON.stringify({
    type: 'result', user_message_uuid: request.uuid, is_error: true,
    subtype: ${JSON.stringify(subtype)}, errors: ['PRIVATE_PROVIDER_ERROR'],
  }) + '\\n');
});
`);
    await chmod(binary, 0o700);
    const store = new Store(':memory:');
    const coordinator = new Coordinator(store, [{ id: 'p', name: 'P', path: root }], new ClaudeAdapter({ binary }));
    try {
      const c = store.createConversation('p', 'Test');
      const { run } = coordinator.submit(c.id, 'request', 'Test', 'phone');
      await until(() => store.run(run.id).status === 'failed');
      assert.equal(store.run(run.id).error, reason);
      // Native shutdown can append diagnostics after the durable failure event.
      const runEvents = () => store.events(c.id, 0).filter(event => event.runId === run.id);
      await until(() => runEvents().some(event =>
        event.type === 'run.diagnostic' && event.payload.stage === 'process_closed'));
      const events = runEvents();
      assert.deepEqual(events.filter(event => event.type === 'run.failed').map(event => event.payload.reason), [reason]);
      assert.ok(!JSON.stringify(events).includes('PRIVATE_PROVIDER_ERROR'));
    } finally { await coordinator.shutdown(); store.close(); }
  }
});

test('historical diagnostics enrich snapshots through their provider without rewriting errors or events', async t => {
  const root = await mkdtemp(join(tmpdir(), 'xon-historical-failure-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const db = join(root, 'state.sqlite');
  let store = new Store(db);
  const agents = new AgentRegistry([
    { id: 'claude', adapter: new ClaudeAdapter({ binary: 'unused' }), available: false },
    { id: 'codex', adapter: new FakeAdapter(), available: true },
  ]);
  let coordinator = new Coordinator(store, [], agents);
  const ids: string[] = [];
  for (const provider of ['claude', 'codex'] as const) {
    const c = store.createConversation('p', 'Test', 'default', false, provider);
    const { run } = store.submit(c.id, 'request', 'Test');
    store.record(c.id, run.id, { type: 'run.diagnostic', payload: { stage: 'process_closed', resultError: true, resultSubtype: 'error_max_budget_usd', cancelled: false, parseFailed: false, privateField: 'PRIVATE_DIAGNOSTIC' } });
    store.status(run.id, 'failed', 'claude_run_failed');
    store.append(c.id, run.id, { type: 'run.failed', payload: { reason: 'claude_run_failed' } });
    ids.push(c.id);
  }
  await coordinator.shutdown(); store.close();
  store = new Store(db); coordinator = new Coordinator(store, [], agents);
  try {
    for (const [index, id] of ids.entries()) {
      const before = JSON.stringify(store.events(id, 0));
      const snapshot = coordinator.snapshot(id, 'phone');
      assert.equal(snapshot.runs[0]!.failureReason, index === 0 ? 'claude_budget_exceeded' : null);
      assert.equal(snapshot.runs[0]!.error, 'claude_run_failed');
      assert.ok(!JSON.stringify(snapshot).includes('PRIVATE_DIAGNOSTIC'));
      assert.equal(JSON.stringify(store.events(id, 0)), before);
    }
  } finally { await coordinator.shutdown(); store.close(); }
});
