import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, writeFile, rm, chmod } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { once } from 'node:events';
import type WebSocket from 'ws';
import { Store } from '../src/storage/store.js';
import { readTrace } from '../src/trace.js';
import { Coordinator } from '../src/domain/coordinator.js';
import { buildServer } from '../src/api/server.js';
import { ClaudeAdapter } from '../src/adapters/claude/adapter.js';
import { FakeAdapter, until } from './helpers.js';
import type { AgentEvent } from '../src/domain/types.js';

test('one-turn trace accepts native or Xon session and run or request ID without mixing turns or truncating tools', async t => {
  const store = new Store(':memory:');
  t.after(() => store.close());
  const c = store.createConversation('project', 'Test');
  store.setSession(c.id, 'native-session');
  const first = store.submit(c.id, 'request-1', '语音提问', 'voice_conversation').run;
  for (let i = 0; i < 205; i++) store.record(c.id, first.id, { type: 'tool.started', payload: { toolUseId: `t${i}`, toolName: 'Read', input: { file_path: 'file.txt' } } });
  store.record(c.id, first.id, { type: 'message.completed', payload: { messageId: 'm1', text: 'Final answer' } });
  store.record(c.id, first.id, { type: 'reasoning.completed', payload: { messageId: 'm1', blockIndex: 0, text: 'Public summary' } });
  store.status(first.id, 'completed');
  store.submit(c.id, 'request-2', 'Other turn', 'text');
  const trace = readTrace(store.db, 'native-session', 'request-1');
  assert.equal(trace.traceId, first.id);
  assert.equal(trace.input.source, 'voice_conversation');
  assert.equal(trace.events.filter(e => e.type === 'tool.started').length, 205);
  assert.equal(trace.messages.length, 2);
  assert.equal(trace.coverage.modelReasoning, 'not_recorded');
  assert.equal(trace.coverage.thinkingSummary, 'recorded');
  assert.equal(trace.reasoning[0]!.text, 'Public summary');
  assert.deepEqual(readTrace(store.db, c.id, first.id), trace);
  assert.throws(() => readTrace(store.db, 'wrong-session', first.id), /trace_not_found/);
  assert.throws(() => store.submit(c.id, 'request-1', '语音提问', 'text'), /request_id_conflict/);
  store.db.exec('DROP TABLE reasoning_blocks');
  assert.deepEqual(readTrace(store.db, c.id, first.id).reasoning, []);
});

test('legacy databases migrate without guessing whether old prompts were spoken', async t => {
  const root = await mkdtemp(join(tmpdir(), 'xon-trace-migration-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const path = join(root, 'old.sqlite');
  const old = new DatabaseSync(path);
  old.exec("CREATE TABLE runs(id TEXT PRIMARY KEY,conversationId TEXT,requestId TEXT,prompt TEXT,status TEXT,error TEXT,createdAt TEXT); INSERT INTO runs VALUES('r1','c1','request','old prompt','completed',NULL,'2026-10-18'); PRAGMA user_version=1");
  old.close();
  const store = new Store(path);
  t.after(() => store.close());
  assert.equal(store.run('r1').inputSource, 'unknown');
  assert.equal(store.run('r1').prompt, 'old prompt');
});

test('trace and playback reports require pairing, correlate to a run, and broadcast persisted sequence numbers', async t => {
  const store = new Store(':memory:');
  const coordinator = new Coordinator(store, [{ id: 'project', name: 'Project', path: tmpdir() }], new FakeAdapter());
  const app = await buildServer(coordinator);
  let socket: WebSocket | undefined;
  t.after(async () => {
    if (socket && socket.readyState !== 3) {
      const closed = once(socket, 'close'); socket.terminate(); await closed;
    }
    await app.close(); store.close();
  });
  const c = store.createConversation('project', 'Test');
  const run = store.submit(c.id, 'request', 'Question', 'voice_draft').run;
  store.status(run.id, 'completed');
  const headers = { authorization: `Bearer ${store.pair(store.newPairing().secret, 'Phone').token}` };
  const url = `/v1/traces?sessionId=${c.id}&traceId=${run.id}`;
  assert.equal((await app.inject(url)).statusCode, 401);
  assert.equal((await app.inject({ url, headers })).json().input.source, 'voice_draft');
  socket = await app.injectWS('/v1/events', { headers });
  const delivered: any[] = [];
  socket.on('message', data => delivered.push(JSON.parse(data.toString())));
  socket.send(JSON.stringify({ type: 'subscribe', conversationId: c.id, afterSeq: 1 }));
  await until(() => delivered.some(e => e.type === 'subscribed'));
  const payload = { phase: 'playing', purpose: 'reply', speechId: 'speech-1', step: 2, clientTime: new Date().toISOString() };
  const endpoint = `/v1/runs/${run.id}/speech-events`;
  assert.equal((await app.inject({ method: 'POST', url: endpoint, payload })).statusCode, 401);
  assert.equal((await app.inject({ method: 'POST', url: endpoint, headers, payload })).statusCode, 200);
  await until(() => delivered.some(e => e.type === 'speech.playing'));
  const trace = (await app.inject({ url, headers })).json();
  assert.equal(trace.events.at(-1).seq, delivered.at(-1).seq);
  assert.equal(trace.coverage.speechEvents, 'recorded');
  assert.equal((await app.inject({ method: 'POST', url: endpoint, headers, payload: { ...payload, audio: 'not-allowed' } })).statusCode, 200);
  await until(() => delivered.filter(e => e.type === 'speech.playing').length === 2);
  assert.ok(!JSON.stringify(readTrace(store.db, c.id, run.id)).includes('not-allowed'));
});

test('CLI failures persist safe diagnostics instead of raw stdout or stderr', async t => {
  const root = await mkdtemp(join(tmpdir(), 'xon-cli-diagnostic-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const binary = join(root, 'fake-claude');
  await writeFile(binary, '#!/usr/bin/env node\nprocess.stderr.write("authentication token=DO_NOT_LOG");\nprocess.stdout.write("Bearer DO_NOT_LOG\\n");\nsetTimeout(() => {}, 2000);\n');
  await chmod(binary, 0o700);
  const events: AgentEvent[] = [];
  const adapter = new ClaudeAdapter({ binary });
  const handle = await adapter.start({ cwd: root, prompt: 'test', sessionId: null }, event => events.push(event), async () => ({ allow: false }));
  await assert.rejects(handle.done, /invalid_cli_output/);
  assert.ok(events.some(e => e.type === 'run.diagnostic' && e.payload.stage === 'stdout_json'));
  assert.ok(events.some(e => e.type === 'run.diagnostic' && e.payload.stage === 'process_closed'));
  assert.ok(!JSON.stringify(events).includes('DO_NOT_LOG'));
  assert.ok(!JSON.stringify(events).includes('Bearer'));
});

test('native permission bridge binds the exact call, forwards session-only rules and fails closed without context', async t => {
  const root = await mkdtemp(join(tmpdir(), 'xon-permission-bridge-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const binary = join(root, 'fake-claude');
  await writeFile(binary, `#!/usr/bin/env node
const assert = require('node:assert/strict');
(async () => {
 const send = body => fetch(process.env.XON_HOOK_URL, { method: 'POST', headers: { authorization: 'Bearer ' + process.env.XON_HOOK_TOKEN }, body: JSON.stringify(body) });
 const input = { command: 'npm test', description: 'Run tests' };
 const denied = await send({ hook_event_name: 'XonPermissionPrompt', tool_name: 'Bash', tool_input: input });
 assert.equal(denied.status, 503);
 await send({ hook_event_name: 'PreToolUse', tool_name: 'Bash', tool_use_id: 'native-1', tool_input: input });
 const metadata = await send({ hook_event_name: 'PermissionRequest', tool_name: 'Bash', tool_input: input, permission_suggestions: [{ type: 'addRules', rules: [{ toolName: 'Bash', ruleContent: 'npm test *' }], behavior: 'allow', destination: 'localSettings' }] });
 assert.deepEqual(await metadata.json(), {});
 const response = await send({ hook_event_name: 'XonPermissionPrompt', tool_name: 'Bash', tool_input: { description: 'Run tests', command: 'npm test' } });
 const decision = await response.json();
 assert.equal(decision.behavior, 'allow');
 assert.equal(decision.updatedPermissions[0].destination, 'session');
 assert.deepEqual(decision.updatedInput, { description: 'Run tests', command: 'npm test' });
 process.stdout.write(JSON.stringify({ type: 'result', subtype: 'success', is_error: false }) + '\\n');
})().catch(() => { process.exitCode = 1; });
`);
  await chmod(binary, 0o700);
  const adapter = new ClaudeAdapter({ binary });
  let approvals = 0;
  const handle = await adapter.start({ cwd: root, prompt: 'test', sessionId: null }, () => {}, async request => {
    approvals++;
    assert.equal(request.toolUseId, 'native-1');
    assert.equal(request.permissionOptions![0]!.label, 'Bash(npm test *)');
    return { allow: true, remember: request.permissionOptions![0]!.id };
  });
  await handle.done;
  assert.equal(approvals, 1);
});

test('stream-json input preserves the prompt and mode changes wait for matching control responses', { timeout: 5000 }, async t => {
  const root = await mkdtemp(join(tmpdir(), 'xon-mode-control-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const binary = join(root, 'fake-claude');
  await writeFile(binary, `#!/usr/bin/env node
const assert = require('node:assert/strict');
const {createInterface} = require('node:readline');
assert.equal(process.argv[process.argv.indexOf('--permission-mode')+1], 'auto');
assert.ok(!process.argv.includes('--max-turns'));
assert.ok(!process.argv.includes('--max-budget-usd'));
assert.ok(process.argv.includes('--allow-dangerously-skip-permissions'));
let changes = 0;
forEach();
async function forEach() {
 for await (const line of createInterface({input:process.stdin})) {
  const value=JSON.parse(line);
  if(value.type==='user') {
   assert.equal(value.message.content, 'hello\\n中文');
   process.stdout.write(JSON.stringify({type:'system',subtype:'init',session_id:'native-test',permissionMode:'auto'})+'\\n');
  } else if(value.type==='control_request') {
   assert.equal(value.request.subtype,'set_permission_mode');
   assert.equal(value.request.mode,['bypassPermissions','default','auto'][changes++]);
   if(changes===3)process.stdout.write(JSON.stringify({type:'system',subtype:'status',permissionMode:'default'})+'\\n');
   process.stdout.write(JSON.stringify({type:'control_response',response:{subtype:'success',request_id:value.request_id,response:{}}})+'\\n');
   if(changes===3)process.stdout.write(JSON.stringify({type:'result',subtype:'success',is_error:false})+'\\n');
  }
 }
}
`);
  await chmod(binary, 0o700);
  let ready!: () => void;
  const initialized = new Promise<void>(resolve => { ready = resolve; });
  const events: AgentEvent[] = [];
  const handle = await new ClaudeAdapter({ binary }).start({ cwd: root, prompt: 'hello\n中文', sessionId: null, approvalMode: 'assist' }, event => {
    events.push(event);
    if (event.type === 'approval.mode') ready();
  }, async () => ({ allow: false }));
  t.after(async () => { handle.interrupt(); await handle.done.catch(() => {}); });
  await initialized;
  await handle.setApprovalMode!('full');
  await handle.setApprovalMode!('ask');
  await handle.setApprovalMode!('assist');
  await handle.done;
  assert.deepEqual(events.filter(event => event.type === 'approval.mode').map(event => event.payload.mode), ['assist','full','ask','ask','ask']);
  assert.equal(events.filter(event => event.type === 'approval.mode').at(-1)!.payload.requestedMode, 'assist');
  await assert.rejects(handle.setApprovalMode!('full'), /approval_mode_task_ended/);
});
