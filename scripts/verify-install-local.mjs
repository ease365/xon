// Exercise the actual release with isolated config/data, no system Node in PATH,
// a version/auth-only fake Agent, loopback HTTPS and a loopback release mirror.
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { get, request } from 'node:https';
import { createReadStream } from 'node:fs';
import { mkdtemp, mkdir, writeFile, readFile, rm, symlink } from 'node:fs/promises';
import { join, resolve, dirname } from 'node:path';
import { tmpdir } from 'node:os';
import { X509Certificate, createHash } from 'node:crypto';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { DatabaseSync } from 'node:sqlite';

const directory = resolve(process.argv[2] ?? 'artifacts/release');
const archive = join(directory, 'xon-server-linux-x64.tar.gz');
const manifest = JSON.parse(spawnSync('tar', ['-xOf', archive, 'xon/release.json'], { encoding:'utf8' }).stdout);
const componentAssets = Object.values(manifest.components).map(component => component.asset);
const voiceAssets = manifest.format === 3 ? manifest.voiceComponents.map(key => manifest.components[key].asset) : ['xon-voice-linux-x64.tar.gz'];
const mirrorAssets = new Set(['xon-server-linux-x64.tar.gz', ...componentAssets].flatMap(asset => [asset, asset + '.sha256']));
mirrorAssets.add('xon-release.json'); mirrorAssets.add('xon-release.json.sha256');
const root = await mkdtemp(join(tmpdir(), 'xon-installed-smoke-'));
const isolatedPath = join(root, 'tools'); await mkdir(isolatedPath);
for (const name of ['curl','tar','gzip','mktemp','grep','cut','rm','mkdir','uname','readlink','dirname','openssl','sh','sha256sum','awk','wc','sleep','cat']) {
  const found = spawnSync('sh', ['-c', 'command -v "$1"', 'sh', name], { encoding:'utf8' }).stdout.trim();
  assert.ok(found, `Missing test prerequisite: ${name}`); await symlink(found, join(isolatedPath, name));
}
const fake = join(root, 'fake-claude');
await writeFile(fake, '#!/usr/bin/env node\nif(process.argv[2]==="--version")console.log("2.1.302");else if(process.argv.slice(2).join(" ")==="auth status")console.log(JSON.stringify({loggedIn:true}));else process.exit(7);\n', { mode:0o700 });
const downloads = [];
const mirror = createServer((req,res) => {
  const name = req.url?.slice(1);
  downloads.push(name);
  if (!mirrorAssets.has(name)) { res.writeHead(404).end(); return; }
  const stream = createReadStream(join(directory,name)); stream.on('error',()=>res.destroy()); stream.pipe(res);
});
mirror.listen(0,'127.0.0.1'); await once(mirror,'listening');
const config = join(root,'config/xon/config.json');
const env = { ...process.env, PATH:isolatedPath, XON_NO_MODIFY_PATH:'1', XDG_CONFIG_HOME:join(root,'config'), XDG_STATE_HOME:join(root,'state'), XON_CONFIG:config,
  XON_INSTALL_DIR:join(root,'installed'), XON_BIN_DIR:join(root,'bin'), XON_RUNTIME_DIR:join(root,'runtime'),
  XON_CLAUDE_BIN:fake, XON_CODEX_BIN:join(root,'missing'), XON_OPENCODE_BIN:join(root,'missing'), XON_PI_BIN:join(root,'missing'),
  XON_REPO:manifest.repository, XON_VERSION:manifest.version, XON_INSTALL_TESTING:'1', XON_TEST_RELEASE_BASE:`http://127.0.0.1:${mirror.address().port}` };
async function run(binary,args,timeout=120000) {
  const child=spawn(binary,args,{env,stdio:['ignore','pipe','pipe']});let stdout='',stderr='';child.stdout.on('data',s=>stdout+=s);child.stderr.on('data',s=>stderr+=s);
  const timer=setTimeout(()=>child.kill('SIGTERM'),timeout);
  try { const[code]=await once(child,'close');return{code,stdout,stderr}; } finally {clearTimeout(timer);}
}
const xon=join(env.XON_BIN_DIR,'xon');
let started=false;
try {
  const install=await run('/bin/sh',[join(directory,'install.sh')]); assert.equal(install.code,0,`Actual release install failed: ${install.stderr}`);
  assert.match(install.stdout,/Node.js · 完成 · [0-9.]+ MB · 100%/);
  assert.ok(!spawnSync('tar',['-tzf',archive],{encoding:'utf8'}).stdout.split('\n').some(name=>name.includes('/runtime/bin/node')||/claude-agent-sdk-[^/]+\/claude$/.test(name)||name.includes('/onnxruntime-node/')));
  if (manifest.format === 3) {
    const entries=spawnSync('tar',['-tzf',archive],{encoding:'utf8'}).stdout.split('\n');
    for (const [key,descriptor] of Object.entries(manifest.components)) if(key!=='node') for(const name of descriptor.packages) assert.ok(!entries.some(path=>path.startsWith(`xon/node_modules/${name}/`)),`Core still contains ${name}`);
    assert.ok(!entries.some(path=>path.startsWith('xon/node_modules/typescript/')||path.startsWith('xon/node_modules/@typescript/')));
  }
  assert.equal((await run(xon,['--version'])).stdout.trim(),`Xon ${manifest.version}`);
  assert.equal(spawnSync('node',['--version'],{env,stdio:'ignore'}).error?.code,'ENOENT');
  const portServer=createServer();portServer.listen(0,'127.0.0.1');await once(portServer,'listening');const port=portServer.address().port;await new Promise(r=>portServer.close(r));
  assert.equal((await run(xon,['setup','--host','127.0.0.1','--port',String(port),'--no-voice'])).code,0,'Installed setup failed');
  const settings=JSON.parse(await readFile(config,'utf8'));
  const certificate=await readFile(settings.tls.cert), fingerprint=new X509Certificate(certificate).fingerprint256;
  const beforeConfig=createHash('sha256').update(await readFile(config)).digest('hex');
  assert.equal((await run(xon,['start'])).code,0,'Installed start failed');started=true;
  const record=JSON.parse(await readFile(join(env.XON_RUNTIME_DIR,'server.pid.json'),'utf8'));
  assert.equal((await run(xon,['start'])).code,0);assert.equal(JSON.parse(await readFile(join(env.XON_RUNTIME_DIR,'server.pid.json'),'utf8')).pid,record.pid);
  assert.equal((await run(xon,['status'])).code,0);
  async function api(method,path,payload,token){
    return new Promise((resolve,reject)=>{
      const req=request({hostname:'127.0.0.1',port,path,method,ca:certificate,agent:false,headers:{'content-type':'application/json',...(token?{authorization:`Bearer ${token}`}:{})},checkServerIdentity:(_,peer)=>peer.fingerprint256===fingerprint?undefined:new Error('TLS mismatch')},res=>{
        let body='';res.on('data',s=>body+=s);res.on('end',()=>{try{resolve({code:res.statusCode,data:JSON.parse(body)})}catch{reject(new Error('Invalid response'))}});
      });req.on('error',reject);req.end(payload?JSON.stringify(payload):undefined);
    });
  }
  assert.equal((await api('GET','/health')).code,200);
  const pairing=await run(xon,['pair']);assert.equal(pairing.code,0);const payload=JSON.parse(pairing.stdout.slice(0,pairing.stdout.indexOf('\n}')+2));
  const paired=await api('POST','/v1/pair',{secret:payload.secret,name:'Isolated release check'});assert.equal(paired.code,200);
  const host=await api('GET','/v1/host',null,paired.data.token);assert.equal(host.code,200);assert.ok(host.data.agents.some(a=>a.id==='claude'&&a.available&&a.capabilities.historySync));
  console.log('Actual bundle: setup, pinned HTTPS, pairing and Agent capability passed without system Node or model calls');
  const upgrade=await run(xon,['upgrade',manifest.version]);assert.equal(upgrade.code,0,'Installed upgrade failed');
  assert.match(upgrade.stdout,/Node.js · 完成（复用缓存/);
  assert.equal(JSON.parse(await readFile(join(env.XON_RUNTIME_DIR,'server.pid.json'),'utf8')).pid,record.pid);
  assert.equal(createHash('sha256').update(await readFile(config)).digest('hex'),beforeConfig);assert.deepEqual(await readFile(settings.tls.cert),certificate);
  assert.equal((await run(xon,['stop'])).code,0);started=false;assert.equal((await run(xon,['status'])).code,3);
  console.log('Actual bundle: repeated start and upgrade preserve PID/config/TLS; stop completes cleanly; no autostart enabled');
  assert.ok(!downloads.some(name=>voiceAssets.includes(name)), 'Basic setup must not fetch continuous voice dependencies');
  if(manifest.format===3)assert.equal(downloads.filter(name=>name===manifest.components.claude.asset).length,1,'Upgrade must reuse the Claude component');
  const installed = join(env.XON_INSTALL_DIR,'current'), node = join(installed,'runtime/bin/node');
  const historyCheck = `
    import assert from 'node:assert/strict';
    import {mkdir,writeFile} from 'node:fs/promises';
    import {join} from 'node:path';
    import {randomUUID} from 'node:crypto';
    const cwd=${JSON.stringify(join(root,'history-project'))}, directory=${JSON.stringify(join(root,'native-history'))};
    process.env.CLAUDE_CONFIG_DIR=directory;
    const {ClaudeHistory}=await import(${JSON.stringify(join(installed,'server/dist/src/adapters/claude/history.js'))});
    const id=randomUUID(), user=randomUUID(), folder=join(directory,'projects',cwd.replace(/[^a-zA-Z0-9]/g,'-'));
    await mkdir(folder,{recursive:true});await mkdir(cwd,{recursive:true});
    const records=[{type:'user',sessionId:id,uuid:user,parentUuid:null,cwd,isSidechain:false,timestamp:'2026-01-01T00:00:00.000Z',message:{role:'user',content:'Release history seed'}},
      {type:'assistant',sessionId:id,uuid:randomUUID(),parentUuid:user,cwd,isSidechain:false,timestamp:'2026-01-01T00:00:01.000Z',message:{id:'msg_release_fixture',role:'assistant',content:[{type:'text',text:'Release history answer'}],model:'fixture',stop_reason:'end_turn'}}];
    await writeFile(join(folder,id+'.jsonl'),records.map(r=>JSON.stringify(r)).join('\\n')+'\\n');
    const reader=new ClaudeHistory(),signal=new AbortController().signal,listed=[];
    for await(const session of reader.list(cwd,signal))listed.push(session.id);
    assert.ok(listed.includes(id));
    assert.deepEqual((await reader.read(cwd,id,signal)).messages.map(m=>m.text),['Release history seed','Release history answer']);
  `;
  const history = await run(node,['--input-type=module','-e',historyCheck]); assert.equal(history.code,0,`Packaged history read failed: ${history.stderr}`);
  console.log('Actual bundle: Claude SDK lists and reads isolated native history without its bundled executable');
  const componentCheck = `const {ensureVoiceComponent}=await import(${JSON.stringify(join(installed,'scripts/xon/components.mjs'))});await ensureVoiceComponent(${JSON.stringify(installed)});`;
  const voice = await run(node,['--input-type=module','-e',componentCheck]);assert.equal(voice.code,0,voice.stderr);
  assert.equal((await run(xon,['_check-release','--voice'])).code,0,'Detached ONNX/RTC/Silero imports failed');
  const voiceDownloads=()=>voiceAssets.map(asset=>downloads.filter(name=>name===asset).length);
  assert.deepEqual(voiceDownloads(),voiceAssets.map(()=>1));
  assert.equal((await run(node,['--input-type=module','-e',componentCheck])).code,0);assert.deepEqual(voiceDownloads(),voiceAssets.map(()=>1));
  await writeFile(join(dirname(config),'livekit.env'),'# Isolated configured-voice upgrade fixture\n',{mode:0o600});
  const voiceUpgrade=await run(xon,['upgrade',manifest.version]);assert.equal(voiceUpgrade.code,0,voiceUpgrade.stderr);assert.deepEqual(voiceDownloads(),voiceAssets.map(()=>1));
  assert.equal((await run(xon,['_check-release','--voice'])).code,0);
  assert.equal(createHash('sha256').update(await readFile(config)).digest('hex'),beforeConfig);assert.deepEqual(await readFile(settings.tls.cert),certificate);
  console.log('Actual bundle: continuous voice downloads once, loads the CPU binding and survives configured upgrades without another download');
} finally {
  if(started)await run(xon,['stop']);
  await new Promise(resolve=>mirror.close(resolve));await rm(root,{recursive:true,force:true});
}
