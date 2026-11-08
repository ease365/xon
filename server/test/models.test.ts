import test from 'node:test';
import assert from 'node:assert/strict';
import { writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { Store } from '../src/storage/store.js';
import { Coordinator } from '../src/domain/coordinator.js';
import { buildServer } from '../src/api/server.js';
import { queryClaudeModels } from '../src/adapters/claude/models.js';
import { ClaudeAdapter } from '../src/adapters/claude/adapter.js';
import { FakeAdapter, until, testWorkspace } from './helpers.js';

test('existing conversations and runs migrate to the computer default without rewriting history', async t => {
  const path = join(await testWorkspace(t), 'legacy.sqlite');
  let store = new Store(path);
  const c = store.createConversation('p', 'Legacy');
  const run = store.submit(c.id, 'old', 'Preserved').run;
  store.db.exec('ALTER TABLE conversations DROP COLUMN model; ALTER TABLE runs DROP COLUMN model; PRAGMA user_version=5');
  store.close();
  store = new Store(path);
  assert.equal(store.conversation(c.id).model, 'default');
  assert.equal(store.run(run.id).model, 'default');
  assert.equal(store.run(run.id).prompt, 'Preserved');
  assert.equal(store.snapshot(c.id).messages.length, 1);
  store.close();
});

test('model preference is durable; each run freezes its model and idempotent retries keep it', async t => {
  const path = join(await testWorkspace(t), 'test.sqlite');
  let store = new Store(path);
  const c = store.createConversation('p', 'Models', 'sonnet');
  const first = store.submit(c.id, 'one', 'First', 'text', 'ask', 'sonnet').run;
  store.setModel(c.id, 'opus');
  assert.equal(store.run(first.id).model, 'sonnet');
  assert.equal(store.submit(c.id, 'one', 'First', 'text', 'ask', 'sonnet').replayed, true);
  assert.throws(() => store.submit(c.id, 'one', 'First', 'text', 'ask', 'opus'), /request_id_conflict/);
  store.status(first.id, 'completed');
  store.record(c.id, first.id, { type: 'model.effective', payload: { model: 'claude-sonnet-test' } });
  const second = store.submit(c.id, 'two', 'Continue').run;
  assert.equal(second.model, 'opus');
  store.close(); store = new Store(path);
  assert.equal(store.conversation(c.id).model, 'opus');
  assert.equal(store.snapshot(c.id).runs[0]!.effectiveModel, 'claude-sonnet-test');
  assert.equal(store.run(second.id).model, 'opus');
  store.close();
});

test('paired model API and resumed turns carry the selected model without changing the active run', async t => {
  const store = new Store(':memory:');
  const adapter = new FakeAdapter();
  const coordinator = new Coordinator(store, [{ id: 'p', name: 'P', path: await testWorkspace(t) }], adapter);
  const app = await buildServer(coordinator);
  t.after(async () => { await app.close(); store.close(); });
  const device = store.pair(store.newPairing().secret, 'Phone');
  const headers = { authorization: `Bearer ${device.token}` };
  adapter.listModels = async () => [{ value: 'sonnet', displayName: 'Sonnet', description: 'test' }];
  assert.equal((await app.inject('/v1/models')).statusCode, 401);
  assert.equal((await app.inject({ url: '/v1/models', headers })).json().models[0].value, 'sonnet');
  adapter.listModels = async () => { throw new Error('private provider detail'); };
  assert.deepEqual((await app.inject({ url: '/v1/models', headers })).json(), { error: 'models_unavailable' });
  const created = await app.inject({ method: 'POST', url: '/v1/conversations', headers, payload: { workspaceId: 'p', title: 'Test', model: 'sonnet' } });
  assert.equal(created.statusCode, 201);
  const id = created.json().id;
  const send = (requestId: string, model?: string) => app.inject({ method: 'POST', url: `/v1/conversations/${id}/runs`, headers, payload: { clientRequestId: requestId, text: 'Continue', ...(model ? { model } : {}) } });
  const first = await send('one', 'sonnet');
  assert.equal(first.statusCode, 202);
  await until(() => adapter.calls.length === 1);
  assert.equal(adapter.calls[0]!.model, 'sonnet');
  adapter.emit({ type: 'session.bound', payload: { sessionId: 'native-session' } });
  const set = (model: string) => app.inject({ method: 'PUT', url: `/v1/conversations/${id}/model`, headers, payload: { model } });
  assert.equal((await set('--bad\nmodel')).statusCode, 400);
  assert.equal((await set('opus')).statusCode, 200);
  assert.equal(store.run(first.json().run.id).model, 'sonnet');
  adapter.finish({ cancelled: false });
  await until(() => store.run(first.json().run.id).status === 'completed');
  const second = await send('two');
  await until(() => adapter.calls.length === 2);
  assert.equal(adapter.calls[1]!.model, 'opus');
  assert.equal(adapter.calls[1]!.sessionId, 'native-session');
  assert.equal(second.json().run.model, 'opus');
  assert.equal((await app.inject({ url: `/v1/conversations/${id}/snapshot`, headers })).json().conversation.model, 'opus');
});

test('native initialization reads only the model catalog and sends no user prompt', async t => {
  const root = await testWorkspace(t), binary = join(root, 'fake-claude');
  await writeFile(binary, `#!${process.execPath}
const readline = require('node:readline');
readline.createInterface({input:process.stdin}).on('line', line => {
 const v=JSON.parse(line);
 if(v.type!=='control_request'||v.request.subtype!=='initialize') process.exit(4);
 console.log(JSON.stringify({type:'control_response',response:{subtype:'success',request_id:v.request_id,response:{account:{secret:'NEVER_RETURN'},models:[{value:'sonnet',displayName:'Sonnet',description:'Model',resolvedModel:'claude-sonnet-test',secret:'NEVER_RETURN'},{value:'sonnet',displayName:'Duplicate'},{value:'--bad',displayName:'Invalid'}]}}}));
});`, { mode: 0o700 });
  assert.deepEqual(await queryClaudeModels(binary), [{ value: 'sonnet', displayName: 'Sonnet', description: 'Model', resolvedModel: 'claude-sonnet-test' }]);
  await writeFile(binary, `#!${process.execPath}\nsetInterval(()=>{},1000);`, { mode: 0o700 });
  await assert.rejects(queryClaudeModels(binary, 100), /models_timeout/);
  await assert.rejects(queryClaudeModels(join(root, 'missing')), /models_unavailable/);
});

test('Claude model catalog enables gateway discovery by default and preserves an explicit opt-out', async t => {
  const keys = ['ANTHROPIC_BASE_URL', 'CLAUDE_CODE_ENABLE_GATEWAY_MODEL_DISCOVERY'];
  const previous = keys.map(key => [key, process.env[key]] as const);
  t.after(() => {
    for (const [key, value] of previous) {
      if (value === undefined) delete process.env[key];
      else process.env[key] = value;
    }
  });
  for (const key of keys) delete process.env[key];
  const binary = join(await testWorkspace(t), 'fake-claude');
  await writeFile(binary, `#!${process.execPath}
const readline = require('node:readline');
readline.createInterface({input:process.stdin}).once('line', line => {
  const { request_id } = JSON.parse(line);
  const value = process.env.CLAUDE_CODE_ENABLE_GATEWAY_MODEL_DISCOVERY ?? 'unset';
  const models = [{ value, displayName: 'Discovery flag' }];
  console.log(JSON.stringify({ type:'control_response', response:{ subtype:'success', request_id, response:{ models } } }));
});`, { mode: 0o700 });

  assert.equal((await queryClaudeModels(binary))[0]?.value, 'unset');
  process.env.ANTHROPIC_BASE_URL = 'http://127.0.0.1:1';
  assert.equal((await queryClaudeModels(binary))[0]?.value, '1');
  assert.equal(process.env.CLAUDE_CODE_ENABLE_GATEWAY_MODEL_DISCOVERY, undefined);
  process.env.CLAUDE_CODE_ENABLE_GATEWAY_MODEL_DISCOVERY = '0';
  assert.equal((await queryClaudeModels(binary))[0]?.value, '0');
});

test('CLI starts selected and default models explicitly even when resuming', async t => {
  const root = await testWorkspace(t), binary = join(root, 'fake-run');
  await writeFile(binary, `#!${process.execPath}
const readline=require('node:readline');
readline.createInterface({input:process.stdin}).on('line',line=>{
 const v=JSON.parse(line);if(v.type!=='user')return;
 const model=process.argv[process.argv.indexOf('--model')+1];
 const session=process.argv[process.argv.indexOf('--resume')+1];
 console.log(JSON.stringify({type:'system',subtype:'init',session_id:session,model}));
 console.log(JSON.stringify({type:'result',subtype:'success',is_error:false}));
});`, { mode: 0o700 });
  for (const model of ['sonnet', undefined]) {
    const events: {type: string; payload: Record<string, unknown>}[] = [];
    const handle = await new ClaudeAdapter({ binary }).start({ cwd: root, prompt: 'Test', sessionId: 'existing', model }, event => events.push(event), async () => ({ allow: false }));
    await handle.done;
    assert.equal(events.find(e => e.type === 'session.bound')!.payload.sessionId, 'existing');
    assert.equal(events.find(e => e.type === 'model.effective')!.payload.model, model ?? 'default');
  }
});
