// Real CLI against a loopback fake model. All auth/config paths are temporary.
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { mkdtemp, mkdir, writeFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { openCliNarrator } from '../server/dist/src/adapters/narrator.js';

const provider = process.argv[2] ?? 'claude', binary = process.argv[3] ?? provider;
assert.ok(['claude','codex','opencode'].includes(provider));
const root = await mkdtemp(join(tmpdir(),'xon-narrator-check-'));
let calls = 0; const tools = new Set();
const server = createServer(async (req,res) => {
  let raw = ''; for await (const part of req) raw += part;
  if (req.url?.includes('count_tokens')) { res.writeHead(200,{'content-type':'application/json'}).end('{"input_tokens":1}'); return; }
  if (!req.url?.includes('/messages') && !req.url?.includes('/responses')) { res.writeHead(404).end('{}'); return; }
  const input = JSON.parse(raw); calls++;
  for (const tool of input.tools ?? []) tools.add(tool.name ?? tool.function?.name ?? tool.type);
  res.writeHead(200,{'content-type':'text/event-stream'});
  const send = event => res.write(`event: ${event.type}\ndata: ${JSON.stringify(event)}\n\n`);
  const text = '我看过结果了，检查通过。';
  if (req.url.includes('/messages')) {
    send({type:'message_start',message:{id:`msg_${calls}`,type:'message',role:'assistant',model:'claude-test',content:[],stop_reason:null,stop_sequence:null,usage:{input_tokens:1,output_tokens:0}}});
    send({type:'content_block_start',index:0,content_block:{type:'text',text:''}});
    send({type:'content_block_delta',index:0,delta:{type:'text_delta',text}});
    await new Promise(resolve => setTimeout(resolve,40));
    send({type:'content_block_stop',index:0});
    send({type:'message_delta',delta:{stop_reason:'end_turn',stop_sequence:null},usage:{output_tokens:12}});
    send({type:'message_stop'});
  } else {
    const response = {id:`resp_${calls}`,object:'response',created_at:1,status:'in_progress',model:'codex-test',output:[]};
    const part = {type:'output_text',text,annotations:[]},item = {id:`msg_${calls}`,type:'message',role:'assistant',status:'completed',content:[part]};
    send({type:'response.created',response});
    send({type:'response.output_item.added',output_index:0,item:{...item,status:'in_progress',content:[]}});
    send({type:'response.content_part.added',item_id:item.id,output_index:0,content_index:0,part:{...part,text:''}});
    send({type:'response.output_text.delta',item_id:item.id,output_index:0,content_index:0,delta:text});
    await new Promise(resolve => setTimeout(resolve,40));
    send({type:'response.output_text.done',item_id:item.id,output_index:0,content_index:0,text});
    send({type:'response.content_part.done',item_id:item.id,output_index:0,content_index:0,part});
    send({type:'response.output_item.done',output_index:0,item});
    send({type:'response.completed',response:{...response,status:'completed',output:[item],usage:{input_tokens:1,output_tokens:12,total_tokens:13}}});
  }
  res.end();
});
await new Promise(resolve => server.listen(0,'127.0.0.1',resolve));
const url = `http://127.0.0.1:${server.address().port}`;
await mkdir(join(root,'codex'),{recursive:true}); await mkdir(join(root,'config/opencode'),{recursive:true});
await writeFile(join(root,'codex/config.toml'),`model_provider="mock"\nmodel="codex-test"\n[model_providers.mock]\nname="Local fake"\nbase_url="${url}/v1"\nwire_api="responses"\nenv_key="OPENAI_API_KEY"\n`);
await writeFile(join(root,'config/opencode/opencode.json'),JSON.stringify({providers:{anthropic:{settings:{baseURL:`${url}/v1`,apiKey:'local-fake-only'},models:{'claude-test':{name:'Local fake',limit:{context:100000,output:4096}}}}}}));
Object.assign(process.env,{
  ANTHROPIC_API_KEY:'local-fake-only',ANTHROPIC_AUTH_TOKEN:'',CLAUDE_CODE_OAUTH_TOKEN:'',ANTHROPIC_BASE_URL:url,CLAUDE_CONFIG_DIR:join(root,'claude'),
  OPENAI_API_KEY:'local-fake-only',OPENAI_BASE_URL:`${url}/v1`,CODEX_HOME:join(root,'codex'),
  XDG_CONFIG_HOME:join(root,'config'),XDG_DATA_HOME:join(root,'data'),XDG_CACHE_HOME:join(root,'cache'),
  OPENCODE_DISABLE_MODELS_FETCH:'true',OPENCODE_DISABLE_UPDATE_CHECK:'true',
  HTTP_PROXY:'',HTTPS_PROXY:'',ALL_PROXY:'',http_proxy:'',https_proxy:'',all_proxy:'',NO_PROXY:'localhost,127.0.0.1',no_proxy:'localhost,127.0.0.1',
});
const controller = new AbortController();
let session;
try {
  const model = provider === 'claude' ? 'claude-test' : provider === 'codex' ? 'codex-test' : 'anthropic/claude-test';
  session = await openCliNarrator(provider,binary,model,controller.signal);
  for (let i=0;i<2;i++) {
    let text = '';
    await session.generate(JSON.stringify({question:'检查项目',source:'检查通过。',taskCompleted:true}),delta => {text+=delta;});
    assert.equal(text,'我看过结果了，检查通过。');
  }
  assert.equal(calls,2);
  if (provider !== 'codex') assert.equal(tools.size,0);
  assert.ok(![...tools].some(name => /exec|shell|read_file|write_file|view_image|goal|mcp__/i.test(name)));
  console.log(JSON.stringify({provider,modelRequests:calls,exposedToolNames:[...tools],realModelUsage:false}));
} finally {
  controller.abort(); await session?.close(); server.closeAllConnections(); server.close(); await rm(root,{recursive:true,force:true});
}
