import test from 'node:test';
import assert from 'node:assert/strict';
import { writeFile, chmod } from 'node:fs/promises';
import { join } from 'node:path';
import { ModelTelemetry } from '../src/adapters/claude/telemetry.js';
import { ClaudeAdapter } from '../src/adapters/claude/adapter.js';
import { Store } from '../src/storage/store.js';
import { readTrace } from '../src/trace.js';
import { testWorkspace } from './helpers.js';
import type { AgentEvent } from '../src/domain/types.js';

const record = (name: string, attrs: Record<string, unknown>) => ({
  body: { stringValue: `claude_code.${name}` },
  attributes: Object.entries(attrs).map(([key, value]) => ({ key, value: { stringValue: value } })),
});
const batch = (...records: unknown[]) => ({ resourceLogs: [{ resource: { attributes: [{ key: 'account', value: { stringValue: 'private-account' } }] }, scopeLogs: [{ logRecords: records }] }] });

test('persistent-session telemetry keeps each turn budget and duplicate tracking independent, including delayed exports', () => {
  const capture = new ModelTelemetry(), scopeFor = (at: unknown) => String(at);
  const input = (id: string, turn: string) => record('api_request_body', { request_body_id: id, 'event.timestamp': turn, body: 'x'.repeat(40000) });
  const first = capture.consume(batch(...Array.from({ length: 101 }, (_, i) => input(`call${i}`, 'first'))), scopeFor);
  assert.equal(first.at(-1)!.payload.body, '');
  assert.equal(first.at(-1)!.payload.bodyTruncated, true);
  const second = capture.consume(batch(input('call0', 'second')), scopeFor);
  assert.equal(String(second[0]!.payload.body).length, 40000);
  assert.deepEqual(capture.consume(batch(input('call0', 'first')), scopeFor), []);
  assert.equal(capture.consume(batch(input('late', 'first')), scopeFor)[0]!.payload.body, '');
});

test('native request/response IDs survive batching, duplicate exports and private trace storage', () => {
  const capture = new ModelTelemetry();
  const input = batch(
    record('user_prompt', { prompt: 'not an API record' }),
    record('api_request_body', { request_body_id: 'call1', model: 'test-model', body: JSON.stringify({ messages: [{ role: 'user', content: 'Question' }], metadata: { user_id: 'private-account' }, api_key: 'secret-key' }) }),
    record('api_response_body', { request_body_id: 'call1', request_id: 'req1', 'message.id': 'msg1', body: JSON.stringify({ content: [{ type: 'text', text: 'Answer' }], usage: { output_tokens: 2 }, stop_reason: 'end_turn' }) }),
  );
  const events = capture.consume(input);
  assert.deepEqual(events.map(e => e.type), ['model.request', 'model.response']);
  assert.equal(events[0]!.payload.callId, events[1]!.payload.callId);
  assert.equal(events[1]!.payload.requestId, 'req1');
  assert.deepEqual(events[1]!.payload.usage, { output_tokens: 2 });
  assert.doesNotMatch(JSON.stringify(events), /private-account|secret-key/);
  assert.deepEqual(capture.consume(input), []);
  const store = new Store(':memory:');
  try {
    const c = store.createConversation('p', 'Test'), run = store.submit(c.id, 'request', 'Question').run;
    for (const event of events) store.record(c.id, run.id, event);
    const trace = readTrace(store.db, c.id, run.id);
    assert.equal(trace.coverage.modelApi, 'recorded');
    assert.equal(trace.events[1].payload.callId, 'call1');
    const other = store.createConversation('p', 'Other');
    assert.throws(() => readTrace(store.db, other.id, run.id), /trace_not_found/);
  } finally { store.close(); }
});

test('oversized or natively truncated bodies are marked; missing responses and errors are not paired by guessing', () => {
  const capture = new ModelTelemetry();
  const events = capture.consume(batch(
    record('api_request_body', { request_body_id: 'retry1', body: 'x'.repeat(100000), body_truncated: 'true' }),
    record('api_request_body', { request_body_id: 'retry2', body: '{}' }),
    record('api_response_body', { request_body_id: 'retry2', body: '{}' }),
    record('api_error', { 'event.sequence': '9', status_code: '429', error: 'private provider error' }),
  ));
  assert.equal(String(events[0]!.payload.body).length, 40000);
  assert.equal(events[0]!.payload.bodyTruncated, true);
  assert.equal(events[2]!.payload.callId, 'retry2');
  assert.equal(events[3]!.type, 'model.error');
  assert.equal(events[3]!.payload.statusCode, 429);
  assert.doesNotMatch(JSON.stringify(events), /private provider error/);
});

test('adapter routes native telemetry to its authenticated loopback bridge without contaminating CLI output', async t => {
  const root = await testWorkspace(t), binary = join(root, 'fake-claude');
  await writeFile(binary, `#!/usr/bin/env node
const records=${JSON.stringify(batch(record('api_request_body', { request_body_id: 'call1', body: '{"model":"test"}' }), record('api_response_body', { request_body_id: 'call1', body: '{"content":[]}' })))};
let input='';process.stdin.on('data',async chunk=>{input+=chunk;if(!input.includes('\\n'))return;process.stdin.pause();
const url=process.env.OTEL_EXPORTER_OTLP_LOGS_ENDPOINT;
const denied=await fetch(url,{method:'POST',body:'{}'});
if(denied.status!==401)process.exit(8);
const result=await fetch(url,{method:'POST',headers:{Authorization:'Bearer '+process.env.XON_HOOK_TOKEN},body:JSON.stringify(records)});
if(result.status!==200)process.exit(9);
console.log(JSON.stringify({type:'result',subtype:'success',is_error:false,usage:{output_tokens:1}}));process.exit(0);});
`, { mode: 0o700 });
  await chmod(binary, 0o700);
  const events: AgentEvent[] = [];
  const handle = await new ClaudeAdapter({ binary }).start({ cwd: root, prompt: 'Mock', sessionId: null }, event => events.push(event), async () => ({ allow: false }));
  await handle.done;
  assert.deepEqual(events.filter(e => e.type.startsWith('model.')).map(e => e.type), ['model.request', 'model.response']);
});
