import test from 'node:test';
import assert from 'node:assert/strict';
import { writeFile, readFile } from 'node:fs/promises';
import { join } from 'node:path';
import { openCliNarrator } from '../src/adapters/narrator.js';
import { testWorkspace } from './helpers.js';

const script = (provider: string, capture: string, tool = false) => `#!/usr/bin/env node
import {createInterface} from 'node:readline';
import {writeFileSync} from 'node:fs';
const provider=${JSON.stringify(provider)}, tool=${tool};
writeFileSync(${JSON.stringify(capture)},JSON.stringify({args:process.argv.slice(2),cwd:process.cwd(),config:process.env.OPENCODE_CONFIG_CONTENT}));
const send=v=>process.stdout.write(JSON.stringify(v)+'\\n');
for await(const line of createInterface({input:process.stdin})){
 const m=JSON.parse(line),p=m.params||{};
 if(provider==='claude'){
  if(m.type!=='user')continue;
  send({type:'system',subtype:'init',session_id:'auxiliary'});
  if(tool){send({type:'stream_event',event:{content_block:{type:'tool_use'}}});continue;}
  send({type:'stream_event',event:{delta:{type:'text_delta',text:'你好，这是口语讲解。'}}});
  send({type:'result',subtype:'success',user_message_uuid:m.uuid});continue;
 }
 let result={};
 if(m.method==='initialize')result=provider==='opencode'?{protocolVersion:1,agentCapabilities:{sessionCapabilities:{delete:true}}}:{};
 if(m.method==='thread/start')result={thread:{id:'auxiliary'},model:p.model};
 if(m.method==='session/new')result={sessionId:'auxiliary',modes:{availableModes:[{id:'xon'}]}};
 if(m.id!==undefined)send({id:m.id,result});
 if(m.method==='turn/start'){
  if(tool){send({method:'item/started',params:{threadId:'auxiliary',item:{type:'commandExecution'}}});continue;}
  send({method:'item/agentMessage/delta',params:{threadId:'auxiliary',delta:'你好，这是口语讲解。'}});
  send({method:'turn/completed',params:{threadId:'auxiliary',turn:{status:'completed'}}});
 }
 if(m.method==='session/prompt'){
  if(tool){send({method:'session/update',params:{sessionId:'auxiliary',update:{sessionUpdate:'tool_call'}}});continue;}
  send({method:'session/update',params:{sessionId:'auxiliary',update:{sessionUpdate:'agent_message_chunk',content:{type:'text',text:'你好，这是口语讲解。'}}}});
  send({id:m.id,result:{stopReason:'end_turn'}});
 }
}
`;

for (const provider of ['claude','codex','opencode'] as const) {
  test(`${provider} narrator streams two turns in an independent directory with tool restrictions`,async t => {
    const root = await testWorkspace(t),binary = join(root,'fake.mjs'),capture = join(root,'capture.json');
    // ACP prompt replies are terminal only after the streamed content.
    const code = script(provider,capture).replace("if(m.id!==undefined)send({id:m.id,result});","if(m.id!==undefined&&m.method!=='session/prompt')send({id:m.id,result});");
    await writeFile(binary,code,{mode:0o755});
    const controller = new AbortController(),session = await openCliNarrator(provider,binary,'same-model',controller.signal);
    try {
      let text=''; await session.generate('{"source":"内容"}',delta => {text+=delta;});
      await session.generate('{"source":"继续"}',delta => {text+=delta;});
      assert.equal(text,'你好，这是口语讲解。你好，这是口语讲解。');
      const captured = JSON.parse(await readFile(capture,'utf8'));
      assert.notEqual(captured.cwd,root); assert.match(captured.cwd,/xon-narrator-/);
      assert.equal(captured.args.includes('--resume'),false);
      if(provider==='claude') { assert.ok(captured.args.includes('--no-session-persistence')); assert.equal(captured.args[captured.args.indexOf('--tools')+1],''); }
      if(provider==='codex') assert.ok(captured.args.includes('features.shell_tool=false'));
      if(provider==='opencode') assert.equal(JSON.parse(captured.config).agents.xon.permissions[0].effect,'deny');
    } finally { await session.close(); }
  });
  test(`${provider} narrator refuses unexpected tools`,async t => {
    const root = await testWorkspace(t),binary = join(root,'fake.mjs');
    const code=script(provider,join(root,'capture.json'),true).replace("if(m.id!==undefined)send({id:m.id,result});","if(m.id!==undefined&&m.method!=='session/prompt')send({id:m.id,result});");
    await writeFile(binary,code,{mode:0o755});
    const session=await openCliNarrator(provider,binary,'same-model',new AbortController().signal);
    try { await assert.rejects(session.generate('{}',() => {}),/narration_provider_failed/); }
    finally { await session.close(); }
  });
}
