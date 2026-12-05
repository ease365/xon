import test from 'node:test';
import assert from 'node:assert/strict';
import { writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { Store } from '../src/storage/store.js';
import { Coordinator } from '../src/domain/coordinator.js';
import { buildServer } from '../src/api/server.js';
import { AgentRegistry } from '../src/adapters/registry.js';
import { CodexAdapter } from '../src/adapters/codex/adapter.js';
import { OpenCodeAdapter } from '../src/adapters/opencode/adapter.js';
import { TraeAdapter } from '../src/adapters/trae/adapter.js';
import type { AgentEvent } from '../src/domain/types.js';
import { FakeAdapter, testWorkspace, until } from './helpers.js';

test('agent selection is validated, durable, routes models and exact resume, and keeps one global slot', async t => {
  const cwd = await testWorkspace(t), path = join(cwd, 'test.sqlite');
  const store = new Store(path);
  const claude = new FakeAdapter(), codex = new FakeAdapter(), opencode = new FakeAdapter();
  for (const [id, adapter] of [['claude', claude], ['codex', codex], ['opencode', opencode]] as const) adapter.listModels = async () => [{ value: `${id}-model`, displayName: id, description: '' }];
  const registry = new AgentRegistry([{ id: 'claude', adapter: claude, available: true }, { id: 'codex', adapter: codex, available: true }, { id: 'opencode', adapter: opencode, available: false }]);
  const coordinator = new Coordinator(store, [{ id: 'p', name: 'P', path: cwd }, { id: 'codex-p', name: 'P', path: cwd, provider: 'codex' }], registry);
  const app = await buildServer(coordinator);
  t.after(async () => { await app.close(); store.close(); });
  const paired = store.pair(store.newPairing().secret, 'Phone'), headers = { authorization: `Bearer ${paired.token}` };
  assert.equal((await app.inject('/v1/host')).statusCode, 401);
  const host = (await app.inject({ url: '/v1/host', headers })).json();
  assert.equal(host.capabilities.agentSelection, true);
  assert.equal(host.agents[2].available, false);
  assert.equal((await app.inject({ url: '/v1/models?provider=codex', headers })).json().models[0].value, 'codex-model');
  assert.equal((await app.inject({ url: '/v1/models?provider=opencode', headers })).statusCode, 503);
  assert.equal((await app.inject({ url: '/v1/models?provider=unknown', headers })).statusCode, 400);
  const create = (provider?: string) => app.inject({ method: 'POST', url: '/v1/conversations', headers, payload: { workspaceId: provider === 'codex' ? 'codex-p' : 'p', title: 'Test', ...(provider ? { provider } : {}) } });
  assert.equal((await create('opencode')).statusCode, 503);
  assert.equal((await create('unknown')).statusCode, 400);
  const a = (await create()).json(), b = (await create('codex')).json();
  assert.equal(a.provider, 'claude'); assert.equal(b.provider, 'codex');
  const send = (id: string, request: string) => app.inject({ method: 'POST', url: `/v1/conversations/${id}/runs`, headers, payload: { clientRequestId: request, text: 'Hello' } });
  await send(b.id, 'one'); await until(() => codex.calls.length === 1);
  assert.equal(claude.calls.length, 0);
  assert.equal((await send(a.id, 'busy')).statusCode, 409);
  codex.emit({ type: 'session.bound', payload: { sessionId: 'exact-codex-session' } });
  codex.finish({ cancelled: false }); await until(() => store.snapshot(b.id).runs[0]?.status === 'completed');
  await send(b.id, 'two'); await until(() => codex.calls.length === 2);
  assert.equal(codex.calls[1]?.sessionId, 'exact-codex-session');
  codex.finish({ cancelled: false }); await until(() => store.snapshot(b.id).runs[1]?.status === 'completed');
  assert.equal((await send(b.id, 'two')).json().replayed, true);
  const reopened = new Store(path);
  assert.equal(reopened.conversation(b.id).provider, 'codex'); assert.equal(reopened.conversation(b.id).providerSessionId, 'exact-codex-session'); reopened.close();
});

async function fakeBinary(t: Parameters<typeof testWorkspace>[0], code: string) {
  const file = join(await testWorkspace(t), 'fake-agent');
  await writeFile(file, `#!${process.execPath}\n${code}`, { mode: 0o700 }); return file;
}
const prelude = `import {createInterface} from 'node:readline';
const send = m => process.stdout.write(JSON.stringify(m)+'\\n');
createInterface({input:process.stdin}).on('line',line=>{const m=JSON.parse(line);const p=m.params??{};
const reply=result=>send({id:m.id,result});`;

test('TRAE routes project conversations, streams new output, handles phone approvals and cancels the exact session', async t => {
  const binary = await fakeBinary(t, prelude + `
const sessionId='trae-session';
const update=(text, session=sessionId)=>send({method:'session/update',params:{sessionId:session,update:{sessionUpdate:'agent_message_chunk',content:{type:'text',text}}}});
if(process.argv.slice(2).join(' ')!=='--permission-mode default acp serve') process.exit(2);
if(m.method==='initialize'){if(m.jsonrpc!=='2.0'||p.protocolVersion!==1)process.exit(2);reply({protocolVersion:1,agentCapabilities:{loadSession:true}});}
if(m.method==='session/new'){if(p.cwd!==process.cwd())process.exit(2);reply({sessionId,modes:{currentModeId:'default'}});}
if(m.method==='session/load'){if(p.sessionId!==sessionId||p.cwd!==process.cwd())process.exit(2);globalThis.resumed=true;update('History replay');reply({});}
if(m.method==='session/prompt'){
  const text=p.prompt[0].text;
  if(p.sessionId!==sessionId||(text==='first')===!!globalThis.resumed)process.exit(2);
  globalThis.active=m.id;globalThis.expected=text;
  update('Unrelated reply','foreign-session');update('Fresh '+text);
  send({id:'permission-1',method:'session/request_permission',params:{sessionId,toolCall:{toolCallId:'test-tool',title:'Edit',rawInput:{path:'test.txt'}},options:[{kind:'allow_always',optionId:'permanent'},{kind:'allow_once',optionId:'once'},{kind:'reject_once',optionId:'deny'}]}});
}
if(m.id==='permission-1'){
  if(globalThis.expected==='stop'){if(m.result.outcome.outcome!=='cancelled'||!globalThis.gotCancel)process.exit(2);send({id:globalThis.active,result:{stopReason:'cancelled'}});}
  else {if(m.result.outcome.optionId!==(globalThis.expected==='first'?'once':'deny'))process.exit(2);send({id:globalThis.active,result:{stopReason:'end_turn'}});}
}
if(m.method==='session/cancel'){if(p.sessionId!==sessionId)process.exit(2);globalThis.gotCancel=true;}
});`);
  const cwd = await testWorkspace(t), store = new Store(join(cwd, 'test.sqlite'));
  const registry = new AgentRegistry([{ id: 'trae', adapter: new TraeAdapter(binary), available: true }]);
  const coordinator = new Coordinator(store, [{ id: 'trae-project', name: 'TRAE Project', path: cwd, provider: 'trae' }], registry);
  const app = await buildServer(coordinator);
  t.after(async () => { await app.close(); store.close(); });
  const paired = store.pair(store.newPairing().secret, 'Phone');
  const headers = { authorization: `Bearer ${paired.token}` };
  const host = (await app.inject({ url: '/v1/host', headers })).json();
  assert.equal(host.agents[0].name, 'TRAE');
  assert.equal(host.agents[0].capabilities.approvalModes, false);
  assert.equal(host.agents[0].capabilities.modelSelection, false);
  assert.equal(host.agents[0].capabilities.historySync, false);
  assert.equal((await app.inject({ url: '/v1/workspaces?provider=trae', headers })).json().workspaces[0].id, 'trae-project');
  assert.deepEqual((await app.inject({ url: '/v1/workspaces', headers })).json().workspaces, []);
  const create = { method: 'POST' as const, url: '/v1/conversations', headers };
  const draft = { workspaceId: 'trae-project', title: 'Test', provider: 'trae' };
  assert.equal((await app.inject({ ...create, payload: { ...draft, model: 'unavailable' } })).statusCode, 409);
  assert.equal((await app.inject({ ...create, payload: { ...draft, approvalMode: 'full' } })).statusCode, 409);
  const { id } = (await app.inject({ ...create, payload: draft })).json();
  for (const [text, allow] of [['first', true], ['second', false], ['stop', null]] as const) {
    const response = await app.inject({ method: 'POST', url: `/v1/conversations/${id}/runs`, headers, payload: { clientRequestId: text, text } });
    assert.equal(response.statusCode, 202);
    const { run } = response.json();
    await until(() => store.run(run.id).status === 'waiting_approval');
    await until(() => store.snapshot(id).messages.some(message => message.role === 'assistant' && message.runId === run.id));
    const snapshot = store.snapshot(id);
    const pending = snapshot.interactions.find(interaction => interaction.runId === run.id)!;
    assert.equal(pending.toolName, 'Edit');
    assert.equal(pending.permissionOptions, undefined);
    assert.equal(snapshot.messages.find(message => message.role === 'assistant' && message.runId === run.id)?.text, `Fresh ${text}`);
    if (allow === null) {
      assert.equal((await app.inject({ method: 'POST', url: `/v1/runs/${run.id}/cancel`, headers })).statusCode, 200);
    } else {
      assert.equal((await app.inject({ method: 'POST', url: `/v1/interactions/${pending.id}/response`, headers, payload: { digest: pending.digest, allow } })).statusCode, 200);
    }
    await until(() => store.run(run.id).status === (allow === null ? 'cancelled' : 'completed'));
  }
  assert.equal(store.conversation(id).providerSessionId, 'trae-session');
  assert.equal(store.snapshot(id).messages.filter(message => message.role === 'assistant').length, 3);
});

test('TRAE refuses a mismatched resume or elevated native permission mode before prompting', async t => {
  for (const result of [{ sessionId: 'wrong' }, { modes: { currentModeId: 'bypass_permissions' } }]) {
    const binary = await fakeBinary(t, prelude + `
if(m.method==='initialize')reply({protocolVersion:1,agentCapabilities:{loadSession:true}});
if(m.method==='session/load')reply(${JSON.stringify(result)});
if(m.method==='session/new'||m.method==='session/prompt')process.exit(2);
});`);
    await assert.rejects(
      new TraeAdapter(binary).start({ cwd: '/tmp', prompt: 'test', sessionId: 'trae-session' }, () => {}, async () => ({ allow: true })),
      result.sessionId ? /session_mismatch/ : /agent_permission_mismatch/,
    );
  }
});

test('Codex protocol waits for turn terminal, bridges approvals/questions and resumes exact thread', async t => {
  const binary = await fakeBinary(t, prelude + `
if(m.method==='initialize')reply({});
if(m.method==='model/list')reply({data:[{model:'test-model',displayName:'Test',isDefault:true}]});
if(m.method==='thread/resume'){if(p.threadId!=='thread-exact'||p.model!=='test-model')process.exit(2);reply({thread:{id:p.threadId},model:p.model});}
if(m.method==='turn/start'){reply({turn:{id:'turn-one'}});send({method:'item/completed',params:{threadId:p.threadId,item:{id:'reasoning',type:'reasoning',summary:['Public summary'],content:['PRIVATE_INTERNAL']}}});send({method:'item/completed',params:{threadId:p.threadId,turnId:'turn-one',item:{id:'message-one',type:'agentMessage',text:'Partial'}}});send({id:80,method:'item/commandExecution/requestApproval',params:{threadId:p.threadId,itemId:'tool',command:'echo test'}});}
if(m.id===80){if(m.result.decision!=='decline')process.exit(2);send({id:81,method:'item/tool/requestUserInput',params:{threadId:'thread-exact',itemId:'question',questions:[{id:'q',question:'Choose?',options:[{label:'A'}]}]}});}
if(m.id===81){if(m.result.answers.q.answers[0]!=='A')process.exit(2);send({method:'turn/completed',params:{threadId:'thread-exact',turn:{id:'turn-one',status:'completed'}}});}
});`);
  const adapter = new CodexAdapter(binary), events: AgentEvent[] = []; let interactions = 0;
  const handle = await adapter.start({ cwd: '/tmp', prompt: 'Test', sessionId: 'thread-exact', model: 'default' }, e => events.push(e), async request => { interactions++; return request.toolName === 'AskUserQuestion' ? { allow: true, answers: { 'Choose?': 'A' } } : { allow: false }; });
  assert.deepEqual(await handle.done, { cancelled: false }); assert.equal(interactions, 2);
  assert.equal(events.find(e => e.type === 'session.bound')?.payload.sessionId, 'thread-exact');
  assert.equal(events.find(e => e.type === 'message.completed')?.payload.text, 'Partial');
  assert.equal(events.find(e => e.type === 'reasoning.completed')?.payload.text, 'Public summary');
  assert.equal(JSON.stringify(events).includes('PRIVATE_INTERNAL'), false);
});

test('OpenCode ignores replay and private thoughts, sets model, bridges approval and completes only on prompt result', async t => {
  const binary = await fakeBinary(t, prelude + `
if(m.method==='initialize')reply({protocolVersion:1,agentCapabilities:{loadSession:true,sessionCapabilities:{delete:{}}}});
if(m.method==='session/new')reply({sessionId:'catalog-only',configOptions:[{id:'model',category:'model',currentValue:'provider/model',options:[{value:'provider/model',name:'Test'}]}]});
if(m.method==='session/delete')reply({});
if(m.method==='session/load'){send({method:'session/update',params:{sessionId:p.sessionId,update:{sessionUpdate:'agent_message_chunk',content:{type:'text',text:'old'}}}});reply({configOptions:[{id:'model',category:'model',currentValue:'provider/model',options:[{value:'provider/model',name:'Test'}]}]});}
if(m.method==='session/set_config_option'){if(p.value!=='provider/model')process.exit(2);reply({});}
if(m.method==='session/prompt'){globalThis.promptId=m.id;send({method:'session/update',params:{sessionId:p.sessionId,update:{sessionUpdate:'agent_thought_chunk',content:{type:'text',text:'private'}}}});send({method:'session/update',params:{sessionId:p.sessionId,update:{sessionUpdate:'agent_message_chunk',content:{type:'text',text:'Fresh'}}}});send({id:80,method:'session/request_permission',params:{sessionId:p.sessionId,toolCall:{toolCallId:'tool',title:'Edit',rawInput:{path:'file'}},options:[{kind:'allow_once',optionId:'allow'},{kind:'reject_once',optionId:'deny'}]}});}
if(m.id===80){if(m.result.outcome.optionId!=='deny')process.exit(2);send({id:globalThis.promptId,result:{stopReason:'end_turn'}});}
});`);
  const adapter = new OpenCodeAdapter(binary), events: AgentEvent[] = []; let interactions = 0;
  const handle = await adapter.start({ cwd: '/tmp', prompt: 'Test', sessionId: 'session-exact', model: 'default' }, e => events.push(e), async () => { interactions++; return { allow: false }; });
  assert.deepEqual(await handle.done, { cancelled: false }); assert.equal(interactions, 1);
  assert.equal(events.find(e => e.type === 'message.completed')?.payload.text, 'Fresh');
  assert.equal(events.some(e => e.type.startsWith('reasoning.')), false);
});

for (const provider of ['codex', 'opencode'] as const) {
  test(`${provider} process exit after an answer fragment is failure, while explicit cancellation is cancelled`, async t => {
    for (const cancel of [false, true]) {
      const binary = await fakeBinary(t, prelude + `
if(m.method==='initialize')reply({protocolVersion:1,agentCapabilities:{}});
if(m.method==='thread/start')reply({thread:{id:'thread-one'},model:'test'});
if(m.method==='session/new')reply({sessionId:'session-one'});
if(m.method==='turn/start'){reply({turn:{id:'turn-one'}});send({method:'item/completed',params:{threadId:'thread-one',item:{type:'agentMessage',id:'part',text:'fragment'}}});${cancel ? '' : 'setTimeout(()=>process.exit(0),20);'}}
if(m.method==='session/prompt'){send({method:'session/update',params:{sessionId:'session-one',update:{sessionUpdate:'agent_message_chunk',content:{type:'text',text:'fragment'}}}});${cancel ? '' : 'setTimeout(()=>process.exit(0),20);'}}
if(m.method==='turn/interrupt')reply({});
});`);
      const adapter = provider === 'codex' ? new CodexAdapter(binary) : new OpenCodeAdapter(binary);
      const handle = await adapter.start({ cwd: '/tmp', prompt: 'Test', sessionId: null }, () => {}, async () => ({ allow: false }));
      if (cancel) { handle.interrupt(); assert.deepEqual(await handle.done, { cancelled: true }); }
      else await assert.rejects(handle.done, /agent_protocol_failed/);
    }
  });
}

test('cancellation holds the handle until the native process actually exits', async t => {
  const binary = await fakeBinary(t, prelude + `
if(m.method==='initialize')reply({});
if(m.method==='thread/start')reply({thread:{id:'thread-one'},model:'test'});
if(m.method==='turn/start')reply({turn:{id:'turn-one'}});
if(m.method==='turn/interrupt')reply({});
});
process.on('SIGINT',()=>setTimeout(()=>process.exit(0),150));`);
  const handle = await new CodexAdapter(binary).start({ cwd: '/tmp', prompt: 'Test', sessionId: null }, () => {}, async () => ({ allow: false }));
  let finished = false; void handle.done.then(() => { finished = true; });
  handle.interrupt();
  await new Promise(resolve => setTimeout(resolve, 30)); assert.equal(finished, false);
  assert.deepEqual(await handle.done, { cancelled: true });
});

for (const provider of ['codex', 'opencode'] as const) {
  test(`${provider} cancellation during initialization never starts a model turn`, async t => {
    const binary = await fakeBinary(t, prelude + `
if(m.method==='initialize'){send({method:'probe/initializing',params:{}});}
if(m.method==='turn/start'||m.method==='session/prompt')process.exit(4);
});`);
    const abort = new AbortController();
    const adapter = provider === 'codex' ? new CodexAdapter(binary) : new OpenCodeAdapter(binary);
    const started = adapter.start({ cwd: '/tmp', prompt: 'Test', sessionId: null, signal: abort.signal }, () => {}, async () => ({ allow: false }));
    const timer = setTimeout(() => abort.abort(), 100);
    await assert.rejects(started, /agent_process_closed/); clearTimeout(timer);
  });
}

test('Codex rejects a non-string native thread ID before binding or prompting', async t => {
  const binary = await fakeBinary(t, prelude + `
if(m.method==='initialize')reply({});
if(m.method==='thread/start')reply({thread:{id:42},model:'test'});
if(m.method==='turn/start')process.exit(3);
});`);
  const events: AgentEvent[] = [];
  await assert.rejects(
    new CodexAdapter(binary).start({ cwd: '/tmp', prompt: 'Test', sessionId: null }, event => events.push(event), async () => ({ allow: false })),
    /invalid_cli_output/,
  );
  assert.deepEqual(events, []);
});
