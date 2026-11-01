// Real installed Pi + local fake OpenAI endpoint. No model/cloud requests or
// production configuration, credentials, pairing, history or files are used.
// Run after build: node scripts/verify-pi-local.mjs /absolute/path/to/pi
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { mkdtemp, mkdir, writeFile, readFile, rm, readdir } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, isAbsolute } from 'node:path';
import { PiAdapter } from '../server/dist/src/adapters/pi/adapter.js';

const binary = process.argv[2];
if (!binary || !isAbsolute(binary)) throw new Error('Usage: node scripts/verify-pi-local.mjs /absolute/path/to/pi');
const root = await mkdtemp(join(tmpdir(), 'xon-pi-local-'));
const agentDir = join(root, 'agent'), cwd = join(root, 'project');
await mkdir(agentDir); await mkdir(cwd);
const prior = new Map(['PI_CODING_AGENT_DIR', 'PI_CODING_AGENT_SESSION_DIR'].map(key => [key, process.env[key]]));
process.env.PI_CODING_AGENT_DIR = agentDir;
process.env.PI_CODING_AGENT_SESSION_DIR = join(agentDir, 'sessions');
const requests = [];
let serverError;
const server = createServer(async (req, res) => {
  try {
    assert.equal(req.url, '/v1/chat/completions');
    assert.equal(req.headers.authorization, 'Bearer xon-local-test');
    let text = ''; for await (const chunk of req) text += chunk;
    const body = JSON.parse(text); requests.push(body);
    const user = [...body.messages].reverse().find(m => m.role === 'user');
    const prompt = typeof user?.content === 'string' ? user.content : JSON.stringify(user?.content);
    if (prompt?.includes('WAIT_CANCEL')) { req.on('close', () => res.end()); return; }
    const afterTool = body.messages.at(-1)?.role === 'tool';
    let content = '口语讲解', tool;
    if (prompt?.includes('CREATE_ALLOWED') || prompt?.includes('CREATE_DENIED')) {
      const allow = prompt.includes('CREATE_ALLOWED');
      assert.equal(body.model, allow ? 'alternate-model' : 'local-model');
      if (afterTool) content = allow ? '已完成允许的写入。' : '已拒绝写入。';
      else tool = { index: 0, id: allow ? 'allowed-call' : 'denied-call', type: 'function', function: {
        name: 'write', arguments: JSON.stringify({ path: allow ? 'allowed.txt' : 'denied.txt', content: 'xon-local-test' }),
      } };
    }
    if (prompt?.includes('RESUME_CHECK')) {
      assert.ok(body.messages.some(m => JSON.stringify(m).includes('CREATE_ALLOWED')));
      assert.equal(body.model, 'local-model');
      content = '精确续聊成功。';
    }
    res.writeHead(200, { 'Content-Type': 'text/event-stream' });
    const chunk = (delta, finish_reason = null) => res.write(`data: ${JSON.stringify({ id: 'xon-local', object: 'chat.completion.chunk', model: 'local-model', choices: [{ index: 0, delta, finish_reason }] })}\n\n`);
    chunk({ role: 'assistant' });
    chunk(tool ? { tool_calls: [tool] } : { content });
    chunk({}, tool ? 'tool_calls' : 'stop');
    res.end('data: [DONE]\n\n');
  } catch (error) { serverError = error; res.writeHead(500); res.end('Local test failed'); }
});
await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
const port = server.address().port;
const settings = { defaultProvider: 'xon-local', defaultModel: 'local-model', defaultThinkingLevel: 'off', enableAutoCompaction: false, enableAutoRetry: false };
await writeFile(join(agentDir, 'settings.json'), JSON.stringify(settings), { mode: 0o600 });
await writeFile(join(agentDir, 'models.json'), JSON.stringify({ providers: {
  'xon-local': { baseUrl: `http://127.0.0.1:${port}/v1`, api: 'openai-completions', apiKey: 'xon-local-test', models: [
    { id: 'local-model', name: 'Xon local test', reasoning: false, input: ['text'], contextWindow: 32768, maxTokens: 2048 },
    { id: 'alternate-model', name: 'Xon alternate test', reasoning: false, input: ['text'], contextWindow: 32768, maxTokens: 2048 },
  ] },
} }), { mode: 0o600 });
const adapter = new PiAdapter(binary);
let handle, narrator;
const deadline = async promise => {
  let timer;
  try { return await Promise.race([promise, new Promise((_, reject) => { timer = setTimeout(() => { handle?.interrupt(); reject(new Error('Local Pi verification timed out')); }, 30000); })]); }
  finally { clearTimeout(timer); }
};
try {
  const catalog = await deadline(adapter.listModels());
  assert.equal(catalog.find(m => m.value === 'default')?.resolvedModel, 'xon-local/local-model');
  assert.ok(catalog.some(m => m.value === 'xon-local/local-model'));
  assert.equal(requests.length, 0);
  assert.deepEqual(await readdir(join(agentDir, 'sessions')).catch(() => []), []);
  console.log('Pi real CLI: model catalog is ephemeral and makes no model request');
  let nativeId, decisions = 0;
  const events = [];
  handle = await deadline(adapter.start({ cwd, prompt: 'CREATE_ALLOWED', sessionId: null, approvalMode: 'ask', model: 'xon-local/alternate-model' }, e => {
    events.push(e); if (e.type === 'session.bound') nativeId = e.payload.sessionId;
  }, async tool => { assert.equal(tool.toolName, 'Write'); assert.equal(tool.input.file_path, 'allowed.txt'); decisions++; return { allow: true }; }));
  assert.deepEqual(await deadline(handle.done), { cancelled: false });
  assert.equal(decisions, 1);
  assert.equal(await readFile(join(cwd, 'allowed.txt'), 'utf8'), 'xon-local-test');
  assert.ok(events.some(e => e.type === 'message.completed'));
  assert.ok(nativeId);
  console.log('Pi real CLI: streamed response, permission bridge, allowed tool and final settlement passed');

  handle = await deadline(adapter.start({ cwd, prompt: 'RESUME_CHECK', sessionId: nativeId, approvalMode: 'ask', model: 'default' }, e => {
    if (e.type === 'session.bound') assert.equal(e.payload.sessionId, nativeId);
  }, async () => ({ allow: false })));
  assert.deepEqual(await deadline(handle.done), { cancelled: false });
  assert.equal(await readFile(join(agentDir, 'settings.json'), 'utf8'), JSON.stringify(settings));
  console.log('Pi real CLI: exact native session resumes with prior context and restores default model without changing settings');

  handle = await deadline(adapter.start({ cwd, prompt: 'CREATE_DENIED', sessionId: null, approvalMode: 'ask' }, () => {}, async tool => {
    assert.equal(tool.toolName, 'Write'); decisions++; return { allow: false };
  }));
  assert.deepEqual(await deadline(handle.done), { cancelled: false });
  assert.equal(decisions, 2);
  await assert.rejects(readFile(join(cwd, 'denied.txt')), { code: 'ENOENT' });
  console.log('Pi real CLI: rejected tool does not write a file');

  const abort = new AbortController();
  narrator = await deadline(adapter.openNarrator('xon-local/local-model', abort.signal));
  let spoken = '';
  await deadline(narrator.generate('请转述测试片段', text => { spoken += text; }));
  assert.equal(spoken, '口语讲解');
  assert.ok(!requests.at(-1).tools?.length);
  await narrator.close(); narrator = undefined;
  console.log('Pi real CLI: independent ephemeral narrator has no tools');

  const before = requests.length;
  handle = await deadline(adapter.start({ cwd, prompt: 'WAIT_CANCEL', sessionId: null, approvalMode: 'ask' }, () => {}, async () => ({ allow: false })));
  await deadline((async () => { while (requests.length === before) await new Promise(resolve => setTimeout(resolve, 20)); })());
  handle.interrupt();
  assert.deepEqual(await deadline(handle.done), { cancelled: true });
  console.log('Pi real CLI: cancellation waits for child process cleanup');
  assert.ifError(serverError);
  console.log('All Pi real-CLI/local-fake-API checks passed. No real model or cloud service was called.');
} finally {
  handle?.interrupt(); await handle?.done.catch(() => {}); await narrator?.close();
  server.closeAllConnections(); await new Promise(resolve => server.close(resolve));
  for (const [key, value] of prior) { if (value === undefined) delete process.env[key]; else process.env[key] = value; }
  await rm(root, { recursive: true, force: true });
}
