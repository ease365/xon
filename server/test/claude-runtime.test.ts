import test from 'node:test';
import assert from 'node:assert/strict';
import { setImmediate } from 'node:timers/promises';
import { ClaudeControlChannel } from '../src/adapters/claude/control-channel.js';
import { ClaudeRunProcess } from '../src/adapters/claude/run-process.js';
import { ClaudePermissionBridge } from '../src/adapters/claude/permission-bridge.js';
import { ClaudeAdapter } from '../src/adapters/claude/adapter.js';
import type { AgentEvent } from '../src/domain/types.js';
import { testWorkspace, until } from './helpers.js';

test('control replies are matched by request ID even when reordered, with native fallback preserved', async () => {
  const writes: any[] = [], events: AgentEvent[] = [];
  const channel = new ClaudeControlChannel('assist', value => writes.push(value), () => true, event => events.push(event));
  const full = channel.setApprovalMode('full'), assist = channel.setApprovalMode('assist');
  const reply = (id: string) => channel.consume({ type: 'control_response', response: { request_id: id, subtype: 'success' } });
  reply('unrelated');
  assert.equal(events.length, 0);
  channel.consume({ type: 'system', subtype: 'status', permissionMode: 'default' });
  reply(writes[1].request_id); await assist;
  reply(writes[0].request_id); await full;
  reply(writes[0].request_id);
  assert.deepEqual(events.map(event => event.payload), [
    { mode: 'ask', requestedMode: 'assist' },
    { mode: 'ask', requestedMode: 'assist' },
    { mode: 'ask', requestedMode: 'full' },
  ]);
  assert.deepEqual(writes.map(value => value.request.mode), ['bypassPermissions', 'auto']);
  channel.close();
});

test('control rejection, timeout and process exit cannot silently commit a permission mode', async t => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const writes: any[] = [], events: AgentEvent[] = [];
  let active = true;
  const channel = new ClaudeControlChannel('ask', value => writes.push(value), () => active, event => events.push(event));
  const rejected = channel.setApprovalMode('full');
  const rejection = assert.rejects(rejected, /approval_mode_rejected/);
  channel.consume({ type: 'control_response', response: { request_id: writes[0].request_id, subtype: 'error' } });
  await rejection;
  const timed = channel.setApprovalMode('full');
  const timeout = assert.rejects(timed, /approval_mode_timeout/);
  t.mock.timers.tick(12000); await timeout;
  channel.consume({ type: 'control_response', response: { request_id: writes[1].request_id, subtype: 'success' } });
  const pending = channel.setApprovalMode('assist');
  const ended = assert.rejects(pending, /approval_mode_task_ended/);
  channel.close(); channel.close(); await ended;
  active = false;
  await assert.rejects(channel.setApprovalMode('full'), /approval_mode_task_ended/);
  assert.deepEqual(events, []);
});

test('interrupt escalates for the detached process group and clears timers after exit', { timeout: 5000 }, async t => {
  const root = await testWorkspace(t);
  const lifecycle = new ClaudeRunProcess(process.execPath, ['-e', `
    process.on('SIGINT',()=>process.stdout.write('INT\\n'));
    process.on('SIGTERM',()=>process.stdout.write('TERM\\n'));
    process.stdout.write('READY\\n');setInterval(()=>{},1000);
  `], root, process.env);
  t.after(async () => {
    if (lifecycle.child.exitCode === null && lifecycle.child.signalCode === null) lifecycle.signal('SIGKILL');
    await lifecycle.closed.catch(() => {}); lifecycle.dispose();
  });
  let output = '';
  lifecycle.child.stdout.on('data', chunk => { output += chunk; });
  await until(() => output.includes('READY'));
  t.mock.timers.enable({ apis: ['setTimeout'] });
  lifecycle.finishInput();
  lifecycle.interrupt(); lifecycle.interrupt();
  await until(() => output.includes('INT'));
  t.mock.timers.tick(4000);
  await until(() => output.includes('TERM'));
  t.mock.timers.tick(4000);
  const [code, signal] = await lifecycle.closed;
  assert.equal(code, null); assert.equal(signal, 'SIGKILL');
  assert.equal(lifecycle.cancelled, true);
  lifecycle.dispose();
  // A leftover escalation callback would throw here and fail the test.
  lifecycle.signal = () => assert.fail('stale termination timer');
  t.mock.timers.tick(30000);
});

test('bridge authentication is per run, and completed tool context cannot approve another call', async t => {
  const requests: string[] = [];
  const first = new ClaudePermissionBridge(() => {}, async request => { requests.push(request.toolUseId); return { allow: false }; });
  const second = new ClaudePermissionBridge(() => {}, async () => assert.fail('other run'));
  t.after(() => { first.close(); second.close(); });
  await first.listen(); await second.listen();
  const env = first.environment(), other = second.environment();
  const input = { command: 'echo example' };
  const send = (body: object, token = env.XON_HOOK_TOKEN) => fetch(env.XON_HOOK_URL!, {
    method: 'POST', headers: { authorization: `Bearer ${token}` }, body: JSON.stringify(body),
  });
  const pre = { hook_event_name: 'PreToolUse', tool_name: 'Bash', tool_use_id: 'done', tool_input: input };
  assert.equal((await send(pre, other.XON_HOOK_TOKEN)).status, 401);
  assert.equal((await send(pre)).status, 200);
  first.completeTool('done');
  assert.equal((await send({ ...pre, hook_event_name: 'XonPermissionPrompt' })).status, 503);
  assert.deepEqual(requests, []);
  const question = await send({ hook_event_name: 'PreToolUse', tool_name: 'AskUserQuestion', tool_use_id: 'q', tool_input: { questions: [] } });
  assert.equal((await question.json()).hookSpecificOutput.permissionDecision, 'deny');
  assert.deepEqual(requests, ['q']);
});

test('synchronous spawn failure closes the already listening permission bridge', async t => {
  let bridge: ClaudePermissionBridge | undefined;
  const listen = ClaudePermissionBridge.prototype.listen;
  t.mock.method(ClaudePermissionBridge.prototype, 'listen', async function (this: ClaudePermissionBridge) {
    bridge = this; await listen.call(this);
  });
  t.after(() => bridge?.close());
  await assert.rejects(new ClaudeAdapter({ binary: 'invalid\0binary' }).start(
    { cwd: await testWorkspace(t), prompt: 'test', sessionId: null }, () => {}, async () => ({ allow: false }),
  ));
  assert.ok(bridge);
  await setImmediate();
  await assert.rejects(fetch(bridge.environment().XON_HOOK_URL!));
});

test('closing the bridge during metadata wait cannot open a late approval', { timeout: 3000 }, async t => {
  let approvals = 0;
  const bridge = new ClaudePermissionBridge(() => {}, async () => { approvals++; return { allow: false }; });
  await bridge.listen(); t.after(() => bridge.close());
  const env = bridge.environment();
  const send = (hook_event_name: string) => fetch(env.XON_HOOK_URL!, {
    method: 'POST', headers: { authorization: `Bearer ${env.XON_HOOK_TOKEN}` },
    body: JSON.stringify({ hook_event_name, tool_name: 'Bash', tool_use_id: 'pending', tool_input: { command: 'echo example' } }),
  });
  assert.equal((await send('PreToolUse')).status, 200);
  let registered!: () => void;
  const metadataWaiting = new Promise<void>(resolve => { registered = resolve; });
  const timeout = globalThis.setTimeout;
  t.mock.method(globalThis, 'setTimeout', (callback: (...args: any[]) => void, ms?: number, ...args: any[]) => {
    const timer = timeout(callback, ms, ...args);
    if (ms === 500) registered();
    return timer;
  });
  const pending = send('XonPermissionPrompt').catch(() => undefined);
  await metadataWaiting;
  bridge.close(); await pending;
  await new Promise(resolve => timeout(resolve, 550));
  assert.equal(approvals, 0);
});
