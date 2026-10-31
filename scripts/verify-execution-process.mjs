// A real CLI against a loopback fake Messages API: no model usage or credentials.
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { mkdtemp, writeFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { ClaudeAdapter } from '../server/dist/src/adapters/claude/adapter.js';

const root = await mkdtemp(join(tmpdir(), 'xon-execution-check-'));
const twoTurns = process.argv.includes('--two-turns');
const backgroundMode = twoTurns || process.argv.includes('--background');
const path = join(root, 'sample.txt');
await writeFile(path, 'LOCAL_TOOL_RESULT');
let calls = 0, toolResultSeen = false;
const server = createServer(async (req, res) => {
  let raw = ''; for await (const chunk of req) raw += chunk;
  if (req.url?.includes('count_tokens')) { res.writeHead(200, { 'content-type': 'application/json' }).end('{"input_tokens":1}'); return; }
  if (!req.url?.includes('/messages')) { res.writeHead(200, { 'content-type': 'application/json' }).end('{}'); return; }
  const input = JSON.parse(raw);
  calls++;
  toolResultSeen ||= input.messages?.some(m => Array.isArray(m.content) && m.content.some(b => b.type === 'tool_result')) ?? false;
  const tool = calls === 1;
  const message = { id: `msg_local_${calls}`, type: 'message', role: 'assistant', model: 'claude-test', content: [], stop_reason: null, stop_sequence: null, usage: { input_tokens: 1, output_tokens: 0 } };
  const block = tool ? { type: 'tool_use', id: 'tool_local_read', name: backgroundMode ? 'Bash' : 'Read', input: {} } : { type: 'text', text: '' };
  const delta = tool ? { type: 'input_json_delta', partial_json: JSON.stringify(backgroundMode
    ? { command: twoTurns ? 'sleep 60' : 'sleep 5', run_in_background: true, timeout: 90000, description: 'Local background verification' }
    : { file_path: path }) } : { type: 'text_delta', text: 'LOCAL_MOCK_FINISHED' };
  res.writeHead(200, { 'content-type': 'text/event-stream', 'request-id': `req_local_${calls}` });
  for (const event of [
    { type: 'message_start', message },
    { type: 'content_block_start', index: 0, content_block: block },
    { type: 'content_block_delta', index: 0, delta },
    { type: 'content_block_stop', index: 0 },
    { type: 'message_delta', delta: { stop_reason: tool ? 'tool_use' : 'end_turn', stop_sequence: null }, usage: { output_tokens: 3 } },
    { type: 'message_stop' },
  ]) res.write(`event: ${event.type}\ndata: ${JSON.stringify(event)}\n\n`);
  res.end();
});
await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
Object.assign(process.env, {
  ANTHROPIC_API_KEY: 'xon-local-mock-only', ANTHROPIC_AUTH_TOKEN: '', CLAUDE_CODE_OAUTH_TOKEN: '',
  ANTHROPIC_BASE_URL: `http://127.0.0.1:${server.address().port}`,
  CLAUDE_CONFIG_DIR: join(root, 'cli-config'), CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: '1',
  HTTP_PROXY: '', HTTPS_PROXY: '', ALL_PROXY: '', http_proxy: '', https_proxy: '', all_proxy: '',
  NO_PROXY: 'localhost,127.0.0.1', no_proxy: 'localhost,127.0.0.1',
});
const events = [];
const adapter = new ClaudeAdapter({ binary: process.argv.slice(2).find(arg => !arg.startsWith('--')) ?? 'claude' });
let handle, timer, sessionId;
try {
  handle = await adapter.start(
    { cwd: root, prompt: 'Read sample.txt and answer.', sessionId: null, approvalMode: 'ask', model: 'claude-test' },
    event => { events.push(event); if (event.type === 'session.bound') sessionId = event.payload.sessionId; }, async () => ({ allow: true }));
  timer = setTimeout(() => { void adapter.shutdown(); }, 30000);
  assert.deepEqual(await handle.done, { cancelled: false });
  if (twoTurns) {
    assert.equal(adapter.backgroundStatus(sessionId)?.count, 1);
    assert.ok(adapter.backgroundStatus(sessionId)?.tasks?.[0]?.name.includes('Local background verification'));
    assert.equal(adapter.backgroundStatus(sessionId)?.tasks?.[0]?.kind, 'command');
    const second = await adapter.start({ cwd: root, prompt: 'Continue the conversation.', sessionId, approvalMode: 'full', model: 'sonnet' },
      event => events.push(event), async () => ({ allow: true }));
    assert.deepEqual(await second.done, { cancelled: false });
    assert.equal(adapter.backgroundStatus(sessionId)?.count, 1);
  }
  // OTel may flush after the foreground result while the native session lives.
  const telemetryDeadline = Date.now() + 5000;
  while (events.filter(e => e.type === 'model.response').length < calls && Date.now() < telemetryDeadline) {
    await new Promise(resolve => setTimeout(resolve, 20));
  }
  const requests = events.filter(e => e.type === 'model.request');
  const responses = events.filter(e => e.type === 'model.response');
  if (backgroundMode) {
    assert.ok(calls >= 2);
    assert.ok(events.some(e => e.type === 'run.progress' && e.payload.phase === 'waiting_background' && e.payload.backgroundTasks === 1));
    assert.ok(events.some(e => e.type === 'run.progress' && e.payload.phase === 'finalizing'));
  } else assert.equal(calls, 2);
  assert.equal(toolResultSeen, true);
  assert.equal(requests.length, calls); assert.equal(responses.length, calls);
  assert.equal(events.filter(e => e.type === 'tool.started').length, 1);
  assert.equal(events.filter(e => e.type === 'tool.completed').length, 1);
  for (const request of requests) assert.ok(responses.some(e => e.payload.callId === request.payload.callId));
  console.log(JSON.stringify({ localModelRequests: calls, pairedResponses: responses.length, toolStarted: 1, toolCompleted: 1, toolResultInNextRequest: toolResultSeen,
    backgroundWaiting: events.some(e => e.type === 'run.progress' && e.payload.phase === 'waiting_background'), twoForegroundTurnsCompleted: twoTurns,
    backgroundStillRunning: twoTurns && adapter.backgroundStatus(sessionId)?.count === 1, realModelUsage: false }));
} finally {
  clearTimeout(timer); await adapter.shutdown(); server.closeAllConnections(); server.close(); await rm(root, { recursive: true, force: true });
}
