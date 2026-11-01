import test from 'node:test';
import assert from 'node:assert/strict';
import { writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { PiAdapter } from '../src/adapters/pi/adapter.js';
import permissionGate from '../src/adapters/pi/permission-gate.mjs';
import { AgentRegistry } from '../src/adapters/registry.js';
import { Coordinator } from '../src/domain/coordinator.js';
import { Store } from '../src/storage/store.js';
import { buildServer } from '../src/api/server.js';
import type { AgentEvent } from '../src/domain/types.js';
import { testWorkspace, FakeAdapter, until } from './helpers.js';

async function binary(t: test.TestContext, handler: string, ready = true) {
  const path = join(await testWorkspace(t), 'pi.mjs');
  await writeFile(path, `#!${process.execPath}
import {createInterface} from 'node:readline';
const args=process.argv.slice(2), token=process.env.XON_PI_PERMISSION_TOKEN;
const send=m=>process.stdout.write(JSON.stringify(m)+'\\n');
const model={provider:'test',id:'model',name:'Test'};
if(token&&${ready})send({type:'extension_ui_request',method:'setStatus',statusKey:'xon-permission-gate',statusText:token});
const complete=(text='Answer',stopReason='stop')=>{
send({type:'message_end',message:{role:'assistant',content:[{type:'text',text},{type:'thinking',thinking:'PRIVATE_THINKING'}],stopReason}});
send({type:'agent_settled',aborted:false});};
createInterface({input:process.stdin}).on('line',line=>{const m=JSON.parse(line);
const reply=data=>send({id:m.id,type:'response',command:m.type,success:true,data});
if(m.type==='get_state')reply({sessionId:args.includes('--session')?args[args.indexOf('--session')+1]:'new-session',model});
else if(m.type==='set_model')reply({provider:m.provider,id:m.modelId});
else {${handler}}
});`, { mode: 0o700 });
  return path;
}
const request = { cwd: '/tmp', prompt: 'Hello', sessionId: null };

test('Pi bridges allow/deny before tools, ignores native thinking, and waits beyond agent_end for settlement', async t => {
  for (const allow of [true, false]) {
    const path = await binary(t, `
if(m.type==='prompt'){
 reply({disposition:'started'});
 send({type:'message_start',message:{role:'assistant'}});
 send({type:'message_update',assistantMessageEvent:{type:'thinking_delta',delta:'PRIVATE_DELTA'}});
 send({type:'message_update',assistantMessageEvent:{type:'text_delta',delta:'部分\\u2028回复'}});
 send({type:'agent_end',willRetry:true,messages:[]});
 send({type:'extension_ui_request',id:'permission',method:'confirm',title:'xon-tool:'+token,message:JSON.stringify({toolUseId:'tool-1',toolName:'bash',input:{command:'echo test'}})});
}
if(m.type==='extension_ui_response'){
 if(m.id!=='permission'||m.confirmed!==${allow})process.exit(2);
 send({type:'tool_execution_start',toolCallId:'tool-1',toolName:'bash',args:{command:'echo test'}});
 send({type:'tool_execution_end',toolCallId:'tool-1',result:{content:[{type:'text',text:'result'}]},isError:${!allow}});
 complete('最终回复');
}`);
    const events: AgentEvent[] = []; let interactions = 0;
    const handle = await new PiAdapter(path).start(request, e => events.push(e), async tool => {
      interactions++; assert.equal(tool.toolName, 'Bash'); assert.equal(tool.input.command, 'echo test');
      return { allow };
    });
    assert.deepEqual(await handle.done, { cancelled: false });
    assert.equal(interactions, 1);
    assert.equal(events.find(e => e.type === 'message.delta')?.payload.text, '部分\u2028回复');
    assert.equal(events.find(e => e.type === 'message.completed')?.payload.text, '最终回复');
    assert.equal(events.find(e => e.type === 'tool.completed')?.payload.isError, !allow);
    assert.equal(JSON.stringify(events).includes('PRIVATE'), false);
  }
});

test('Pi restores the exact session and explicitly resets a resumed model to the fresh default', async t => {
  const path = await binary(t, `
if(m.type==='get_available_models')reply({models:[model]});
if(m.type==='prompt'){if(!args.includes('--session')||args[args.indexOf('--session')+1]!=='exact-session')process.exit(2);reply({disposition:'started'});complete();}`);
  const events: AgentEvent[] = [];
  const handle = await new PiAdapter(path).start({ ...request, sessionId: 'exact-session', model: 'default' }, e => events.push(e), async () => ({ allow: false }));
  assert.deepEqual(await handle.done, { cancelled: false });
  assert.equal(events.find(e => e.type === 'session.bound')?.payload.sessionId, 'exact-session');
  assert.equal(events.find(e => e.type === 'model.effective')?.payload.model, 'test/model');
});

test('Pi edit approvals and execution steps expose the file and before/after text to the phone', async t => {
  const path = await binary(t, `if(m.type==='prompt'){
reply({disposition:'started'});
const input={path:'src/example.ts',oldText:'before',newText:'after'};
send({type:'tool_execution_start',toolCallId:'edit',toolName:'edit',args:input});
send({type:'extension_ui_request',id:'edit-ui',method:'confirm',title:'xon-tool:'+token,message:JSON.stringify({toolUseId:'edit',toolName:'edit',input})});
}if(m.type==='extension_ui_response'){if(m.confirmed!==false)process.exit(2);complete('Denied');}`);
  const events: AgentEvent[] = [];
  const handle = await new PiAdapter(path).start(request, e => events.push(e), async tool => {
    assert.equal(tool.toolName, 'Edit');
    assert.equal(tool.input.file_path, 'src/example.ts');
    assert.equal(tool.input.old_string, 'before');
    assert.equal(tool.input.new_string, 'after');
    return { allow: false };
  });
  await handle.done;
  assert.equal((events.find(e => e.type === 'tool.started')?.payload.input as Record<string, unknown>).file_path, 'src/example.ts');
});

test('Pi model catalog uses ephemeral no-tool CLI and exposes only model metadata', async t => {
  const path = await binary(t, `
if(m.type==='get_available_models'){
if(!args.includes('--no-session')||!args.includes('--no-tools')||!args.includes('--no-mcp'))process.exit(2);
reply({models:[{...model,apiKey:'PRIVATE_CREDENTIAL',headers:{Authorization:'PRIVATE'}}]});}
if(m.type==='prompt')process.exit(3);`);
  const models = await new PiAdapter(path).listModels();
  assert.equal(models[0]?.value, 'default');
  assert.equal(models[1]?.value, 'test/model');
  assert.equal(JSON.stringify(models).includes('PRIVATE'), false);
});

test('Pi refuses unavailable permission bridge and unsupported approval modes before prompting', async t => {
  const path = await binary(t, `if(m.type==='prompt')process.exit(2);`, false);
  await assert.rejects(new PiAdapter(path).start(request, () => {}, async () => ({ allow: false })), /pi_permission_bridge_unavailable/);
  for (const approvalMode of ['assist', 'full'] as const) await assert.rejects(new PiAdapter('/does-not-exist').start({ ...request, approvalMode }, () => {}, async () => ({ allow: true })), /approval_mode_unavailable/);
});

test('Pi session mismatch never submits a prompt', async t => {
  // A session identifier must match the CLI, never a fuzzy path or another ID.
  const file = join(await testWorkspace(t), 'mismatch.mjs');
  await writeFile(file, `#!${process.execPath}
import{createInterface}from'node:readline';
const send=m=>process.stdout.write(JSON.stringify(m)+'\\n');
send({type:'extension_ui_request',method:'setStatus',statusKey:'xon-permission-gate',statusText:process.env.XON_PI_PERMISSION_TOKEN});
createInterface({input:process.stdin}).on('line',s=>{const m=JSON.parse(s);if(m.type==='get_state')send({type:'response',id:m.id,success:true,data:{sessionId:'wrong',model:{provider:'test',id:'model'}}});else process.exit(2);});`, { mode: 0o700 });
  await assert.rejects(new PiAdapter(file).start({ ...request, sessionId: 'exact-session' }, () => {}, async () => ({ allow: false })), /session_mismatch/);
});

for (const ending of ['exit', 'error', 'length', 'aborted', 'empty', 'unfinished-retry']) {
  test(`Pi ${ending} cannot turn a fragment into success`, async t => {
    const path = await binary(t, `if(m.type==='prompt'){reply({disposition:'started'});
send({type:'message_update',assistantMessageEvent:{type:'text_delta',delta:'fragment'}});
${ending === 'exit' ? 'setTimeout(()=>process.exit(0),20);' : ending === 'aborted' ? "send({type:'agent_settled',aborted:true});" : ending === 'empty' ? "send({type:'agent_settled',aborted:false});" : ending === 'unfinished-retry' ? "send({type:'message_end',message:{role:'assistant',content:[{type:'text',text:'earlier'}],stopReason:'stop'}});send({type:'message_start',message:{role:'assistant'}});send({type:'agent_settled',aborted:false});" : `complete('Partial','${ending}');`}}`);
    const handle = await new PiAdapter(path).start(request, () => {}, async () => ({ allow: false }));
    await assert.rejects(handle.done, /pi_run_failed|agent_protocol_failed/);
  });
}

test('Pi cancellation rejects late approval and holds completion until process exits', async t => {
  const path = await binary(t, `if(m.type==='prompt'){
process.once('SIGINT',()=>setTimeout(()=>process.exit(0),150));
reply({disposition:'started'});
send({type:'extension_ui_request',id:'approval',method:'confirm',title:'xon-tool:'+token,message:JSON.stringify({toolUseId:'tool',toolName:'write',input:{path:'test',content:'test'}})});
}
if(m.type==='extension_ui_response')process.exit(3);`);
  let resolve!: (value: { allow: boolean }) => void;
  let pending = false;
  const handle = await new PiAdapter(path).start(request, () => {}, async () => { pending = true; return new Promise(yes => { resolve = yes; }); });
  await until(() => pending);
  let finished = false; void handle.done.then(() => { finished = true; });
  handle.interrupt(); resolve({ allow: true });
  await new Promise(resolve => setTimeout(resolve, 30)); assert.equal(finished, false);
  assert.deepEqual(await handle.done, { cancelled: true });
});

test('Pi cancellation during startup never submits a model prompt', async t => {
  const path = join(await testWorkspace(t), 'waiting.mjs');
  await writeFile(path, `#!${process.execPath}\nprocess.stdin.resume();`, { mode: 0o700 });
  const abort = new AbortController();
  const started = new PiAdapter(path).start({ ...request, signal: abort.signal }, () => {}, async () => ({ allow: false }));
  const timer = setTimeout(() => abort.abort(), 80);
  await assert.rejects(started, /agent_process_closed/); clearTimeout(timer);
});

test('Pi unknown UI interaction is cancelled and fails without implicit consent', async t => {
  const path = await binary(t, `if(m.type==='prompt'){reply({disposition:'started'});send({type:'extension_ui_request',id:'unknown',method:'select',title:'Unknown',options:['Allow']});}`);
  const handle = await new PiAdapter(path).start(request, () => {}, async () => { throw new Error('must not be called'); });
  await assert.rejects(handle.done, /agent_process_closed/);
});

test('Pi narrator is ephemeral, has no tools/context/extensions, and does not duplicate final text', async t => {
  const path = await binary(t, `if(m.type==='prompt'){
if(!['--no-session','--no-tools','--no-mcp','--no-extensions','--no-context-files'].every(a=>args.includes(a)))process.exit(2);
reply({disposition:'started'});send({type:'message_start',message:{role:'assistant'}});
send({type:'message_update',assistantMessageEvent:{type:'text_delta',delta:'Hello'}});complete('Hello world');}`);
  const abort = new AbortController();
  const session = await new PiAdapter(path).openNarrator('test/model', abort.signal);
  let text = '';
  try { await session.generate('source', part => { text += part; }); assert.equal(text, 'Hello world'); }
  finally { await session.close(); }
});

test('Pi permission extension blocks without RPC UI and requires an explicit true decision', async () => {
  const callbacks = new Map<string, (...args: any[]) => any>();
  permissionGate({ on: (name: string, callback: (...args: any[]) => any) => callbacks.set(name, callback) });
  const prior = process.env.XON_PI_PERMISSION_TOKEN;
  process.env.XON_PI_PERMISSION_TOKEN = 'test-token';
  try {
    permissionGate({ on: (name: string, callback: (...args: any[]) => any) => callbacks.set(name, callback) });
    const event = { toolCallId: 'tool', toolName: 'bash', input: { command: 'echo test' } };
    for (const decision of [false, undefined, true]) {
      const value = await callbacks.get('tool_call')!(event, { mode: 'rpc', hasUI: true, ui: { confirm: async () => decision } });
      assert.equal(value?.block === true, decision !== true);
    }
    assert.equal((await callbacks.get('tool_call')!(event, { mode: 'json', hasUI: false })).block, true);
  } finally { if (prior === undefined) delete process.env.XON_PI_PERMISSION_TOKEN; else process.env.XON_PI_PERMISSION_TOKEN = prior; }
});

test('Pi API catalog, conversation routing and approval capabilities remain provider-specific', async t => {
  const cwd = await testWorkspace(t), store = new Store(join(cwd, 'test.sqlite'));
  const pi = new FakeAdapter(); pi.listModels = async () => [{ value: 'test/model', displayName: 'Test', description: '' }];
  const registry = new AgentRegistry([{ id: 'pi', adapter: pi, available: true }]);
  const app = await buildServer(new Coordinator(store, [{ id: 'pi-project', name: 'Pi', path: cwd, provider: 'pi' }], registry));
  t.after(async () => { await app.close(); store.close(); });
  const headers = { authorization: `Bearer ${store.pair(store.newPairing().secret, 'Test').token}` };
  const meta = (await app.inject({ url: '/v1/host', headers })).json();
  assert.equal(meta.agents[0].name, 'Pi'); assert.equal(meta.agents[0].capabilities.approvalModes, false);
  const create = (approvalMode: string) => app.inject({ method: 'POST', url: '/v1/conversations', headers, payload: { workspaceId: 'pi-project', provider: 'pi', title: 'Pi', approvalMode } });
  assert.equal((await create('full')).statusCode, 409);
  const conversation = (await create('ask')).json();
  assert.equal(conversation.provider, 'pi');
  assert.equal((await app.inject({ url: '/v1/models?provider=pi', headers })).json().models[0].value, 'test/model');
  await app.inject({ method: 'POST', url: `/v1/conversations/${conversation.id}/runs`, headers, payload: { clientRequestId: 'pi-test', text: 'Test', approvalMode: 'ask' } });
  await until(() => pi.calls.length === 1);
  assert.equal(pi.calls[0]?.provider, 'pi');
  pi.finish({ cancelled: false });
  await until(() => store.snapshot(conversation.id).runs[0]?.status === 'completed');
});
