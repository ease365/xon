// Real Claude CLI, synthetic conversation and a loopback fake API. No paid call.
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { queryClaudeTitle } from '../server/dist/src/adapters/claude/title.js';

const root = await mkdtemp(join(tmpdir(), 'xon-title-check-'));
let calls = 0, tools = 0;
const server = createServer(async (req, res) => {
  let raw = ''; for await (const chunk of req) raw += chunk;
  if (req.url?.includes('count_tokens')) { res.writeHead(200, { 'content-type': 'application/json' }).end('{"input_tokens":1}'); return; }
  if (!req.url?.includes('/messages')) { res.writeHead(200, { 'content-type': 'application/json' }).end('{}'); return; }
  const input = JSON.parse(raw);
  calls++; tools += input.tools?.length ?? 0;
  assert.ok(input.max_tokens <= 1024);
  assert.ok(JSON.stringify(input.messages).includes('优化聊天页面'));
  const message = { id: 'msg_title_local', type: 'message', role: 'assistant', model: 'claude-test', content: [], stop_reason: null, stop_sequence: null, usage: { input_tokens: 1, output_tokens: 0 } };
  res.writeHead(200, { 'content-type': 'text/event-stream' });
  for (const event of [
    { type: 'message_start', message },
    { type: 'content_block_start', index: 0, content_block: { type: 'text', text: '' } },
    { type: 'content_block_delta', index: 0, delta: { type: 'text_delta', text: '聊天页面布局优化' } },
    { type: 'content_block_stop', index: 0 },
    { type: 'message_delta', delta: { stop_reason: 'end_turn', stop_sequence: null }, usage: { output_tokens: 8 } },
    { type: 'message_stop' },
  ]) res.write(`event: ${event.type}\ndata: ${JSON.stringify(event)}\n\n`);
  res.end();
});
await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
Object.assign(process.env, {
  ANTHROPIC_API_KEY: 'xon-local-mock-only', ANTHROPIC_AUTH_TOKEN: '', CLAUDE_CODE_OAUTH_TOKEN: '',
  ANTHROPIC_BASE_URL: `http://127.0.0.1:${server.address().port}`,
  CLAUDE_CONFIG_DIR: join(root, 'cli-config'),
  HTTP_PROXY: '', HTTPS_PROXY: '', ALL_PROXY: '', http_proxy: '', https_proxy: '', all_proxy: '',
  NO_PROXY: 'localhost,127.0.0.1', no_proxy: 'localhost,127.0.0.1',
});
try {
  const title = await queryClaudeTitle(process.argv[2] ?? 'claude', { question: '优化聊天页面', answer: '已调整输入框', model: 'claude-test' }, new AbortController().signal, 30000);
  assert.equal(title, '聊天页面布局优化');
  assert.equal(calls, 1); assert.equal(tools, 0);
  console.log(JSON.stringify({ title, modelRequests: calls, exposedTools: tools, realModelUsage: false }));
} finally {
  server.closeAllConnections(); server.close(); await rm(root, { recursive: true, force: true });
}
