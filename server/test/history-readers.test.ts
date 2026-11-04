import test from 'node:test';
import assert from 'node:assert/strict';
import { writeFile, readFile, stat, symlink, appendFile, mkdir } from 'node:fs/promises';
import { join } from 'node:path';
import { PiHistory } from '../src/adapters/pi/history.js';
import { CodexHistory } from '../src/adapters/codex/history.js';
import { OpenCodeHistory } from '../src/adapters/opencode/history.js';
import { historyVersion } from '../src/domain/history.js';
import { testWorkspace } from './helpers.js';

const signal = () => new AbortController().signal;
test('Pi reads only active branch, preserves pre-compaction text, applies context edits, and never migrates files', async t => {
  const cwd = await testWorkspace(t), sessions = join(cwd, 'sessions'); await mkdir(sessions);
  const prior = process.env.PI_CODING_AGENT_SESSION_DIR; process.env.PI_CODING_AGENT_SESSION_DIR = sessions;
  t.after(() => { if (prior === undefined) delete process.env.PI_CODING_AGENT_SESSION_DIR; else process.env.PI_CODING_AGENT_SESSION_DIR = prior; });
  const file = join(sessions, 'history.jsonl');
  const records = [
    {type:'session',version:2,id:'pi-native',cwd,timestamp:'2025-01-01T00:00:00Z'},
    {type:'message',id:'u1',parentId:null,message:{role:'user',content:'Before compaction'}},
    {type:'message',id:'a1',parentId:'u1',message:{role:'assistant',content:[{type:'thinking',thinking:'PRIVATE'},{type:'text',text:'Keep me'}]}},
    {type:'compaction',id:'compact',parentId:'a1',summary:'Not a message',firstKeptEntryId:'a1'},
    {type:'message',id:'other',parentId:'compact',message:{role:'user',content:'Wrong branch'}},
    {type:'message',id:'tool',parentId:'compact',message:{role:'toolResult',content:[{type:'text',text:'PRIVATE'}]}},
    {type:'message',id:'u2',parentId:'tool',message:{role:'user',content:'Current branch'}},
    {type:'context_edit',id:'edit',parentId:'u2',targetId:'a1',replacement:{content:[{type:'text',text:'Edited'}]}},
  ];
  const raw=records.map(r=>JSON.stringify(r)).join('\n')+'\n'; await writeFile(file,raw);
  await writeFile(join(sessions,'broken.jsonl'),'bad header');
  await symlink(file,join(sessions,'link.jsonl'));
  const other = join(sessions,'other.jsonl'); await writeFile(other,JSON.stringify({type:'session',version:3,id:'unrelated',cwd:'/different'})+'\n');
  const reader=new PiHistory(), listed=[];
  for await(const s of reader.list(cwd,signal())) listed.push(s);
  assert.equal(listed.length,2); assert.ok(listed.some(s=>s.readError==='history_invalid'));
  const before=await stat(file), snapshot=await reader.read(cwd,'pi-native',signal());
  assert.deepEqual(snapshot.messages.map(m=>m.text),['Before compaction','Edited','Current branch']);
  assert.equal(JSON.stringify(snapshot).includes('PRIVATE'),false);
  assert.equal(await readFile(file,'utf8'),raw); assert.equal((await stat(file)).mtimeMs,before.mtimeMs);
  await appendFile(file,JSON.stringify({type:'message',id:'switched',parentId:'compact',message:{role:'user',content:'Different leaf'}})+'\n');
  const changed=await reader.read(cwd,'pi-native',signal());
  assert.notEqual(changed.version,snapshot.version); assert.ok(!changed.messages.some(m=>m.id==='u2'));
  const cancelled=new AbortController(); cancelled.abort();
  await assert.rejects(reader.read(cwd,'pi-native',cancelled.signal));
});

test('Codex pages both sessions and full turns, filters projects and ignores reasoning/tools', async t => {
  const cwd=await testWorkspace(t), binary=join(cwd,'fake-codex');
  await writeFile(binary,`#!${process.execPath}
import {createInterface} from 'node:readline';
const send=m=>process.stdout.write(JSON.stringify(m)+'\\n');
createInterface({input:process.stdin}).on('line',line=>{
 const m=JSON.parse(line),p=m.params??{};let result={};
 if(m.method==='thread/list') result={data:p.cursor?[{id:'second',cwd:p.cwd}]:[{id:'one',cwd:p.cwd},{id:'other',cwd:'/wrong'}],nextCursor:p.cursor?null:'page2'};
 else if(m.method==='thread/read') result={thread:{id:p.threadId,cwd:${JSON.stringify(cwd)},updatedAt:123,createdAt:120,status:{type:'notLoaded'}}};
 else if(m.method==='thread/turns/list') {if(p.itemsView!=='full')process.exit(2); const n=p.cursor||p.sortDirection==='desc'?2:1;result={data:[{status:'completed',startedAt:120+n,items:[{id:'u'+n,type:'userMessage',content:[{type:'text',text:'Q'+n},{type:'image',url:'PRIVATE'}]},{id:'r'+n,type:'reasoning',text:'PRIVATE'},{id:'a'+n,type:'agentMessage',text:'A'+n}]}],nextCursor:p.cursor?null:'turn2'};}
 else if(!['initialize','initialized'].includes(m.method))process.exit(3);
 if(m.id)send({id:m.id,result});
});`,{mode:0o700});
  const reader=new CodexHistory(binary), listed=[];
  for await(const s of reader.list(cwd,signal())) listed.push(s.id);
  assert.deepEqual(listed,['one','second']);
  const snapshot=await reader.read(cwd,'one',signal());
  assert.deepEqual(snapshot.messages.map(m=>m.id),['u1','a1','u2','a2']);
  assert.equal(JSON.stringify(snapshot).includes('PRIVATE'),false);
  assert.equal(snapshot.messages[0]!.createdAt,'1970-01-01T00:02:01.000Z');
  assert.equal((await reader.read(cwd,'one',signal())).version,historyVersion(snapshot.messages));
});

test('OpenCode v2 pages messages and keeps text segments around tools, without native reasoning', async t => {
  const cwd=await testWorkspace(t), binary=join(cwd,'fake-opencode');
  await writeFile(binary,`#!${process.execPath}
const args=process.argv.slice(2),op=args[2],params=Object.fromEntries(args.filter((_,i)=>args[i-1]==='--param').map(p=>p.split('=')));
if(args[0]!=='api'||args[1]!=='--standalone')process.exit(2);
const session={id:'native',directory:${JSON.stringify(cwd)},time:{created:1700000000000,updated:1700000001000}};
let result;
if(op==='session.list')result={data:[session],cursor:{}};
else if(op==='session.get')result={data:session};
else if(op==='session.message.list')result=params.cursor?{data:[{id:'a',type:'assistant',time:{created:1700000000100,completed:1700000001000},content:[{type:'text',text:'Before'},{type:'reasoning',text:'PRIVATE'},{type:'tool',text:'PRIVATE'},{type:'text',text:'After'}]}],cursor:{}}:{data:[{id:'u',type:'user',text:'Question',time:{created:1700000000000}}],cursor:{next:'page2'}};
else process.exit(3);
console.log(JSON.stringify(result));`,{mode:0o700});
  const snapshot=await new OpenCodeHistory(binary).read(cwd,'native',signal());
  assert.deepEqual(snapshot.messages.map(m=>[m.id,m.text]),[['u','Question'],['a:text:0','Before'],['a:text:1','After']]);
  assert.equal(JSON.stringify(snapshot).includes('PRIVATE'),false);
});
