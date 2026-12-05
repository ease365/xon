import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, writeFile, readFile, rm, symlink } from 'node:fs/promises';
import { join, dirname } from 'node:path';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { parseEnvironment, encodeEnvironment } from './xon/environment.mjs';
import { systemdQuote } from './xon/autostart.mjs';
import { configureShellPath } from './xon/shell-path.mjs';
import { DatabaseSync } from 'node:sqlite';

const source=fileURLToPath(new URL('../',import.meta.url));
async function fixture(t){
  const root=await mkdtemp(join(tmpdir(),'xon commands '));t.after(()=>rm(root,{recursive:true,force:true}));
  const bin=join(root,'bin');await mkdir(bin);
  const fake=join(bin,'fake-agent');await writeFile(fake,'#!/bin/sh\n[ "$1" = --version ] || exit 5\nprintf "2.1.302\\n"\n',{mode:0o700});
  const env={...process.env,XDG_CONFIG_HOME:join(root,'config'),XDG_STATE_HOME:join(root,'state'),XON_CONFIG:join(root,'config/xon/config.json'),XON_CLAUDE_BIN:fake,XON_CODEX_BIN:join(root,'missing'),XON_OPENCODE_BIN:join(root,'missing'),XON_PI_BIN:join(root,'missing'),XON_TRAE_BIN:join(root,'missing'),ANTHROPIC_API_KEY:'private-fixture-only',XON_INSTALL_DIR:join(root,'installed'),XON_BIN_DIR:bin,PATH:`${bin}:${process.env.PATH}`};
  async function run(...args){
    const child=spawn(process.execPath,[join(source,'scripts/xon.mjs'),...args],{env,stdio:['ignore','pipe','pipe']});let stdout='',stderr='';child.stdout.on('data',s=>stdout+=s);child.stderr.on('data',s=>stderr+=s);const[code]=await once(child,'close');return{code,stdout,stderr};
  }
  return{root,bin,env,run};
}
test('setup initializes with detected CLI and preserves certificates, project config and private environment on repeat',async t=>{
  const f=await fixture(t);
  delete f.env.XON_TRAE_BIN;
  await writeFile(join(f.bin, 'traecli'), '#!/bin/sh\nexit 1\n', { mode: 0o700 });
  const traex = join(f.bin, 'traex');
  await writeFile(traex, '#!/bin/sh\n[ "$*" = "acp serve --help" ]\n', { mode: 0o700 });
  const first=await f.run('setup','--host','127.0.0.1','--port','18765','--no-voice');assert.equal(first.code,0,first.stderr);assert.ok(!first.stdout.includes('private-fixture-only'));
  const config=JSON.parse(await readFile(f.env.XON_CONFIG,'utf8'));assert.equal(config.port,18765);assert.equal(config.claudeBinary,join(f.bin,'fake-agent'));assert.equal(config.traeBinary,traex);
  const cert=await readFile(config.tls.cert),environment=await readFile(join(dirname(f.env.XON_CONFIG),'runtime.env'));
  assert.equal((await f.run('setup','--host','192.0.2.5','--no-voice')).code,0);
  assert.deepEqual(await readFile(config.tls.cert),cert);assert.deepEqual(await readFile(join(dirname(f.env.XON_CONFIG),'runtime.env')),environment);assert.equal(JSON.parse(await readFile(f.env.XON_CONFIG,'utf8')).host,'127.0.0.1');
  assert.equal((await f.run('doctor')).code,0);
});
test('bad setup input and unknown commands do not initialize data',async t=>{
  const f=await fixture(t);assert.equal((await f.run('setup','--host','0.0.0.0','--no-voice')).code,1);assert.equal((await f.run('nonsense')).code,1);
  await assert.rejects(readFile(f.env.XON_CONFIG),{code:'ENOENT'});
});
test('relay setup preserves TLS identity and database version, and never recreates a missing configured relay key',async t=>{
  const f=await fixture(t);assert.equal((await f.run('setup','--host','127.0.0.1','--no-voice')).code,0);
  const config=JSON.parse(await readFile(f.env.XON_CONFIG,'utf8'));
  const cert=await readFile(config.tls.cert),keyPath=join(dirname(f.env.XON_CONFIG),'relay-identity.pem');
  const db=new DatabaseSync(join(config.dataDir,'xon.sqlite'));db.exec('PRAGMA user_version=9');
  try {
    assert.equal((await f.run('relay','enable','http://untrusted.example.test')).code,1);
    const enabled=await f.run('relay','enable','https://relay.example.test');assert.equal(enabled.code,0,enabled.stderr);
    assert.ok(!enabled.stdout.includes('PRIVATE KEY'));assert.equal(db.prepare('PRAGMA user_version').get().user_version,9);
    const relayKey=await readFile(keyPath);
    assert.equal((await f.run('relay','enable','https://relay.example.test')).code,0);
    assert.deepEqual(await readFile(keyPath),relayKey);assert.deepEqual(await readFile(config.tls.cert),cert);
    await rm(keyPath);assert.equal((await f.run('relay','enable','https://relay.example.test')).code,1);
    await assert.rejects(readFile(keyPath),{code:'ENOENT'});
    assert.equal((await f.run('relay','disable')).code,0);
    assert.equal(JSON.parse(await readFile(f.env.XON_CONFIG,'utf8')).relay,undefined);
    assert.deepEqual(await readFile(config.tls.cert),cert);
  } finally { db.close(); }
});

test('pairing from a newer installation cannot migrate an older running database',async t=>{
  const f=await fixture(t);assert.equal((await f.run('setup','--host','127.0.0.1','--no-voice')).code,0);
  const config=JSON.parse(await readFile(f.env.XON_CONFIG,'utf8'));
  const db=new DatabaseSync(join(config.dataDir,'xon.sqlite'));db.exec('PRAGMA user_version=9');
  try { const pair=await f.run('pair');assert.equal(pair.code,1);assert.match(pair.stderr,/数据库与已安装版本不同/);assert.equal(db.prepare('PRAGMA user_version').get().user_version,9);assert.ok(!pair.stdout.includes('secret')); }
  finally {db.close();}
});
test('autostart is explicit, uses a quoted stable launcher and never starts/restarts or enables at installation time',{skip:process.platform!=='linux'},async t=>{
  const f=await fixture(t);assert.equal((await f.run('setup','--host','127.0.0.1','--no-voice')).code,0);
  await mkdir(f.env.XON_INSTALL_DIR);await writeFile(join(f.env.XON_INSTALL_DIR,'installation.json'),JSON.stringify({format:1,root:f.env.XON_INSTALL_DIR,bin:f.bin}));
  const log=join(f.root,'system-commands');
  for(const tool of ['systemctl','loginctl'])await writeFile(join(f.bin,tool),`#!${process.execPath}\nimport{appendFileSync}from'node:fs';appendFileSync(${JSON.stringify(log)},JSON.stringify([${JSON.stringify(tool)},...process.argv.slice(2)])+'\\n');if(process.argv.includes('is-active')||process.argv.includes('is-enabled'))process.exit(1);`,{mode:0o700});
  await writeFile(join(f.bin,'xon'),'#!/bin/sh\nexit 0\n',{mode:0o700});
  const enable=await f.run('autostart','enable');assert.equal(enable.code,0,enable.stderr);
  const unit=await readFile(join(f.env.XDG_CONFIG_HOME,'systemd/user/xon-server.service'),'utf8');assert.ok(unit.includes(`ExecStart="${f.bin}/xon" _supervise`));assert.ok(!unit.includes('API_KEY'));
  const calls=(await readFile(log,'utf8')).trim().split('\n').map(s=>JSON.parse(s));assert.ok(calls.some(c=>c.includes('enable-linger')));assert.ok(!calls.some(c=>c.some(s=>['start','restart','--now'].includes(s))));
  const analyzer=spawnSync('systemd-analyze',['--user','verify',join(f.env.XDG_CONFIG_HOME,'systemd/user/xon-server.service')],{encoding:'utf8'});
  if(!analyzer.error)assert.equal(analyzer.status,0,analyzer.stderr);
  assert.equal((await f.run('autostart','disable')).code,0);assert.equal((await f.run('autostart','status')).code,0);
});
test('environment values remain literal and systemd paths escape dollars, percent and quotes',()=>{
  const values={KEY:'literal $HOME $(touch nowhere) `unsafe` "quote" \\ slash'};assert.deepEqual(parseEnvironment(encodeEnvironment(values)),values);
  assert.equal(systemdQuote('/x/$literal%name"',true),'"/x/$$literal%%name\\""');
  assert.throws(()=>parseEnvironment('KEY=unquoted'),/格式无效/);assert.throws(()=>encodeEnvironment({KEY:'one\ntwo'}));
});

test('shell PATH setup preserves profiles, repeats once and treats executable-looking paths literally',async t=>{
  const root=await mkdtemp(join(tmpdir(),'xon path '));t.after(()=>rm(root,{recursive:true,force:true}));
  const bin=join(root,"literal's $(touch SHOULD_NOT_EXIST) `echo unsafe`"),profile=join(root,'.bash_profile');
  await writeFile(profile,'# User content\n');
  for(let i=0;i<2;i++)await configureShellPath(bin,{home:root,shell:'/bin/bash'});
  const text=await readFile(profile,'utf8');assert.ok(text.startsWith('# User content\n'));assert.equal(text.split('Added by Xon installer').length,2);
  const result=spawnSync('bash',['--noprofile','--norc','-c','source "$1"; printf "%s" "$PATH"','bash',profile],{encoding:'utf8',cwd:root});assert.equal(result.status,0);assert.ok(result.stdout.split(':').includes(bin));
  await assert.rejects(readFile(join(root,'SHOULD_NOT_EXIST')),{code:'ENOENT'});
});

test('interactive voice setup hides the key in a real terminal and does not write incomplete settings',{skip:process.platform==='win32',timeout:20000},async t=>{
  if(spawnSync('python3',['--version'],{stdio:'ignore'}).status!==0){t.skip('Python3 PTY support unavailable');return;}
  const f=await fixture(t);assert.equal((await f.run('setup','--host','127.0.0.1','--no-voice')).code,0);
  const program=`import os,pty,subprocess,select,time,sys,json,fcntl,termios,struct
master,slave=pty.openpty()
fcntl.ioctl(slave,termios.TIOCSWINSZ,struct.pack('HHHH',24,100,0,0))
p=subprocess.Popen(json.loads(sys.argv[1]),stdin=slave,stdout=slave,stderr=slave)
os.close(slave)
output=b''
def wait_for(text):
 global output
 deadline=time.monotonic()+8
 while text.encode() not in output:
  if time.monotonic()>deadline:raise AssertionError('Terminal prompt timeout')
  if select.select([master],[],[],.1)[0]:output+=os.read(master,4096)
try:
 wait_for('选择语音能力');os.write(master,b'2\\r')
 wait_for('语音服务商');os.write(master,b'\\r')
 wait_for('API Key');os.write(master,b'private-hidden-fixture\\r')
 wait_for('ASR 资源 ID')
 assert b'private-hidden-fixture' not in output
 print('Key input remains hidden')
finally:
 p.terminate();p.wait(timeout=5);os.close(master)
`;
  const child=spawn('python3',['-c',program,JSON.stringify([process.execPath,join(source,'scripts/xon.mjs'),'setup'])],{env:f.env,stdio:['ignore','pipe','pipe']});
  let stderr='';child.stderr.on('data',s=>stderr+=s);child.stdout.resume();const[code]=await once(child,'close');assert.equal(code,0,stderr);
  await assert.rejects(readFile(join(dirname(f.env.XON_CONFIG),'speech.env')),{code:'ENOENT'});
});

test('setup menus complete in a narrow terminal, preserve identity on cancel and support plain terminals', {skip:process.platform==='win32',timeout:30000}, async t=>{
  if (spawnSync('python3', ['--version'], { stdio: 'ignore' }).status !== 0) {
    t.skip('Python3 PTY support unavailable');
    return;
  }
  const f=await fixture(t);
  async function terminal(steps,term='xterm-256color') {
    const command=[process.execPath,join(source,'scripts/xon.mjs'),'setup','--host','127.0.0.1','--port','18765'];
    const child=spawn('python3',[join(source,'scripts/test-support/terminal.py'),JSON.stringify({command,columns:32,steps})],{env:{...f.env,TERM:term,NO_COLOR:'1'},stdio:['ignore','pipe','pipe']});
    let stdout='',stderr='';child.stdout.on('data',s=>stdout+=s);child.stderr.on('data',s=>stderr+=s);const [code]=await once(child,'close');assert.equal(code,0,stderr);return JSON.parse(stdout);
  }
  const steps=[['选择语音能力','\r'],['手机如何连接开发主机','\r'],['手机扫码配对','\r']];
  const first=await terminal(steps);assert.equal(first.code,0);assert.match(first.output,/配置完成/);assert.doesNotMatch(first.output,/\x1b\[[0-9;]*m/);
  const config=await readFile(f.env.XON_CONFIG),certificate=await readFile(JSON.parse(config).tls.cert);
  const cancelled=await terminal([['选择语音能力','\r'],['手机如何连接开发主机','\x1b']]);assert.equal(cancelled.code,1);assert.match(cancelled.output,/配置已取消/);
  assert.deepEqual(await readFile(f.env.XON_CONFIG),config);assert.deepEqual(await readFile(JSON.parse(config).tls.cert),certificate);
  const plain=await terminal(steps,'dumb');assert.equal(plain.code,0);assert.doesNotMatch(plain.output,/\x1b\[/);
});

test('setup prompts explain Enter defaults inline and show a cursor while typing', { timeout: 20000 }, async t => {
  if (process.platform === 'win32' || spawnSync('python3', ['--version'], { stdio: 'ignore' }).status !== 0) {
    t.skip('Python3 PTY support unavailable');
    return;
  }
  const f = await fixture(t);
  const command = [process.execPath, join(source, 'scripts/xon.mjs'), 'setup', '--no-voice'];
  const steps = [
    ['按 Enter 使用默认 ', '\r'],
    ['8765', '18765\r'],
    ['手机如何连接开发主机', '\r'],
    ['手机扫码配对', '\r'],
  ];
  const env = { ...f.env, TERM: 'xterm-256color' };
  delete env.NO_COLOR;
  const child = spawn('python3', [join(source, 'scripts/test-support/terminal.py'), JSON.stringify({ command, columns: 80, steps })],
    { env, stdio: ['ignore', 'pipe', 'pipe'] });
  let stdout = '', stderr = '';
  child.stdout.on('data', data => stdout += data);
  child.stderr.on('data', data => stderr += data);
  assert.equal((await once(child, 'close'))[0], 0, stderr);
  const result = JSON.parse(stdout);
  assert.equal(result.code, 0);
  assert.equal(result.steps, steps.length);
  assert.match(result.output, /\x1b\[\?25h\x1b\[1m开发主机 IPv4 地址\x1b\[0m\x1b\[2m  按 Enter 使用默认 \x1b\[0m\x1b\[1;36m/);
  const output = result.output.replace(/\x1b\[[0-9;?]*[A-Za-z]/g, '');
  const address = /开发主机 IPv4 地址  按 Enter 使用默认 ([\d.]+) · 输入可修改  › /.exec(output);
  assert.ok(address);
  assert.match(output, /服务端口  按 Enter 使用默认 8765 · 输入可修改  › 18765/);
  const config = JSON.parse(await readFile(f.env.XON_CONFIG, 'utf8'));
  assert.equal(config.host, address[1]);
  assert.equal(config.port, 18765);
});

test('setup defaults the relay, keeps a custom address and pairs only on confirmation', { timeout: 20000 }, async t => {
  if (process.platform === 'win32' || spawnSync('python3', ['--version'], { stdio: 'ignore' }).status !== 0) {
    t.skip('Python3 PTY support unavailable');
    return;
  }
  const f = await fixture(t);
  const wizard = join(f.root, 'wizard');
  await mkdir(join(wizard, 'scripts'), { recursive: true });
  await symlink(join(source, 'server'), join(wizard, 'server'));
  await symlink(join(source, 'scripts/export-runtime-env.mjs'), join(wizard, 'scripts/export-runtime-env.mjs'));
  const actions = join(wizard, 'actions.jsonl');
  await writeFile(join(wizard, 'scripts/xon.mjs'), `
    import { appendFileSync } from 'node:fs';
    const args = process.argv.slice(2);
    appendFileSync(${JSON.stringify(actions)}, JSON.stringify(args) + '\\n');
    if (args[0] === 'pair') console.log('QR-FIXTURE');
  `);
  const module = new URL('./xon/setup.mjs', import.meta.url).href;
  const command = [process.execPath, '--input-type=module', '-e',
    `import { setup } from ${JSON.stringify(module)}; await setup(${JSON.stringify(wizard)}, ['--host', '127.0.0.1', '--port', '18765']);`];
  async function terminal(address, action) {
    const steps = [
      ['选择语音能力', '\r'], ['手机如何连接开发主机', '2\r'],
      [address, '\r'], ['手机扫码配对', action],
    ];
    const child = spawn('python3', [join(source, 'scripts/test-support/terminal.py'), JSON.stringify({ command, steps, columns: 100 })],
      { env: { ...f.env, TERM: 'xterm', NO_COLOR: '1' }, stdio: ['ignore', 'pipe', 'pipe'] });
    let stdout = '', stderr = '';
    child.stdout.on('data', data => stdout += data);
    child.stderr.on('data', data => stderr += data);
    assert.equal((await once(child, 'close'))[0], 0, stderr);
    const result = JSON.parse(stdout);
    assert.equal(result.code, 0, result.output);
    assert.equal(result.steps, steps.length);
    return result.output.replace(/\x1b\[[0-9;?]*[A-Za-z]/g, '');
  }
  const config = async () => JSON.parse(await readFile(f.env.XON_CONFIG, 'utf8'));
  const defaultAddress = 'https://relay.xon.ease365.me';
  const first = await terminal(defaultAddress, '\r');
  assert.match(first, /2\/3  可选语音[\s\S]*3\/3  连接手机[\s\S]*中继 HTTPS 地址[\s\S]*手机扫码配对/);
  assert.equal((await config()).relay.url, defaultAddress);
  await assert.rejects(readFile(actions), { code: 'ENOENT' });
  const custom = 'https://relay.example.test';
  assert.equal((await f.run('relay', 'enable', custom)).code, 0);
  const reopened = await terminal(custom, '2\r');
  assert.equal((await config()).relay.url, custom);
  assert.match(reopened, /选择「Xon 中继」并扫描下方二维码。\r?\nQR-FIXTURE/);
  assert.deepEqual((await readFile(actions, 'utf8')).trim().split('\n').map(line => JSON.parse(line)),
    [['start'], ['pair', '--transport', 'relay']]);
});
