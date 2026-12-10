import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { mkdtemp, mkdir, cp, writeFile, readFile, rm, readlink, access, symlink } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';
import { createHash } from 'node:crypto';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { DatabaseSync } from 'node:sqlite';
import { officialRepository, installerRepositoryLine } from './xon/release-version.mjs';
import { buildInstaller } from './build-installer.mjs';
import { processIdentity } from './xon/service-instance.mjs';

const source = fileURLToPath(new URL('../', import.meta.url));
async function fixture(t, { rawInstaller = false, repository = 'example/xon' } = {}) {
  const root = await mkdtemp(join(tmpdir(), 'xon installer '));
  t.after(() => rm(root, { recursive: true, force: true }));
  const raw = await readFile(join(source, 'install.sh'), 'utf8');
  const installer = rawInstaller ? raw : raw.replace(installerRepositoryLine(officialRepository), installerRepositoryLine(repository));
  const candidate = join(root, 'bundle/xon');
  await mkdir(join(candidate, 'runtime/bin'), { recursive: true });
  await mkdir(join(candidate, 'scripts/xon'), { recursive: true });
  await mkdir(join(candidate, 'bin'));
  await mkdir(join(candidate, 'server/dist/src/storage'), { recursive: true });
  await cp(join(source, 'server/src/storage/schema-version.mjs'), join(candidate, 'server/dist/src/storage/schema-version.mjs'));
  await cp(join(source, 'server/src/storage/task-activity.mjs'), join(candidate, 'server/dist/src/storage/task-activity.mjs'));
  await cp(join(source, 'server/src/storage/file-lock.mjs'), join(candidate, 'server/dist/src/storage/file-lock.mjs'));
  for (const path of ['scripts/install-release.mjs', 'scripts/xon/install-lock.mjs', 'scripts/xon/components.mjs', 'scripts/xon/install-output.mjs', 'scripts/xon/terminal-ui.mjs', 'scripts/xon/upstream-dependencies.mjs', 'scripts/xon/same-tree.mjs', 'scripts/xon/component-catalog.mjs', 'scripts/xon/download.mjs', 'scripts/xon/runtime.mjs', 'scripts/xon/environment.mjs', 'scripts/xon/service-state.mjs', 'scripts/xon/quiet-sqlite.mjs', 'scripts/xon/service-instance.mjs', 'scripts/xon/shell-path.mjs', 'scripts/xon/release-version.mjs', 'bin/xon']) await cp(join(source,path), join(candidate,path));
  await writeFile(join(candidate,'runtime/bin/node'), `#!/bin/sh\nexec '${process.execPath.replaceAll("'", "'\\''")}' "$@"\n`, {mode:0o700});
  await writeFile(join(candidate,'scripts/xon.mjs'), `import{readFileSync}from'node:fs';const m=JSON.parse(readFileSync(new URL('../release.json',import.meta.url)));if(process.argv[2]==='_check-release')process.exit(m.fail?1:0);console.log('Xon '+m.version);`);
  let archive, checksum, missing=false, downloadFailed=false, slow=false;
  const components = new Map(), requests = [];
  async function pack(version, extra={}) {
    await writeFile(join(candidate,'release.json'),JSON.stringify({format:1,repository,version,platform:'linux-x64',nodeVersion:process.versions.node,databaseSchema:10,...extra}));
    const file=join(root,'bundle.tar.gz');
    assert.equal(spawnSync('tar',['-czf',file,'-C',join(root,'bundle'),'xon']).status,0);
    archive=await readFile(file);checksum=createHash('sha256').update(archive).digest('hex');
  }
  await pack('1.0.0');
  const server=createServer((req,res)=>{
    requests.push(req.url);
    function sendArchive(bytes) {
      if(!slow){res.end(bytes);return;}
      res.writeHead(200,{'content-length':bytes.length});let offset=0;
      const chunk=Math.ceil(bytes.length/8),timer=setInterval(()=>{if(offset>=bytes.length){clearInterval(timer);res.end();return;}res.write(bytes.subarray(offset,offset+chunk));offset+=chunk;},100);
      res.on('close',()=>clearInterval(timer));
    }
    if(components.has(req.url)) {
      const bytes=components.get(req.url);
      if(req.url.endsWith('.tar.gz'))sendArchive(bytes);else res.end(bytes);
    }
    else if(req.url?.includes('xon-node-') || req.url?.startsWith('/xon-release.json')) res.writeHead(404).end();
    else if(req.url === '/install.sh') res.end(installer);
    else if(req.url==='/xon-server-linux-x64.tar.gz.sha256') { if(missing){res.writeHead(404).end();return;}res.end(`${checksum}  xon-server-linux-x64.tar.gz\n`); }
    else if(req.url==='/xon-server-linux-x64.tar.gz') {
      if(downloadFailed){res.writeHead(403).end();return;}
      sendArchive(archive);
    }
    else res.writeHead(404).end();
  });
  server.listen(0,'127.0.0.1');await once(server,'listening');
  t.after(()=>new Promise(resolve=>server.close(resolve)));
  const install=join(root,"install $literal's dir"), bin=join(root,'commands with space');
  const env={...process.env,XON_NO_MODIFY_PATH:'1',XON_CONFIG:join(root,'config/config.json'),XON_INSTALL_DIR:install,XON_BIN_DIR:bin,XON_REPO:repository,XON_VERSION:'1.0.0',XON_INSTALL_TESTING:'1',XON_TEST_RELEASE_BASE:`http://127.0.0.1:${server.address().port}`};
  async function run(version='1.0.0', { pipe = false } = {}) {
    const executionEnv = { ...env, XON_VERSION: version };
    if (pipe) delete executionEnv.XON_REPO;
    const useOverride = rawInstaller && repository !== officialRepository;
    const args = pipe ? ['-c', useOverride ? 'curl -fsSL "$1/install.sh" | XON_REPO="$2" sh' : 'curl -fsSL "$1/install.sh" | sh', 'sh', env.XON_TEST_RELEASE_BASE, env.XON_REPO] : [join(source, 'install.sh')];
    const child=spawn('sh',args,{env:executionEnv,stdio:['ignore','pipe','pipe']});
    let stdout='',stderr='';child.stdout.on('data',p=>stdout+=p);child.stderr.on('data',p=>stderr+=p);
    const [code]=await once(child,'close');return {code,stdout,stderr};
  }
  async function separateRuntime(version = '1.0.0') {
    const asset='xon-node-linux-x64.tar.gz', file=join(root,asset);
    assert.equal(spawnSync('tar',['-czf',file,'-C',candidate,'runtime']).status,0);
    const bytes=await readFile(file), digest=createHash('sha256').update(bytes).digest('hex');
    components.set('/'+asset,bytes);components.set('/'+asset+'.sha256',`${digest}  ${asset}\n`);
    await rm(join(candidate,'runtime'),{recursive:true});
    await pack(version,{format:2,components:{node:{asset,sha256:digest,version:process.versions.node}}});
  }
  async function granularComponents(version='1.0.0') {
    await separateRuntime(version);
    const metadata=JSON.parse(await readFile(join(candidate,'release.json'),'utf8'));
    const staging=join(root,'dependency'),directory=join(staging,'component'),packageDirectory=join(directory,'node_modules/fixture-claude');
    await mkdir(packageDirectory,{recursive:true});
    const files={};
    for(const [name,body] of Object.entries({'package.json':'{"type":"module","main":"index.js"}','index.js':'export const ready=true;'})) {
      await writeFile(join(packageDirectory,name),body);files[`node_modules/fixture-claude/${name}`]=createHash('sha256').update(body).digest('hex');
    }
    const text=JSON.stringify({format:1,name:'xon-claude',platform:'linux-x64',files});await writeFile(join(directory,'component.json'),text);
    const asset='xon-claude-linux-x64.tar.gz',path=join(root,asset);assert.equal(spawnSync('tar',['-czf',path,'-C',staging,'component']).status,0);
    const bytes=await readFile(path);components.set('/'+asset,bytes);
    const descriptor={asset,label:'Claude SDK',sha256:createHash('sha256').update(bytes).digest('hex'),manifestSha256:createHash('sha256').update(text).digest('hex'),packages:['fixture-claude'],requires:[]};
    await pack(version,{format:3,components:{...metadata.components,claude:descriptor},requiredComponents:['claude'],voiceComponents:[]});
    const sidecar=JSON.parse(await readFile(join(candidate,'release.json'),'utf8'));sidecar.server={asset:'xon-server-linux-x64.tar.gz',sha256:checksum};
    function publishSidecar(value=sidecar) {
      const body=JSON.stringify(value);components.set('/xon-release.json',body);components.set('/xon-release.json.sha256',`${createHash('sha256').update(body).digest('hex')}  xon-release.json\n`);
    }
    publishSidecar();return {sidecar,publishSidecar};
  }
  async function withoutSystemNode() {
    const tools=join(root,'tools');await mkdir(tools);
    for(const tool of ['curl','tar','gzip','mktemp','grep','cut','rm','mkdir','readlink','dirname','sha256sum','uname','openssl','sh','awk','wc','sleep','cat','cp','python3','stty']) {
      const path=spawnSync('sh',['-c','command -v "$1"','sh',tool],{encoding:'utf8'}).stdout.trim();await symlink(path,join(tools,tool));
    }
    env.PATH=tools;
  }
  async function upstreamDependencies({ legacy = false } = {}) {
    const dependencies = { base: [], voice: [] };
    for (const group of ['base', 'voice']) {
      const name = 'fixture-' + group, parent = join(root, name);
      await mkdir(join(parent, 'package'), { recursive: true });
      await writeFile(join(parent, 'package/package.json'), JSON.stringify({ name, version: '1.0.0' }));
      const file = join(parent, 'package.tgz');
      assert.equal(spawnSync('tar', ['-czf', file, '-C', parent, 'package']).status, 0);
      const bytes = await readFile(file), url = `https://registry.npmjs.org/${name}/-/${name}-1.0.0.tgz`;
      components.set('/registry.npmjs.org' + new URL(url).pathname, bytes);
      dependencies[group].push({ path: 'node_modules/' + name, name, version: '1.0.0', url, integrity: 'sha512-' + createHash('sha512').update(bytes).digest('base64') });
    }
    const plan = { format: 4, version: '1.0.0', repository, platform: 'linux-x64', dependencies, sourceCommit: null };
    async function publish() {
      const installer = await buildInstaller(source, root, plan);
      for (const asset of [installer.asset, installer.asset + '.sha256']) {
        components.set('/' + asset, await readFile(join(root, asset)));
      }
      return installer;
    }
    if (legacy) {
      let installer;
      if (legacy === 'bootstrap') {
        await publish();
        const asset = 'xon-installer.tar.gz', archive = join(root, asset);
        assert.equal(spawnSync('tar', ['-xzf', archive, '-C', root]).status, 0);
        await rm(join(root, 'installer/plan.json'));
        assert.equal(spawnSync('tar', ['-czf', archive, '-C', root, 'installer']).status, 0);
        const bytes = await readFile(archive), sha256 = createHash('sha256').update(bytes).digest('hex');
        components.set('/' + asset, bytes);
        components.set('/' + asset + '.sha256', sha256 + '  ' + asset + '\n');
        installer = { asset, sha256 };
      }
      await pack('1.0.0', { ...plan, installer });
      const sidecar = JSON.stringify({ format: plan.format, version: plan.version, repository, platform: plan.platform,
        dependencies, installer, server: { asset: 'xon-server-linux-x64.tar.gz', sha256: checksum } });
      components.set('/xon-install.json', sidecar);
      components.set('/xon-install.json.sha256', createHash('sha256').update(sidecar).digest('hex') + '  xon-install.json\n');
    } else {
      const installer = await publish();
      await pack('1.0.0', { ...plan, installer });
    }
    env.XON_TEST_UPSTREAM_BASE = env.XON_TEST_RELEASE_BASE;
    return { plan, publish };
  }
  return {root,candidate,install,bin,env,run,pack,separateRuntime,granularComponents,upstreamDependencies,withoutSystemNode,components,requests,corrupt:()=>{checksum='0'.repeat(64)},missing:()=>{missing=true},failDownload:()=>{downloadFailed=true},slow:()=>{slow=true}};
}

test('upstream dependencies download before core, including configured voice, and stage four only installs verified caches', {skip:process.platform!=='linux'}, async t => {
  for (const voice of [false, true]) {
    const f = await fixture(t); await f.upstreamDependencies();
    if (voice) { await mkdir(join(f.root, 'config'), { recursive: true }); await writeFile(join(f.root, 'config/livekit.env'), '# isolated saved voice configuration\n'); }
    const result = await f.run('1.0.0', { pipe: true }); assert.equal(result.code, 0, result.stderr);
    const core = f.requests.indexOf('/xon-server-linux-x64.tar.gz');
    const base = '/registry.npmjs.org/fixture-base/-/fixture-base-1.0.0.tgz', speech = '/registry.npmjs.org/fixture-voice/-/fixture-voice-1.0.0.tgz';
    assert.ok(f.requests.indexOf(base) >= 0 && f.requests.indexOf(base) < core);
    assert.ok(!f.requests.some(path => path.startsWith('/xon-install.json')));
    assert.equal(f.requests.includes(speech), voice);
    if (voice) assert.ok(f.requests.indexOf(speech) < core);
    assert.match(result.stdout, /\[2\/4\][\s\S]*  ✓ npm 依赖 · 完成 · 1\/1\n[\s\S]*\[3\/4\] Xon Server 下载\n/);
    assert.doesNotMatch(result.stdout.split('[4/4]')[1], /准备.*依赖|下载|npm 依赖/);
    assert.doesNotMatch(result.stderr, /ExperimentalWarning|trace-warnings/);
    for (const line of result.stdout.split('[4/4]')[1].split('\n').slice(1)) if (line && !line.startsWith('─') && !line.startsWith('接下来运行')) assert.ok(line.startsWith('  '), line);
    assert.ok(await readFile(join(f.install, 'current/node_modules/fixture-base/package.json')));
    const before = f.requests.filter(path => path.startsWith('/registry.npmjs.org/')).length;
    assert.equal((await f.run()).code, 0);
    assert.equal(f.requests.filter(path => path.startsWith('/registry.npmjs.org/')).length, before);
  }
});

test('dependency bootstrap corruption and plan/core mismatches fail without switching an installation', {skip:process.platform!=='linux'}, async t => {
  const f = await fixture(t); assert.equal((await f.run()).code, 0);
  const before = await readlink(join(f.install, 'current'));
  const { plan, publish } = await f.upstreamDependencies();
  const original = f.components.get('/xon-installer.tar.gz');
  f.components.set('/xon-installer.tar.gz', Buffer.from('corrupt helper'));
  const corrupt = await f.run(); assert.equal(corrupt.code, 1); assert.match(corrupt.stderr, /安装引导 SHA-256 不匹配/);
  f.components.set('/xon-installer.tar.gz', original);
  plan.dependencies.base[0].path = 'node_modules/altered'; plan.dependencies.base[0].name = 'altered';
  plan.dependencies.base[0].url = 'https://registry.npmjs.org/altered/-/altered-1.0.0.tgz';
  f.components.set('/registry.npmjs.org/altered/-/altered-1.0.0.tgz', f.components.get('/registry.npmjs.org/fixture-base/-/fixture-base-1.0.0.tgz'));
  await publish();
  const mismatch = await f.run(); assert.equal(mismatch.code, 1); assert.match(mismatch.stderr, /依赖下载清单与安装包不一致/);
  assert.equal(await readlink(join(f.install, 'current')), before);
});

test('older upstream releases still work with their standalone installation plan', { skip: process.platform !== 'linux' }, async t => {
  for (const legacy of ['sidecar', 'bootstrap']) {
    const f = await fixture(t);
    await f.upstreamDependencies({ legacy });
    const result = await f.run('1.0.0', { pipe: true });
    assert.equal(result.code, 0, result.stderr);
    assert.ok(f.requests.includes('/xon-install.json'));
    assert.ok(await readFile(join(f.install, 'current/node_modules/fixture-base/package.json')));
  }
});

test('interactive dumb terminals keep installer colors and consistent indents, while NO_COLOR disables colors', {skip:process.platform!=='linux', timeout:25000}, async t => {
  const f = await fixture(t); await f.upstreamDependencies();
  const command = ['sh', '-c', 'curl -fsSL "$1/install.sh" | sh', 'sh', f.env.XON_TEST_RELEASE_BASE];
  for (const noColor of ['', '1']) {
    const child = spawn('python3', [join(source, 'scripts/test-support/terminal.py'), JSON.stringify({ command, steps: [], columns: 80 })],
      { env: { ...f.env, TERM: 'dumb', COLORTERM: '', NO_COLOR: noColor, XON_NO_SETUP: '1' }, stdio: ['ignore', 'pipe', 'pipe'] });
    let stdout = '', stderr = ''; child.stdout.on('data', s => stdout += s); child.stderr.on('data', s => stderr += s);
    assert.equal((await once(child, 'close'))[0], 0, stderr);
    const result = JSON.parse(stdout); assert.equal(result.code, 0, result.output);
    if (noColor) assert.doesNotMatch(result.output, /\x1b/);
    else {
      assert.match(result.output, /\x1b\[34m/);
      assert.match(result.output, /  \x1b\[32m✓ 服务端生产依赖/);
    }
    const plain = result.output.replace(/\x1b\[[0-9;]*m/g, '');
    assert.match(plain, /\[4\/4\] 校验并安装\r?\n  → 正在检查运行环境并安装 Xon…\r?\n  · 安装位置：/);
    assert.doesNotMatch(result.output, /ExperimentalWarning|trace-warnings/);
  }
});

test('granular components download before core, are materialized and reuse verified caches on upgrade', {skip:process.platform!=='linux'}, async t=>{
  const f=await fixture(t);await f.granularComponents();
  const first=await f.run('1.0.0',{pipe:true});assert.equal(first.code,0,first.stderr);
  assert.ok(f.requests.indexOf('/xon-claude-linux-x64.tar.gz')<f.requests.indexOf('/xon-server-linux-x64.tar.gz'));
  assert.match(first.stdout,/Claude SDK · 完成/);
  const installed=await readlink(join(f.install,'current'));assert.match(await readFile(join(installed,'node_modules/fixture-claude/index.js'),'utf8'),/ready=true/);
  const count=()=>f.requests.filter(path=>path==='/xon-claude-linux-x64.tar.gz').length;assert.equal(count(),1);
  const repeat=await f.run();assert.equal(repeat.code,0,repeat.stderr);assert.match(repeat.stdout,/Claude SDK · 完成（复用缓存）/);assert.equal(count(),1);
  assert.equal(await readlink(join(f.install,'current')),installed);
});

test('granular bootstrap works without system Node and binds the downloaded runtime to the core manifest', {skip:process.platform!=='linux'}, async t=>{
  const f=await fixture(t);await f.granularComponents();await f.withoutSystemNode();
  const result=await f.run();assert.equal(result.code,0,result.stderr);assert.match(result.stdout,/Node.js · 完成 ·/);assert.match(result.stdout,/Claude SDK · 完成 ·/);
});

test('bootstrap/core mismatches and damaged dependency archives preserve an existing installation', {skip:process.platform!=='linux'}, async t=>{
  const f=await fixture(t);assert.equal((await f.run()).code,0);const before=await readlink(join(f.install,'current'));
  const {sidecar,publishSidecar}=await f.granularComponents('1.1.0');
  const changed=structuredClone(sidecar);changed.server.sha256='f'.repeat(64);publishSidecar(changed);
  const mismatch=await f.run('1.1.0');assert.equal(mismatch.code,1);assert.match(mismatch.stderr,/安装包与发布清单不匹配/);assert.equal(await readlink(join(f.install,'current')),before);
  publishSidecar();f.components.set('/xon-claude-linux-x64.tar.gz',Buffer.from('damaged component'));
  const damaged=await f.run('1.1.0');assert.equal(damaged.code,1);assert.match(damaged.stderr,/依赖组件 SHA-256 不匹配/);assert.equal(await readlink(join(f.install,'current')),before);
});

test('bootstrap rejects unknown component names before fetching any archive', {skip:process.platform!=='linux'}, async t=>{
  const f=await fixture(t);const {sidecar,publishSidecar}=await f.granularComponents();sidecar.requiredComponents=['../../outside'];publishSidecar();
  const result=await f.run();assert.equal(result.code,1);assert.match(result.stderr,/发布清单无效/);
  assert.ok(!f.requests.includes('/xon-server-linux-x64.tar.gz'));assert.ok(!f.requests.includes('/xon-claude-linux-x64.tar.gz'));
});

test('installer downloads dependencies before the server and refreshes all states on each single terminal line', {skip:process.platform!=='linux',timeout:20000}, async t=>{
  const f=await fixture(t);await f.separateRuntime();await f.withoutSystemNode();f.slow();
  const command=['sh',join(source,'install.sh')];
  const env={...f.env,TERM:'xterm',COLORTERM:'',XON_NO_SETUP:'1'};delete env.NO_COLOR;
  const child=spawn('python3',[join(source,'scripts/test-support/terminal.py'),JSON.stringify({command,steps:[],columns:40})],{env,stdio:['ignore','pipe','pipe']});
  let stdout='',stderr='';child.stdout.on('data',s=>stdout+=s);child.stderr.on('data',s=>stderr+=s);const [code]=await once(child,'close');assert.equal(code,0,stderr);
  const result=JSON.parse(stdout);assert.equal(result.code,0,result.output);
  assert.match(result.output,/\x1b\[34m/);assert.match(result.output,/\x1b\[32m/);
  assert.doesNotMatch(result.output,/\x1b\[(?:4[0-9]|10[0-7]|48)[;m]/);
  const plain=result.output.replace(/\x1b\[[0-9;]*m/g,'');
  for(const label of ['Node.js','Xon Server']) {
    const start=plain.indexOf('\r\x1b[2K  → '+label);assert.ok(start>=0);
    const row=plain.slice(start,plain.indexOf('\n',start));
    assert.ok((row.match(/\r\x1b\[2K/g)??[]).length>1,row);
    assert.match(row,/下载中[\s\S]*校验中[\s\S]*完成/);
    assert.match(row,/MB · [1-9][0-9]?%/);assert.match(row,/完成 · [0-9.]+ MB · 100%\r?$/);
  }
  assert.match(plain,/\[1\/4\] 检查安装环境[\s\S]*\[2\/4\] 依赖下载[\s\S]*\[3\/4\] Xon Server 下载\r?\n[\s\S]*\[4\/4\] 校验并安装/);
  assert.match(plain,/XON  Server Installer\r?\n  手机访问云服务器上的Agent/);
  assert.match(plain,/\[1\/4\] 检查安装环境\r?\n  ✓ Linux x64 · 安装工具已就绪\r?\n\r?\n\[2\/4\]/);
  assert.match(plain,/  ✓ Node.js · 完成/);assert.match(plain,/  ✓ Xon Server · 完成/);
  assert.equal((plain.match(/^─{38}\r?$/gm)??[]).length,3);
  assert.ok(f.requests.indexOf('/xon-node-linux-x64.tar.gz')<f.requests.indexOf('/xon-server-linux-x64.tar.gz'));
  assert.doesNotMatch(result.output,/% Total|Average Speed|下载统计/);
});

test('terminal download failures finish the status line before errors, including TERM=dumb', {skip:process.platform!=='linux',timeout:20000}, async t=>{
  const f=await fixture(t);f.failDownload();
  for(const term of ['xterm','dumb']) {
    const command=['sh',join(source,'install.sh')];
    const child=spawn('python3',[join(source,'scripts/test-support/terminal.py'),JSON.stringify({command,steps:[],columns:40})],{env:{...f.env,TERM:term,NO_COLOR:'1',XON_NO_SETUP:'1'},stdio:['ignore','pipe','pipe']});
    let stdout='',stderr='';child.stdout.on('data',s=>stdout+=s);child.stderr.on('data',s=>stderr+=s);const [code]=await once(child,'close');assert.equal(code,0,stderr);
    const result=JSON.parse(stdout);assert.equal(result.code,1,result.output);
    assert.match(result.output,/Xon Server · 失败[^\n]*\ncurl: \(22\)/);
    assert.equal((result.output.match(/Xon Server · 失败/g)??[]).length,1);
    assert.doesNotMatch(result.output,/Xon Server · 完成|4\/4/);
    assert.doesNotMatch(result.output,/\x1b\[[0-9;]*m/);
    assert.match(result.output,/  ! Xon Server · 失败/);
    if(term==='dumb') {
      assert.doesNotMatch(result.output,/\x1b/);
      assert.equal((result.output.match(/^  ! Xon Server ·/gm)??[]).length,1);
    }
  }
});

test('split installer reuses compatible system Node, supports spaces in paths and skips setup without a terminal', {skip:process.platform!=='linux'}, async t=>{
  const f=await fixture(t);await f.separateRuntime();
  const result=await f.run('1.0.0',{pipe:true});
  assert.equal(result.code,0,result.stderr);assert.match(result.stdout,/Node.js · 完成（复用系统/);
  assert.ok(!f.requests.some(path=>path.includes('xon-node-')));
  assert.match(result.stdout,/接下来运行：/);assert.doesNotMatch(result.stdout,/正在进入 Xon 配置向导/);
  assert.equal(spawnSync(join(f.bin,'xon'),['--version'],{encoding:'utf8'}).stdout.trim(),'Xon 1.0.0');
});

async function installInTerminal(f, steps, extra = {}) {
  const command = ['sh', '-c', 'curl -fsSL "$1/install.sh" | sh', 'sh', f.env.XON_TEST_RELEASE_BASE];
  const child = spawn('python3', [join(source, 'scripts/test-support/terminal.py'), JSON.stringify({ command, steps })], {
    env: { ...f.env, NO_COLOR: '1', ...extra }, stdio: ['ignore', 'pipe', 'pipe'],
  });
  let stdout = '', stderr = '';
  child.stdout.on('data', chunk => stdout += chunk);
  child.stderr.on('data', chunk => stderr += chunk);
  const [code] = await once(child, 'close');
  assert.equal(code, 0, stderr);
  return JSON.parse(stdout);
}

test('piped first install hands setup to the controlling terminal, while upgrades and opt-out never enter it', {skip:process.platform!=='linux',timeout:30000}, async t=>{
  const f=await fixture(t);
  await writeFile(join(f.candidate,'scripts/xon.mjs'), `if(process.argv[2]==='setup'){if(!process.stdin.isTTY)process.exit(8);console.log('TTY-HANDOFF');process.stdin.resume();await new Promise(r=>process.stdin.once('data',r));process.stdin.pause();console.log('TTY-DONE');}`);
  await f.pack('1.0.0');
  const first=await installInTerminal(f,[['TTY-HANDOFF','continue\r']]);assert.equal(first.code,0);assert.match(first.output,/TTY-DONE/);assert.doesNotMatch(first.output,/\x1b\[[0-9;]*m/);
  assert.match(first.output,/─{72}\r?\n[\s\S]*正在进入 Xon 配置向导[\s\S]*TTY-HANDOFF/);
  assert.ok(first.output.lastIndexOf('─'.repeat(72))<first.output.indexOf('TTY-HANDOFF'));
  const upgrade=await installInTerminal(f,[]);assert.equal(upgrade.code,0);assert.doesNotMatch(upgrade.output,/TTY-HANDOFF|是否现在重启|现在重启电脑端服务/);
  await rm(f.install,{recursive:true});await rm(join(f.bin,'xon'));
  const skipped=await installInTerminal(f,[],{XON_NO_SETUP:'1'});assert.equal(skipped.code,0);assert.doesNotMatch(skipped.output,/TTY-HANDOFF/);
});

test('an interactive upgrade restarts only after explicit confirmation and keeps the installed version on restart failure', { skip: process.platform !== 'linux', timeout: 30000 }, async t => {
  const f = await fixture(t);
  assert.equal((await f.run()).code, 0);
  f.env.XON_RUNTIME_DIR = join(f.root, 'runtime');
  const dataDir = join(f.root, 'state');
  await mkdir(f.env.XON_RUNTIME_DIR);
  await mkdir(join(f.root, 'config'));
  await writeFile(f.env.XON_CONFIG, JSON.stringify({ dataDir }));

  const entry = join(f.root, 'isolated-service.cjs');
  await writeFile(entry, 'setInterval(() => {}, 1000);');
  const marker = '--xon-managed=upgrade-test';
  const child = spawn(process.execPath, [entry, marker], { stdio: 'ignore' });
  const exited = once(child, 'close');
  t.after(async () => { child.kill(); await exited; });
  await once(child, 'spawn');
  const { stamp } = await processIdentity(child.pid);
  await writeFile(join(f.env.XON_RUNTIME_DIR, 'server.pid.json'), JSON.stringify({ pid: child.pid, entry, marker, stamp, config: f.env.XON_CONFIG, dataDir }));

  await writeFile(join(f.candidate, 'scripts/xon.mjs'), `
if (process.argv[2] === 'restart') {
  console.log('RESTART-CALLED');
  process.exit(Number(process.env.XON_FIXTURE_RESTART_STATUS ?? 0));
}
`);
  await f.pack('1.1.0');
  const unattended = await f.run('1.1.0', { pipe: true });
  assert.equal(unattended.code, 0, unattended.stderr);
  assert.doesNotMatch(unattended.stdout, /现在重启电脑端服务|RESTART-CALLED/);

  const prompt = '现在重启电脑端服务';
  const later = await installInTerminal(f, [[prompt, '\r']], { XON_VERSION: '1.1.0' });
  assert.equal(later.code, 0);
  assert.match(later.output, /重启会中断正在执行的任务/);
  assert.match(later.output, /稍后重启/);
  assert.doesNotMatch(later.output, /RESTART-CALLED/);

  const confirmed = await installInTerminal(f, [[prompt, '2\r']], { XON_VERSION: '1.1.0' });
  assert.equal(confirmed.code, 0);
  assert.equal(confirmed.output.match(/RESTART-CALLED/g)?.length, 1);
  assert.match(confirmed.output, /服务已重启，新版已启用/);

  await f.pack('1.2.0');
  const failed = await installInTerminal(f, [[prompt, '2\r']], { XON_VERSION: '1.2.0', XON_FIXTURE_RESTART_STATUS: '1' });
  assert.equal(failed.code, 0);
  assert.match(failed.output, /新版已安装，重启未完成/);
  assert.match(await readlink(join(f.install, 'current')), /v1\.2\.0-/);
});

test('a downloaded Node component must match the core descriptor before switching an installation', {skip:process.platform!=='linux'}, async t=>{
  const f=await fixture(t);assert.equal((await f.run()).code,0);const before=await readlink(join(f.install,'current'));
  await f.separateRuntime('1.1.0');
  await f.withoutSystemNode();
  // Simulate an incompatible previous runtime; the immutable files remain in place.
  await writeFile(join(before,'runtime/bin/node'),'#!/bin/sh\nexit 1\n',{mode:0o700});
  const bytes=Buffer.from('wrong component');const digest=createHash('sha256').update(bytes).digest('hex');
  f.components.set('/xon-node-linux-x64.tar.gz',bytes);f.components.set('/xon-node-linux-x64.tar.gz.sha256',`${digest}  xon-node-linux-x64.tar.gz\n`);
  const result=await f.run('1.1.0');assert.equal(result.code,1);
  assert.equal(await readlink(join(f.install,'current')),before);
  assert.doesNotMatch(result.stdout,/Node.js · 完成/);
});

test('an incompatible system Node falls back to a verified private runtime and subsequent installs reuse it', {skip:process.platform!=='linux'}, async t=>{
  const f=await fixture(t);await f.separateRuntime();await mkdir(f.bin);
  await writeFile(join(f.bin,'node'),'#!/bin/sh\nexit 1\n',{mode:0o700});f.env.PATH=`${f.bin}:${process.env.PATH}`;
  const first=await f.run();assert.equal(first.code,0,first.stderr);assert.match(first.stdout,/Node.js · 完成 · [0-9.]+ MB · 100%/);
  const count=()=>f.requests.filter(path=>path==='/xon-node-linux-x64.tar.gz').length;assert.equal(count(),1);
  const repeat=await f.run();assert.equal(repeat.code,0,repeat.stderr);assert.match(repeat.stdout,/Node.js · 完成（复用缓存/);assert.equal(count(),1);
});

test('legacy complete bundles still install without system Node or detached runtime assets', {skip:process.platform!=='linux'}, async t=>{
  const f=await fixture(t);await f.withoutSystemNode();
  const result=await f.run();assert.equal(result.code,0,result.stderr);
  assert.match(result.stdout,/Node.js · 待主包确认/);
  assert.equal(spawnSync(join(f.bin,'xon'),['--version'],{encoding:'utf8'}).stdout.trim(),'Xon 1.0.0');
});

test('missing or damaged runtime components cannot install a split bundle', {skip:process.platform!=='linux'}, async t=>{
  const f=await fixture(t);await f.separateRuntime();await f.withoutSystemNode();
  const checksum=f.components.get('/xon-node-linux-x64.tar.gz.sha256');
  f.components.delete('/xon-node-linux-x64.tar.gz.sha256');
  const missing=await f.run();assert.equal(missing.code,1);assert.match(missing.stderr,/缺少 Node.js 校验文件/);
  await assert.rejects(access(join(f.install,'current')),{code:'ENOENT'});
  f.components.set('/xon-node-linux-x64.tar.gz.sha256',checksum);
  f.components.set('/xon-node-linux-x64.tar.gz',Buffer.from('damaged runtime'));
  const damaged=await f.run();assert.equal(damaged.code,1);assert.match(damaged.stderr,/Node.js SHA-256 不匹配/);
  assert.match(damaged.stdout,/Node.js · 失败/);assert.doesNotMatch(damaged.stdout,/Node.js · 完成|3\/4/);
});

test('verified runtime archives must also match the server descriptor before switching versions', {skip:process.platform!=='linux'}, async t=>{
  const f=await fixture(t);assert.equal((await f.run()).code,0);const before=await readlink(join(f.install,'current'));
  await f.separateRuntime('1.1.0');await f.withoutSystemNode();
  await writeFile(join(before,'runtime/bin/node'),'#!/bin/sh\nexit 1\n',{mode:0o700});
  await f.pack('1.1.0',{format:2,components:{node:{asset:'xon-node-linux-x64.tar.gz',sha256:'0'.repeat(64),version:process.versions.node}}});
  const result=await f.run('1.1.0');assert.equal(result.code,1);assert.match(result.stderr,/Node.js 与发布声明不匹配/);
  assert.equal(await readlink(join(f.install,'current')),before);
  assert.doesNotMatch(result.stdout,/Xon 1.1.0 已安装/);
});

test('installer switches complete versioned bundles, repeats safely and leaves configuration/data untouched', {skip:process.platform!=='linux'},async t=>{
  const f=await fixture(t);
  assert.equal((await f.run()).code,0);
  const first=await readlink(join(f.install,'current'));
  assert.equal((await f.run()).code,0);assert.equal(await readlink(join(f.install,'current')),first);
  const config={dataDir:join(f.root,'data'),note:'PRIVATE'};await mkdir(join(f.root,'config'));await mkdir(config.dataDir);await writeFile(f.env.XON_CONFIG,JSON.stringify(config));
  const db=new DatabaseSync(join(config.dataDir,'xon.sqlite'));db.exec("CREATE TABLE runs(status TEXT); INSERT INTO runs VALUES('completed'); PRAGMA user_version=9");db.close();
  const before=await readFile(join(config.dataDir,'xon.sqlite'));
  await f.pack('1.1.0');const result=await f.run('1.1.0');assert.equal(result.code,0,result.stderr);
  assert.notEqual(await readlink(join(f.install,'current')),first);await access(first);
  assert.equal(await readFile(f.env.XON_CONFIG,'utf8'),JSON.stringify(config));assert.deepEqual(await readFile(join(config.dataDir,'xon.sqlite')),before);
  const version=spawnSync(join(f.bin,'xon'),['--version'],{encoding:'utf8'});assert.equal(version.status,0);assert.match(version.stdout,/1.1.0/);
});
for (const [label, options] of [
  ['main installer with the official default', { rawInstaller: true, repository: officialRepository }],
  ['main installer with a fork override', { rawInstaller: true }],
  ['fork release installer with its own default', {}],
]) {
  test(`${label} works through curl | sh and leaves service setup explicit`, { skip: process.platform !== 'linux' }, async t => {
    const f = await fixture(t, options);
    const result = await f.run('1.0.0', { pipe: true });
    assert.equal(result.code, 0, result.stderr);
    assert.doesNotMatch(result.stdout + result.stderr, /% Total|Average Speed|下载统计|字节\/秒/);
    assert.match(result.stdout, /Xon Server · 完成 · [0-9.]+ MB · 100%\n/);
    assert.equal((result.stdout.match(/^  ✓ Xon Server ·/gm) ?? []).length, 1);
    assert.equal((result.stdout.match(/^  ✓ Node.js ·/gm) ?? []).length, 1);
    assert.doesNotMatch(result.stdout, /\x1b|\r|正在校验安装包|正在解压安装包/);
    assert.match(result.stdout, /\[4\/4\] 校验并安装[\s\S]*正在检查运行环境并安装 Xon/);
    assert.ok(result.stdout.includes(`  · 安装位置：${f.install}\n`));
    assert.match(result.stdout, /已安装[\s\S]*─{72}\n接下来运行：/);
    const launch = spawnSync(join(f.bin, 'xon'), ['--version'], { encoding: 'utf8' });
    assert.equal(launch.status, 0, launch.stderr);
    assert.match(launch.stdout, /1\.0\.0/);
    await assert.rejects(access(f.env.XON_CONFIG), { code: 'ENOENT' });
  });
}

test('failed downloads report the transfer error without claiming completion or changing an existing installation', { skip: process.platform !== 'linux' }, async t => {
  const f = await fixture(t);
  assert.equal((await f.run()).code, 0);
  const current = await readlink(join(f.install, 'current'));
  const marker = await readFile(join(f.install, 'installation.json'));
  f.failDownload();
  const result = await f.run('1.1.0', { pipe: true });
  assert.equal(result.code, 1);
  assert.match(result.stderr, /curl: \(22\)[\s\S]*安装包下载失败/);
  assert.doesNotMatch(result.stdout, /100%|正在校验|正在解压|正在检查运行环境/);
  assert.match(result.stdout, /Xon Server · 失败 · [0-9.]+ MB/);
  assert.equal(await readlink(join(f.install, 'current')), current);
  assert.deepEqual(await readFile(join(f.install, 'installation.json')), marker);
});

test('explicit Alpha installation and upgrade use unified v tags and preserve the installed launcher', { skip: process.platform !== 'linux' }, async t => {
  const f = await fixture(t);
  await f.pack('0.0.1-alpha.1');
  const first = await f.run('v0.0.1-alpha.1', { pipe: true });
  assert.equal(first.code, 0, first.stderr);
  assert.equal(JSON.parse(await readFile(join(f.install, 'installation.json'))).tag, 'v0.0.1-alpha.1');
  await f.pack('0.0.1-alpha.2');
  const second = await f.run('0.0.1-alpha.2');
  assert.equal(second.code, 0, second.stderr);
  assert.equal(JSON.parse(await readFile(join(f.install, 'installation.json'))).tag, 'v0.0.1-alpha.2');
  assert.equal(spawnSync(join(f.bin, 'xon'), ['--version'], { encoding: 'utf8' }).stdout.trim(), 'Xon 0.0.1-alpha.2');
});

test('a missing stable release explains how to explicitly select an Alpha without installing anything', { skip: process.platform !== 'linux' }, async t => {
  const f = await fixture(t);
  await mkdir(f.bin);
  await writeFile(join(f.bin, 'curl'), '#!/bin/sh\nexit 22\n', { mode: 0o700 });
  f.env.PATH = `${f.bin}:${f.env.PATH}`;
  const result = await f.run('latest');
  assert.equal(result.code, 1);
  assert.match(result.stderr, /显式设置 XON_VERSION/);
  await assert.rejects(access(join(f.install, 'installation.json')), { code: 'ENOENT' });
});

test('a truncated piped installer cannot begin installation', async () => {
  const installer = await readFile(join(source, 'install.sh'), 'utf8');
  const partial = installer.slice(0, installer.lastIndexOf('\n}\n'));
  const child = spawn('sh', [], { stdio: ['pipe', 'ignore', 'pipe'], env: { PATH: process.env.PATH } });
  let stderr = '';
  child.stderr.on('data', chunk => stderr += chunk);
  child.stdin.end(partial);
  const [code] = await once(child, 'close');
  assert.notEqual(code, 0);
  assert.match(stderr, /[Ss]yntax error/);
  assert.ok(!stderr.includes('Xon 安装失败'));
});
test('bad or missing checksum and failed runtime probe preserve a working install', {skip:process.platform!=='linux'},async t=>{
  const f=await fixture(t);assert.equal((await f.run()).code,0);const before=await readlink(join(f.install,'current'));
  await f.pack('1.1.0',{fail:true});assert.equal((await f.run('1.1.0')).code,1);assert.equal(await readlink(join(f.install,'current')),before);
  await f.pack('1.1.0');f.corrupt();assert.equal((await f.run('1.1.0')).code,1);assert.equal(await readlink(join(f.install,'current')),before);
  f.missing();assert.equal((await f.run('1.1.0')).code,1);assert.equal(await readlink(join(f.install,'current')),before);
});
test('installer refuses unmanaged commands and active tasks without migrating the database', {skip:process.platform!=='linux'},async t=>{
  const f=await fixture(t);await mkdir(f.bin);await writeFile(join(f.bin,'xon'),'personal executable');
  assert.equal((await f.run()).code,1);assert.equal(await readFile(join(f.bin,'xon'),'utf8'),'personal executable');
  await rm(join(f.bin,'xon'));await mkdir(join(f.root,'config'));await mkdir(join(f.root,'data'));
  await writeFile(f.env.XON_CONFIG,JSON.stringify({dataDir:join(f.root,'data')}));
  const db=new DatabaseSync(join(f.root,'data/xon.sqlite'));db.exec("CREATE TABLE runs(status TEXT); INSERT INTO runs VALUES('running'); PRAGMA user_version=9");
  try { const result=await f.run();assert.equal(result.code,1);assert.match(result.stderr,/仍有执行中任务/);assert.equal(db.prepare('PRAGMA user_version').get().user_version,9); }
  finally{db.close();}
});

test('an older release cannot downgrade a newer database', {skip:process.platform!=='linux'},async t=>{
  const f=await fixture(t);await mkdir(join(f.root,'config'));await mkdir(join(f.root,'data'));await writeFile(f.env.XON_CONFIG,JSON.stringify({dataDir:join(f.root,'data')}));
  const db=new DatabaseSync(join(f.root,'data/xon.sqlite'));db.exec('PRAGMA user_version=11');
  try { const result=await f.run();assert.equal(result.code,1);assert.match(result.stderr,/数据库版本比安装包更新/);assert.equal(db.prepare('PRAGMA user_version').get().user_version,11); }
  finally{db.close();}
});

test('a known interrupted install can finish, while a launcher pinned to one release is rejected', {skip:process.platform!=='linux'},async t=>{
  const f=await fixture(t);assert.equal((await f.run()).code,0);
  const target=await readlink(join(f.install,'current'));
  await rm(join(f.install,'current'));
  assert.equal((await f.run()).code,0);assert.equal(await readlink(join(f.install,'current')),target);
  await rm(join(f.bin,'xon'));await symlink(join(target,'bin/xon'),join(f.bin,'xon'));
  const result=await f.run();assert.equal(result.code,1);assert.match(result.stderr,/命令位置已有其他文件/);
});

test('reinstall repairs corrupted files and reuses the verified replacement', { skip: process.platform !== 'linux' }, async t => {
  const f = await fixture(t);
  assert.equal((await f.run()).code, 0);
  const original = await readlink(join(f.install, 'current'));
  await rm(join(original, 'runtime/bin/node'));
  const reinstall = await f.run();
  assert.equal(reinstall.code, 0, reinstall.stderr);
  const repaired = await readlink(join(f.install, 'current'));
  assert.notEqual(repaired, original);
  await access(join(repaired, 'runtime/bin/node'));
  await access(original);
  const launch = spawnSync(join(f.bin, 'xon'), ['--version'], { encoding: 'utf8' });
  assert.equal(launch.status, 0, launch.stderr);
  assert.match(launch.stdout, /1\.0\.0/);
  assert.equal((await f.run()).code, 0);
  assert.equal(await readlink(join(f.install, 'current')), repaired);
});
