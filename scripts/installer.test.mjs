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

const source = fileURLToPath(new URL('../', import.meta.url));
async function fixture(t) {
  const root = await mkdtemp(join(tmpdir(), 'xon installer '));
  t.after(() => rm(root, { recursive: true, force: true }));
  const installer = (await readFile(join(source, 'install.sh'), 'utf8')).replaceAll('__XON_REPOSITORY__', 'example/xon');
  const candidate = join(root, 'bundle/xon');
  await mkdir(join(candidate, 'runtime/bin'), { recursive: true });
  await mkdir(join(candidate, 'scripts/xon'), { recursive: true });
  await mkdir(join(candidate, 'bin'));
  await mkdir(join(candidate, 'server/dist/src/storage'), { recursive: true });
  await cp(join(source, 'server/src/storage/schema-version.mjs'), join(candidate, 'server/dist/src/storage/schema-version.mjs'));
  for (const path of ['scripts/install-release.mjs', 'scripts/xon/environment.mjs', 'scripts/xon/service-state.mjs', 'scripts/xon/service-instance.mjs', 'scripts/xon/shell-path.mjs', 'scripts/xon/release-version.mjs', 'bin/xon']) await cp(join(source,path), join(candidate,path));
  await writeFile(join(candidate,'runtime/bin/node'), `#!/bin/sh\nexec '${process.execPath.replaceAll("'", "'\\''")}' "$@"\n`, {mode:0o700});
  await writeFile(join(candidate,'scripts/xon.mjs'), `import{readFileSync}from'node:fs';const m=JSON.parse(readFileSync(new URL('../release.json',import.meta.url)));if(process.argv[2]==='_check-release')process.exit(m.fail?1:0);console.log('Xon '+m.version);`);
  let archive, checksum, missing=false, downloadFailed=false;
  async function pack(version, extra={}) {
    await writeFile(join(candidate,'release.json'),JSON.stringify({format:1,repository:'example/xon',version,platform:'linux-x64',nodeVersion:process.versions.node,databaseSchema:10,...extra}));
    const file=join(root,'bundle.tar.gz');
    assert.equal(spawnSync('tar',['-czf',file,'-C',join(root,'bundle'),'xon']).status,0);
    archive=await readFile(file);checksum=createHash('sha256').update(archive).digest('hex');
  }
  await pack('1.0.0');
  const server=createServer((req,res)=>{
    if(req.url === '/install.sh') res.end(installer);
    else if(req.url.endsWith('.sha256')) { if(missing){res.writeHead(404).end();return;}res.end(`${checksum}  xon-server-linux-x64.tar.gz\n`); }
    else if(req.url.endsWith('.tar.gz')) { if(downloadFailed){res.writeHead(403).end();return;}res.end(archive); }
    else res.writeHead(404).end();
  });
  server.listen(0,'127.0.0.1');await once(server,'listening');
  t.after(()=>new Promise(resolve=>server.close(resolve)));
  const install=join(root,"install $literal's dir"), bin=join(root,'commands with space');
  const env={...process.env,XON_NO_MODIFY_PATH:'1',XON_CONFIG:join(root,'config/config.json'),XON_INSTALL_DIR:install,XON_BIN_DIR:bin,XON_REPO:'example/xon',XON_VERSION:'1.0.0',XON_INSTALL_TESTING:'1',XON_TEST_RELEASE_BASE:`http://127.0.0.1:${server.address().port}`};
  async function run(version='1.0.0', { pipe = false } = {}) {
    const executionEnv = { ...env, XON_VERSION: version };
    if (pipe) delete executionEnv.XON_REPO;
    const args = pipe ? ['-c', 'curl -fsSL "$1/install.sh" | sh', 'sh', env.XON_TEST_RELEASE_BASE] : [join(source, 'install.sh')];
    const child=spawn('sh',args,{env:executionEnv,stdio:['ignore','pipe','pipe']});
    let stdout='',stderr='';child.stdout.on('data',p=>stdout+=p);child.stderr.on('data',p=>stderr+=p);
    const [code]=await once(child,'close');return {code,stdout,stderr};
  }
  return {root,candidate,install,bin,env,run,pack,corrupt:()=>{checksum='0'.repeat(64)},missing:()=>{missing=true},failDownload:()=>{downloadFailed=true}};
}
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
test('generated installer works through curl | sh without XON_REPO and leaves service setup explicit', { skip: process.platform !== 'linux' }, async t => {
  const f = await fixture(t);
  const result = await f.run('1.0.0', { pipe: true });
  assert.equal(result.code, 0, result.stderr);
  assert.match(result.stderr, /% Total[\s\S]*Average Speed[\s\S]*Current/);
  assert.match(result.stdout, /下载统计：已接收 [1-9][0-9]* 字节，平均速度 [0-9.]+ 字节\/秒，耗时 [0-9.]+ 秒。/);
  assert.match(result.stdout, /安装包下载完成。[\s\S]*正在下载 SHA-256 校验文件[\s\S]*正在校验安装包[\s\S]*SHA-256 校验通过，正在解压安装包[\s\S]*正在检查运行环境并安装 Xon/);
  const launch = spawnSync(join(f.bin, 'xon'), ['--version'], { encoding: 'utf8' });
  assert.equal(launch.status, 0, launch.stderr);
  assert.match(launch.stdout, /1\.0\.0/);
  await assert.rejects(access(f.env.XON_CONFIG), { code: 'ENOENT' });
});

test('failed downloads report the transfer error without claiming completion or changing an existing installation', { skip: process.platform !== 'linux' }, async t => {
  const f = await fixture(t);
  assert.equal((await f.run()).code, 0);
  const current = await readlink(join(f.install, 'current'));
  const marker = await readFile(join(f.install, 'installation.json'));
  f.failDownload();
  const result = await f.run('1.1.0', { pipe: true });
  assert.equal(result.code, 1);
  assert.match(result.stderr, /curl: \(22\)[\s\S]*安装包下载失败/);
  assert.doesNotMatch(result.stdout, /安装包下载完成|正在校验|正在解压|正在检查运行环境/);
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
  assert.match(result.stderr, /XON_VERSION=0\.0\.1-alpha\.1/);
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
