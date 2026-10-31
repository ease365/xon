import test from 'node:test';
import assert from 'node:assert/strict';
import { writeFile, readFile } from 'node:fs/promises';
import { join } from 'node:path';
import { existsSync } from 'node:fs';
import { ClaudeAdapter } from '../src/adapters/claude/adapter.js';
import { Store } from '../src/storage/store.js';
import { Coordinator } from '../src/domain/coordinator.js';
import { testWorkspace, until } from './helpers.js';

async function fixture(t: Parameters<typeof testWorkspace>[0]) {
  const root = await testWorkspace(t), binary = join(root, 'fake-claude');
  await writeFile(binary, `#!${process.execPath}
const fs=require('node:fs'), readline=require('node:readline');
fs.appendFileSync(${JSON.stringify(join(root, 'starts'))},'started\\n');
const send=v=>process.stdout.write(JSON.stringify(v)+'\\n');
let model='sonnet', mode='default', first, turns=0;
const input=readline.createInterface({input:process.stdin});
input.on('line',async line=>{
 const v=JSON.parse(line);
 if(v.type==='control_request'){
  if(v.request.subtype==='set_model')model=v.request.model;
  if(v.request.subtype==='set_permission_mode')mode=v.request.mode;
  if(v.request.subtype==='stop_task')send({type:'system',subtype:'background_tasks_changed',tasks:[]});
  send({type:'control_response',response:{request_id:v.request_id,subtype:'success'}});return;
 }
 if(v.type!=='user')return;
 turns++;first??=v.uuid;
 if(turns>1){
  send({type:'result',subtype:'success',is_error:false,user_message_uuid:first});
  send({type:'result',subtype:'success',is_error:false,origin:{kind:'task-notification'}});
 }
 send({type:'system',subtype:'init',session_id:'native-live',model,permissionMode:mode});
 send({type:'stream_event',user_message_uuid:v.uuid,event:{type:'message_start',message:{id:'m'+turns}}});
 send({type:'assistant',user_message_uuid:v.uuid,message:{id:'m'+turns,stop_reason:'end_turn',content:[{type:'text',text:'Reply '+turns}]}});
 if(turns===1)send({type:'system',subtype:'background_tasks_changed',tasks:[{task_id:'service',task_type:'local_bash'}]});
 setTimeout(async()=>{
  send({type:'result',subtype:'success',is_error:false,user_message_uuid:v.uuid});
  if(turns===1){
   await new Promise(r=>setTimeout(r,20));
   const response=await fetch(process.env.XON_HOOK_URL,{method:'POST',headers:{authorization:'Bearer '+process.env.XON_HOOK_TOKEN},body:JSON.stringify({hook_event_name:'PreToolUse',tool_name:'Bash',tool_use_id:'idle',tool_input:{command:'echo idle'}})});
   fs.writeFileSync(${JSON.stringify(join(root, 'idle-hook'))},String(response.status));
  }
 },180);
});
input.on('close',()=>process.exit(0));
`, { mode: 0o700 });
  return { root, binary };
}

test('turn result completes the Server run and frees sending while the same native process owns background services', async t => {
  const { root, binary } = await fixture(t);
  const adapter = new ClaudeAdapter({ binary }), store = new Store(':memory:');
  const coordinator = new Coordinator(store, [{ id: 'p', name: 'Test', path: root }], adapter);
  t.after(async () => { await coordinator.shutdown(); store.close(); });
  const conversation = store.createConversation('p', 'Manual title');
  store.setApproval(conversation.id, 'phone', 'ask', 0);
  const first = coordinator.submit(conversation.id, 'one', 'Start service', 'phone', 'text', 'ask', 'sonnet').run;
  await until(() => store.snapshot(conversation.id).messages.length === 2);
  assert.notEqual(store.run(first.id).status, 'completed'); // A reply segment is insufficient.
  await until(() => store.run(first.id).status === 'completed');
  assert.deepEqual(coordinator.snapshot(conversation.id, 'phone').background, { count: 1, state: 'running', tasks: [{ id: 'service', name: '后台命令', kind: 'command' }] });
  assert.throws(() => coordinator.deleteConversation(conversation.id), /conversation_busy/);
  await until(() => existsSync(join(root, 'idle-hook')));
  assert.equal(await readFile(join(root, 'idle-hook'), 'utf8'), '503'); // Completed turns cannot approve new tools.
  const second = coordinator.submit(conversation.id, 'two', 'Continue', 'phone', 'text', 'ask', 'opus').run;
  await until(() => store.snapshot(conversation.id).messages.length === 4);
  assert.notEqual(store.run(second.id).status, 'completed'); // Duplicate/synthetic results cannot finish this send.
  await until(() => store.run(second.id).status === 'completed');
  const snapshot = coordinator.snapshot(conversation.id, 'phone');
  assert.equal(snapshot.runs[1]!.effectiveModel, 'opus');
  assert.equal(snapshot.background.count, 1);
  assert.deepEqual(snapshot.messages.filter(m => m.role === 'assistant').map(m => m.text), ['Reply 1', 'Reply 2']);
  assert.equal((await readFile(join(root, 'starts'), 'utf8')).trim(), 'started');
  assert.equal(store.conversation(conversation.id).providerSessionId, 'native-live');
  assert.equal(coordinator.submit(conversation.id, 'one', 'Start service', 'phone', 'text', 'ask', 'sonnet').replayed, true);
  await coordinator.shutdown();
  assert.equal(store.run(second.id).status, 'completed'); // Process shutdown cannot rewrite a completed turn.
  assert.equal(store.snapshot(conversation.id).background.count, 0);
});

test('retained native permissions cannot be reused by a different paired-device scope', async t => {
  const { root, binary } = await fixture(t), adapter = new ClaudeAdapter({ binary });
  t.after(() => adapter.shutdown());
  const request = { cwd: root, sessionId: null, scope: 'conversation:phone-a', prompt: 'Start', model: 'sonnet' };
  const first = await adapter.start(request, () => {}, async () => ({ allow: false }));
  await first.done;
  await assert.rejects(adapter.start({ ...request, sessionId: 'native-live', scope: 'conversation:phone-b' }, () => {}, async () => ({ allow: true })), /agent_session_busy/);
  assert.equal(adapter.backgroundStatus('native-live')?.count, 1);
});
