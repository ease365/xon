// Installed native CLI + isolated histories + loopback model. Never use real
// account credentials, production histories, Xon data or a remote model.
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { mkdtemp, mkdir, writeFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, isAbsolute } from 'node:path';
import { ClaudeAdapter } from '../server/dist/src/adapters/claude/adapter.js';
import { CodexAdapter } from '../server/dist/src/adapters/codex/adapter.js';
import { OpenCodeAdapter } from '../server/dist/src/adapters/opencode/adapter.js';
import { PiAdapter } from '../server/dist/src/adapters/pi/adapter.js';
import { AgentRegistry } from '../server/dist/src/adapters/registry.js';
import { Store } from '../server/dist/src/storage/store.js';
import { Coordinator } from '../server/dist/src/domain/coordinator.js';

const [provider, binary] = process.argv.slice(2);
assert.ok(['claude','codex','opencode','pi'].includes(provider) && binary && isAbsolute(binary), 'Usage: node scripts/verify-history-local.mjs provider /absolute/path/to/cli');
const root = await mkdtemp(join(tmpdir(), 'xon-history-cli-'));
const cwd = join(root, 'project');
for (const dir of [cwd, 'codex', 'claude', 'config/opencode', 'pi'].map(p => isAbsolute(p) ? p : join(root,p))) await mkdir(dir, { recursive:true });
let calls = 0, serverError, handle, coordinator, store;
const server = createServer(async (req,res) => {
  try {
    let raw = ''; for await (const part of req) raw += part;
    if (req.url?.includes('count_tokens')) { res.writeHead(200,{'content-type':'application/json'}).end('{"input_tokens":1}'); return; }
    if (!['/messages','/responses','/chat/completions'].some(p => req.url?.includes(p))) { res.writeHead(404).end('{}'); return; }
    const body = JSON.parse(raw); calls++;
    assert.ok(raw.includes('HISTORY_SEED'), 'Native continuation lost the seed context');
    const text = `Local history answer ${calls}`;
    res.writeHead(200,{'content-type':'text/event-stream'});
    const send = event => res.write(`event: ${event.type}\ndata: ${JSON.stringify(event)}\n\n`);
    if (req.url.includes('/chat/completions')) {
      const chunk = (delta, finish_reason=null) => res.write(`data: ${JSON.stringify({id:`chat_${calls}`,object:'chat.completion.chunk',model:'local-model',choices:[{index:0,delta,finish_reason}]})}\n\n`);
      chunk({role:'assistant'}); chunk({content:text}); chunk({},'stop'); res.end('data: [DONE]\n\n'); return;
    }
    if (req.url.includes('/messages')) {
      send({type:'message_start',message:{id:`msg_${calls}`,type:'message',role:'assistant',model:'claude-test',content:[],stop_reason:null,stop_sequence:null,usage:{input_tokens:1,output_tokens:0}}});
      send({type:'content_block_start',index:0,content_block:{type:'text',text:''}});
      send({type:'content_block_delta',index:0,delta:{type:'text_delta',text}});
      send({type:'content_block_stop',index:0});
      send({type:'message_delta',delta:{stop_reason:'end_turn',stop_sequence:null},usage:{output_tokens:12}}); send({type:'message_stop'});
    } else {
      const response = {id:`resp_${calls}`,object:'response',created_at:1,status:'in_progress',model:'codex-test',output:[]};
      const part = {type:'output_text',text,annotations:[]},item = {id:`msg_${calls}`,type:'message',role:'assistant',status:'completed',content:[part]};
      send({type:'response.created',response}); send({type:'response.output_item.added',output_index:0,item:{...item,status:'in_progress',content:[]}});
      send({type:'response.content_part.added',item_id:item.id,output_index:0,content_index:0,part:{...part,text:''}});
      send({type:'response.output_text.delta',item_id:item.id,output_index:0,content_index:0,delta:text});
      send({type:'response.output_text.done',item_id:item.id,output_index:0,content_index:0,text});
      send({type:'response.content_part.done',item_id:item.id,output_index:0,content_index:0,part}); send({type:'response.output_item.done',output_index:0,item});
      send({type:'response.completed',response:{...response,status:'completed',output:[item],usage:{input_tokens:1,output_tokens:12,total_tokens:13}}});
    }
    res.end();
  } catch(error) { serverError=error; res.writeHead(500).end('{}'); }
});
await new Promise(resolve => server.listen(0,'127.0.0.1',resolve));
const url = `http://127.0.0.1:${server.address().port}`;
await writeFile(join(root,'codex/config.toml'),`model_provider="mock"\nmodel="codex-test"\n[model_providers.mock]\nname="Local fake"\nbase_url="${url}/v1"\nwire_api="responses"\nenv_key="OPENAI_API_KEY"\n`);
await writeFile(join(root,'config/opencode/opencode.json'),JSON.stringify({providers:{anthropic:{settings:{baseURL:`${url}/v1`,apiKey:'local-fake-only'},models:{'claude-test':{name:'Local fake',limit:{context:100000,output:4096}}}}}}));
await writeFile(join(root,'pi/settings.json'),JSON.stringify({defaultProvider:'xon-local',defaultModel:'local-model',defaultThinkingLevel:'off',enableAutoCompaction:false,enableAutoRetry:false}));
await writeFile(join(root,'pi/models.json'),JSON.stringify({providers:{'xon-local':{baseUrl:`${url}/v1`,api:'openai-completions',apiKey:'local-fake-only',models:[{id:'local-model',name:'Local fake',reasoning:false,input:['text'],contextWindow:32768,maxTokens:2048}]}}}));
Object.assign(process.env,{
  ANTHROPIC_API_KEY:'local-fake-only',ANTHROPIC_AUTH_TOKEN:'',CLAUDE_CODE_OAUTH_TOKEN:'',ANTHROPIC_BASE_URL:url,CLAUDE_CONFIG_DIR:join(root,'claude'),
  OPENAI_API_KEY:'local-fake-only',OPENAI_BASE_URL:`${url}/v1`,CODEX_HOME:join(root,'codex'),
  PI_CODING_AGENT_DIR:join(root,'pi'),PI_CODING_AGENT_SESSION_DIR:join(root,'pi/sessions'),
  XDG_CONFIG_HOME:join(root,'config'),XDG_DATA_HOME:join(root,'data'),XDG_CACHE_HOME:join(root,'cache'),
  OPENCODE_DISABLE_MODELS_FETCH:'true',OPENCODE_DISABLE_UPDATE_CHECK:'true',
  HTTP_PROXY:'',HTTPS_PROXY:'',ALL_PROXY:'',http_proxy:'',https_proxy:'',all_proxy:'',NO_PROXY:'localhost,127.0.0.1',no_proxy:'localhost,127.0.0.1',
});
const makeAdapter = () => provider === 'claude' ? new ClaudeAdapter({binary}) : new ({codex:CodexAdapter,opencode:OpenCodeAdapter,pi:PiAdapter}[provider])(binary);
const model = {claude:'claude-test',codex:'codex-test',opencode:'anthropic/claude-test',pi:'xon-local/local-model'}[provider];
let adapter = makeAdapter();
async function waitFor(check) {
  const until = Date.now()+45000;
  while(!check()) { if(Date.now()>until) throw new Error('Verification timeout'); await new Promise(r=>setTimeout(r,20)); }
}
async function nativePrompt(sessionId,prompt) {
  let bound;
  handle = await adapter.start({cwd,prompt,sessionId,model,approvalMode:'ask'},e=>{if(e.type==='session.bound') bound=e.payload.sessionId;},async()=>({allow:false}));
  let timer;
  try { assert.deepEqual(await Promise.race([handle.done,new Promise((_,reject)=>{timer=setTimeout(()=>{handle.interrupt();reject(new Error('Native prompt timeout'));},45000);})]),{cancelled:false}); }
  finally { clearTimeout(timer); }
  assert.ok(bound); if(sessionId) assert.equal(bound,sessionId); return bound;
}
try {
  const id = await nativePrompt(null,'HISTORY_SEED');
  await adapter.shutdown?.(); adapter=makeAdapter();
  const reader = adapter.historyReader(), signal = new AbortController().signal;
  const before=calls, listed=[];
  for await(const s of reader.list(cwd,signal)) listed.push(s);
  assert.ok(listed.some(s=>s.id===id), 'Native session was not listed');
  const first=await reader.read(cwd,id,signal);
  assert.equal(first.messages.length,2); assert.equal(first.messages[0].text,'HISTORY_SEED'); assert.equal(first.messages[1].text,'Local history answer 1');
  assert.equal(calls,before,'Reading history must not call a model');
  store=new Store(join(root,'xon.sqlite'));
  const workspace={id:'project',name:'Local test',path:cwd,provider};
  coordinator=new Coordinator(store,[workspace],new AgentRegistry([{id:provider,adapter,available:true}]));
  const device=store.pair(store.newPairing().secret,'Local test'); let request=0;
  async function sync() {
    const before=calls;
    const {job}=coordinator.history.start(workspace,device.deviceId,`sync-${++request}`);
    await waitFor(()=>!['queued','running'].includes(coordinator.history.get(job.id,device.deviceId).status));
    const result=coordinator.history.get(job.id,device.deviceId);
    assert.equal(calls,before,'Syncing history must not call a model');
    return result;
  }
  assert.equal((await sync()).added,1); const c=store.conversations()[0];
  assert.equal(c.providerSessionId,id); assert.equal(store.snapshot(c.id).runs.length,0);
  const ids=store.snapshot(c.id).messages.map(m=>m.id);
  assert.equal((await sync()).skipped,1); assert.deepEqual(store.snapshot(c.id).messages.map(m=>m.id),ids);
  await nativePrompt(id,'TERMINAL_APPEND'); await adapter.shutdown?.();
  assert.equal((await sync()).updated,1); assert.equal(store.snapshot(c.id).messages.length,4);
  await coordinator.setApprovalMode(c.id,device.deviceId,'ask',0);
  const run=coordinator.submit(c.id,'continue','XON_CONTINUE',device.deviceId,'text','ask',model).run;
  await waitFor(()=>['completed','failed','cancelled'].includes(store.run(run.id).status));
  assert.equal(store.run(run.id).status,'completed');
  assert.equal(store.conversation(c.id).providerSessionId,id);
  const after=store.snapshot(c.id).messages; assert.equal(after.length,6);
  assert.equal(store.history.pending(c.id).length,0,'Xon/native message linkage remains pending');
  const repeat=await sync();
  assert.equal(repeat.failed,0); assert.equal(repeat.added,0); assert.equal(repeat.skipped+repeat.updated,1);
  assert.deepEqual(store.snapshot(c.id).messages.map(m=>m.id),after.map(m=>m.id));
  assert.ok(calls>=3); assert.ifError(serverError);
  console.log(`${provider}: first import, repeat, terminal append, Xon continuation, repeat without duplicates and unchanged native ID passed (${calls} local fake model requests; none during sync)`);
} finally {
  handle?.interrupt(); await handle?.done.catch(()=>{}); await coordinator?.shutdown(); await adapter.shutdown?.(); store?.close();
  server.closeAllConnections(); await new Promise(resolve=>server.close(resolve)); await rm(root,{recursive:true,force:true});
}
