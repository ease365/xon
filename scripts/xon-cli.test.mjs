import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, writeFile, readFile, rm, symlink } from 'node:fs/promises';
import { join, dirname } from 'node:path';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { createServer } from 'node:net';
import { setTimeout as wait } from 'node:timers/promises';
import { parseEnvironment, encodeEnvironment, runtimeEnvironment } from './xon/environment.mjs';
import { systemdQuote } from './xon/autostart.mjs';
import { configureShellPath } from './xon/shell-path.mjs';
import { probeServicePort } from './xon/service-instance.mjs';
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
  const envPath = join(f.root, 'custom runtime.env');
  f.env.XON_ENV_FILE = envPath;
  delete f.env.XON_TRAE_BIN;
  await writeFile(join(f.bin, 'traecli'), '#!/bin/sh\nexit 1\n', { mode: 0o700 });
  const traex = join(f.bin, 'traex');
  await writeFile(traex, '#!/bin/sh\n[ "$*" = "acp serve --help" ]\n', { mode: 0o700 });
  const first=await f.run('setup','--host','127.0.0.1','--port','18765','--no-voice');assert.equal(first.code,0,first.stderr);assert.ok(!first.stdout.includes('private-fixture-only'));
  assert.ok(first.stdout.includes(`主机配置  ${f.env.XON_CONFIG}`));
  assert.ok(first.stdout.includes(`终端环境  ${envPath}`));
  assert.match(first.stdout, /下次修改配置[\s\S]*xon setup[\s\S]*xon env[\s\S]*xon restart/);
  assert.doesNotMatch(first.stdout, /云语音配置|livekit\.env|livekit\.yaml/);
  const config=JSON.parse(await readFile(f.env.XON_CONFIG,'utf8'));assert.equal(config.port,18765);assert.equal(config.claudeBinary,join(f.bin,'fake-agent'));assert.equal(config.traeBinary,traex);
  const cert=await readFile(config.tls.cert),environment=await readFile(envPath);
  const directory = dirname(f.env.XON_CONFIG);
  const speechPath = join(directory, 'speech.env');
  const livekitEnv = join(directory, 'livekit.env');
  const livekitYaml = join(directory, 'livekit.yaml');
  await writeFile(speechPath, 'MIMO_API_KEY="fixture-private-speech"\n');
  await writeFile(livekitEnv, 'XON_LIVEKIT_API_SECRET="fixture-private-livekit"\n');
  await writeFile(livekitYaml, '# fixture-private-livekit-yaml\n');
  const repeat = await f.run('setup', '--host', '192.0.2.5', '--no-voice');
  assert.equal(repeat.code, 0, repeat.stderr);
  for (const file of [speechPath, livekitEnv, livekitYaml]) assert.ok(repeat.stdout.includes(file));
  assert.doesNotMatch(repeat.stdout, /fixture-private-speech|fixture-private-livekit/);
  assert.deepEqual(await readFile(config.tls.cert),cert);assert.deepEqual(await readFile(envPath),environment);assert.equal(JSON.parse(await readFile(f.env.XON_CONFIG,'utf8')).host,'127.0.0.1');
  assert.equal((await f.run('doctor')).code,0);
});
test('bad setup input and unknown commands do not initialize data',async t=>{
  const f=await fixture(t);assert.equal((await f.run('setup','--host','0.0.0.0','--no-voice')).code,1);assert.equal((await f.run('nonsense')).code,1);
  await assert.rejects(readFile(f.env.XON_CONFIG),{code:'ENOENT'});
});

test('doctor and the service share saved PATH, explicit overrides, and Agent capability checks', async t => {
  const f = await fixture(t);
  const setup = await f.run('setup', '--host', '127.0.0.1', '--no-voice');
  assert.equal(setup.code, 0, setup.stderr);
  const config = JSON.parse(await readFile(f.env.XON_CONFIG, 'utf8'));
  const codex = join(f.bin, 'codex');
  await writeFile(codex, '#!/bin/sh\n[ "$1" = --version ]\n', { mode: 0o700 });
  const trae = join(f.bin, 'trae');
  await writeFile(trae, '#!/bin/sh\n[ "$1" = --version ]\n', { mode: 0o700 });
  const envPath = join(dirname(f.env.XON_CONFIG), 'runtime.env');
  await writeFile(envPath, encodeEnvironment({ PATH: f.bin, XON_TRAE_BIN: trae }));
  delete f.env.XON_CODEX_BIN;
  const doctor = await f.run('doctor');
  assert.equal(doctor.code, 0, doctor.stderr);
  assert.match(doctor.stdout, /Codex：可运行，登录状态需在 CLI 中确认/);
  assert.match(doctor.stdout, /Claude Code：CLI 可运行，未确认 Claude Code 登录/);
  assert.match(doctor.stdout, /TRAE：已找到，但 ACP 命令不可用/);

  const { configuredAgents } = await import('../server/dist/src/adapters/registry.js');
  const saved = { ...f.env, ...await runtimeEnvironment(f.env.XON_CONFIG) };
  const availableNames = (config, env) => configuredAgents(config, env).agents().filter(agent => agent.available).map(agent => agent.id);
  assert.deepEqual(availableNames(config, saved), ['codex']);
  assert.deepEqual(availableNames({ ...config, codexBinary: join(f.root, 'missing') }, saved), []);
  assert.deepEqual(availableNames({ ...config, codexBinary: join(f.root, 'missing') }, { ...saved, XON_CODEX_BIN: codex }), ['codex']);

  await writeFile(config.claudeBinary, '#!/bin/sh\ncase "$*" in\n  --version) echo "2.1.295 (Claude Code)" ;;\n  "auth status") echo \'{"loggedIn":true}\' ;;\n  *) exit 5 ;;\nesac\n');
  assert.match((await f.run('doctor')).stdout, /Claude Code：可运行，已登录/);
  assert.deepEqual(availableNames(config, saved), ['claude', 'codex']);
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
test('explicit autostart uses a quoted stable launcher without starting or restarting the service',{skip:process.platform!=='linux'},async t=>{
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
  const wizard = await pairingWizard(f);
  const command = setupCommand(wizard.root, {}, ['--host', '127.0.0.1', '--port', '18765']);
  async function terminal(steps,term='xterm-256color') {
    const child=spawn('python3',[join(source,'scripts/test-support/terminal.py'),JSON.stringify({command,columns:32,steps})],{env:{...f.env,TERM:term,NO_COLOR:'1'},stdio:['ignore','pipe','pipe']});
    let stdout='',stderr='';child.stdout.on('data',s=>stdout+=s);child.stderr.on('data',s=>stderr+=s);const [code]=await once(child,'close');assert.equal(code,0,stderr);return JSON.parse(stdout);
  }
  const steps=[['选择语音能力','\r'],['手机如何连接开发主机','\r']];
  const first=await terminal(steps);assert.equal(first.code,0);assert.match(first.output,/配置完成/);assert.doesNotMatch(first.output,/\x1b\[[0-9;]*m/);
  assert.match(first.output, /QR-FIXTURE/);
  assert.doesNotMatch(first.output, /现在启动并显示手机配对码/);
  const config=await readFile(f.env.XON_CONFIG),certificate=await readFile(JSON.parse(config).tls.cert);
  const cancelled=await terminal([['选择语音能力','\r'],['手机如何连接开发主机','\x1b']]);assert.equal(cancelled.code,1);assert.match(cancelled.output,/配置已取消/);
  assert.deepEqual(await wizard.actions(), [['start'], ['pair']]);
  assert.deepEqual(await readFile(f.env.XON_CONFIG),config);assert.deepEqual(await readFile(JSON.parse(config).tls.cert),certificate);
  const plain=await terminal(steps,'dumb');assert.equal(plain.code,0);assert.doesNotMatch(plain.output,/\x1b\[/);
});

const interfaceAddress = address => [{ address, family: 'IPv4', internal: false }];
async function pairingWizard(f) {
  const root = join(f.root, 'wizard');
  await mkdir(join(root, 'scripts'), { recursive: true });
  await symlink(join(source, 'server'), join(root, 'server'));
  await symlink(join(source, 'scripts/export-runtime-env.mjs'), join(root, 'scripts/export-runtime-env.mjs'));
  const log = join(root, 'actions.jsonl');
  await writeFile(join(root, 'scripts/xon.mjs'), `
    import { appendFileSync } from 'node:fs';
    const args = process.argv.slice(2);
    if (args[0] === 'autostart') {
      await import(${JSON.stringify(new URL('./xon.mjs', import.meta.url).href)});
    } else {
      appendFileSync(${JSON.stringify(log)}, JSON.stringify(args) + '\\n');
      if (args[0] === 'start') console.log('本机地址：https://127.0.0.1:8765');
      else if (args[0] === 'pair') console.log('QR-FIXTURE');
      else process.exitCode = 1;
    }
  `);
  return {
    root,
    async actions() {
      const text = await readFile(log, 'utf8').catch(error => {
        if (error.code === 'ENOENT') return '';
        throw error;
      });
      return text.split('\n').filter(Boolean).map(line => JSON.parse(line));
    },
  };
}

function setupCommand(root, interfaces, args = []) {
  const module = new URL('./xon/setup.mjs', import.meta.url).href;
  return [process.execPath, '--input-type=module', '-e', `
    import os from 'node:os';
    import { syncBuiltinESMExports } from 'node:module';
    os.networkInterfaces = () => (${JSON.stringify(interfaces)});
    syncBuiltinESMExports();
    const { setup } = await import(${JSON.stringify(module)});
    await setup(${JSON.stringify(root)}, ${JSON.stringify(args)});
  `];
}

test('installer and setup agree on color fallbacks and divider width in a PTY', t => {
  if (process.platform === 'win32' || spawnSync('python3', ['--version'], { stdio: 'ignore' }).status !== 0) {
    t.skip('Python3 PTY support unavailable');
    return;
  }
  const installer = ['sh', '-c', 'exec sh "$1" </dev/null', 'sh', join(source, 'install.sh')];
  const installOutput = new URL('./xon/install-output.mjs', import.meta.url).href;
  const setupOutput = new URL('./xon/terminal-ui.mjs', import.meta.url).href;
  const wizard = [process.execPath, '--input-type=module', '-e', `
    import { installMessage, installRule } from ${JSON.stringify(installOutput)};
    import { terminalUI } from ${JSON.stringify(setupOutput)};
    installMessage('✓ 安装完成');
    installRule();
    terminalUI().banner('配置向导', '连接你的开发主机');
  `];
  const cases = [
    { columns: 100, env: { TERM: 'xterm-256color', COLORTERM: 'truecolor' }, width: 72, blue: '38;2;121;169;255', green: '38;2;126;231;135' },
    { columns: 80, env: { TERM: 'xterm-direct' }, width: 72, blue: '38;2;121;169;255', green: '38;2;126;231;135' },
    { columns: 40, env: { TERM: 'xterm-256color' }, width: 38, blue: '38;5;75', green: '38;5;114' },
    { columns: 0, env: { TERM: 'xterm', COLUMNS: '50' }, width: 48, blue: '34', green: '32' },
    { columns: 60, env: { TERM: 'xterm-256color', NO_COLOR: '1' }, width: 58 },
  ];
  for (const { columns, env, width, blue, green } of cases) {
    const terminal = command => {
      const parameters = JSON.stringify({ command, columns });
      const result = spawnSync('python3', [join(source, 'scripts/test-support/terminal.py'), parameters], {
        env: { ...process.env, COLORTERM: '', NO_COLOR: '', COLUMNS: '', ...env, XON_REPO: 'invalid' },
        encoding: 'utf8', timeout: 10000,
      });
      assert.equal(result.status, 0, result.stderr);
      return JSON.parse(result.stdout);
    };
    const start = terminal(installer);
    assert.equal(start.code, 1);
    assert.match(start.output, /XON_REPO 格式无效/);
    const setup = terminal(wizard);
    assert.equal(setup.code, 0, setup.output);

    const paint = (color, text) => color ? `\x1b[${color}m${text}\x1b[0m` : text;
    const divider = paint(blue, '─'.repeat(width));
    const rules = output => output.split(/\r?\n/).filter(line => line.includes('─'));
    assert.deepEqual(rules(start.output), [divider, divider]);
    assert.deepEqual(rules(setup.output), [divider, divider, divider]);
    assert.ok(setup.output.includes(`  ${paint(green, '✓ 安装完成')}`));
  }
});

async function setupTerminal(f, command, steps, color = false, transcript, rows = 40) {
  const env = { ...f.env, TERM: 'xterm-256color', COLORTERM: '', NO_COLOR: '1' };
  if (color) delete env.NO_COLOR;
  const child = spawn('python3', [join(source, 'scripts/test-support/terminal.py'), JSON.stringify({ command, columns: 80, rows, steps, transcript })],
    { env, stdio: ['ignore', 'pipe', 'pipe'] });
  let stdout = '', stderr = '';
  child.stdout.on('data', data => stdout += data);
  child.stderr.on('data', data => stderr += data);
  assert.equal((await once(child, 'close'))[0], 0, stderr);
  const result = JSON.parse(stdout);
  assert.equal(result.code, 0, transcript ? 'Pairing command failed' : result.output);
  assert.equal(result.steps, steps.length);
  return result.output;
}

async function waitForPairingOutput(path, pattern) {
  const deadline = Date.now() + 8000;
  while (Date.now() < deadline) {
    const text = await readFile(path, 'utf8').catch(error => {
      if (error.code !== 'ENOENT') throw error;
      return '';
    });
    const result = pattern.exec(text);
    if (result) return result[0];
    await wait(25);
  }
  throw new Error('Pairing terminal did not reach the expected state');
}

test('pairing only displays a QR and clears it on confirmation, expiry or cancellation', { timeout: 20000 }, async t => {
  if (process.platform === 'win32' || spawnSync('python3', ['--version'], { stdio: 'ignore' }).status !== 0) {
    t.skip('Python3 PTY support unavailable');
    return;
  }
  const f = await fixture(t);
  assert.equal((await f.run('setup', '--host', '127.0.0.1', '--no-voice')).code, 0);
  const config = JSON.parse(await readFile(f.env.XON_CONFIG, 'utf8'));
  const { Store } = await import('../server/dist/src/storage/store.js');
  const store = new Store(join(config.dataDir, 'xon.sqlite'));
  t.after(() => store.close());

  const command = [process.execPath, join(source, 'scripts/xon.mjs'), 'pair'];
  const transcript = join(f.root, 'pairing-terminal');
  const output = setupTerminal(f, command, [['等待手机扫码配对', 'p']], false, transcript);
  await waitForPairingOutput(transcript, /[█▀▄]/);
  const pairing = store.relaySubjects().find(subject => subject.kind === 'pairing');
  assert.ok(pairing);
  store.confirmRelayPairing(pairing.subject);
  const completed = await output;
  assert.ok(/\x1b\[\?1049h[\s\S]*[█▀▄][\s\S]*\x1b\[\?1049l✓ 手机已配对。/.test(completed));
  assert.ok(!completed.includes('SQLite is an experimental feature'));
  assert.doesNotMatch(completed, /配对文本|"secret"\s*:/);

  const expiring = join(f.root, 'expiring-terminal');
  const expired = setupTerminal(f, command, [], false, expiring);
  await waitForPairingOutput(expiring, /等待手机扫码配对/);
  store.db.prepare('UPDATE pairing SET expiresAt=?').run('2000-01-01T00:00:00.000Z');
  assert.ok((await expired).includes('\x1b[?1049l配对码已过期'));

  const cancelled = await setupTerminal(f, command, [['等待手机扫码配对', '\x1b']], false, join(f.root, 'cancelled-terminal'));
  assert.ok(cancelled.includes('\x1b[?1049l已退出配对等待'));

  const cramped = await setupTerminal(f, command, [['请放大终端以显示二维码', '\x1b']], false, join(f.root, 'cramped-terminal'), 24);
  assert.match(cramped, /至少 \d+ 列 × \d+ 行/);
  assert.doesNotMatch(cramped, /[█▀▄]|配对文本|"secret"\s*:/);

  const plain = await f.run('pair');
  assert.equal(plain.code, 0);
  assert.match(plain.stdout, /[█▀▄]/);
  assert.doesNotMatch(plain.stdout, /"type"\s*:|"secret"\s*:/);
  assert.ok(!plain.stdout.includes('\x1b[?1049h'));

  const json = spawnSync(process.execPath, [join(source, 'server/dist/src/main.js'), 'pair', '--json'], {
    env: f.env, encoding: 'utf8',
  });
  assert.notEqual(json.status, 0);
  assert.match(json.stderr, /Usage: pair/);
  assert.equal(json.stdout, '');
});

test('SQLite warning filter forwards all other warnings', () => {
  const filter = join(source, 'scripts/xon/quiet-sqlite.mjs');
  const result = spawnSync(process.execPath, ['--import', filter, '-e', `
    process.emitWarning('SQLite is an experimental feature and might change at any time', 'ExperimentalWarning');
    process.emitWarning('Other experimental warning', 'ExperimentalWarning');
  `], { encoding: 'utf8' });
  assert.equal(result.status, 0);
  assert.doesNotMatch(result.stderr, /SQLite is an experimental feature/);
  assert.match(result.stderr, /ExperimentalWarning: Other experimental warning/);
});

async function occupyDefaultSetupPort(t) {
  const server = createServer();
  server.listen(8765, '127.0.0.1');
  try { await once(server, 'listening'); }
  catch (error) { if (error.code === 'EADDRINUSE') return; throw error; }
  t.after(() => new Promise(resolve => server.close(resolve)));
}

test('setup asks about autostart in host settings and enables it only when host configuration exists', { timeout: 20000 }, async t => {
  if (process.platform === 'win32' || spawnSync('python3', ['--version'], { stdio: 'ignore' }).status !== 0) {
    t.skip('Python3 PTY support unavailable');
    return;
  }
  const f = await fixture(t);
  if (process.platform !== 'linux') {
    const shim = Buffer.from("Object.defineProperty(process, 'platform', { value: 'linux' });").toString('base64');
    f.env.NODE_OPTIONS = `--import=data:text/javascript;base64,${shim}`;
  }
  await mkdir(f.env.XON_INSTALL_DIR);
  await writeFile(join(f.env.XON_INSTALL_DIR, 'installation.json'), JSON.stringify({
    format: 1, root: f.env.XON_INSTALL_DIR, bin: f.bin,
  }));
  const log = join(f.root, 'autostart-commands');
  const unit = join(f.env.XDG_CONFIG_HOME, 'systemd/user/xon-server.service');
  for (const tool of ['systemctl', 'loginctl', 'systemd-detect-virt']) {
    await writeFile(join(f.bin, tool), `#!${process.execPath}
      import { appendFileSync } from 'node:fs';
      const tool = ${JSON.stringify(tool)}, args = process.argv.slice(2);
      appendFileSync(${JSON.stringify(log)}, JSON.stringify([tool, ...args]) + '\\n');
      if (tool === 'systemd-detect-virt') process.exit(process.env.XON_TEST_CONTAINER === '1' ? 0 : 1);
      if (args.includes('is-enabled')) process.exit(process.env.XON_TEST_ENABLED === '1' ? 0 : 1);
      if (args.includes('show-environment') && process.env.XON_TEST_NO_USER_SYSTEMD === '1') process.exit(1);
      if (args.includes('enable-linger') && process.env.XON_TEST_LINGER_DENIED === '1') process.exit(1);
    `, { mode: 0o700 });
  }
  const args = ['setup', '--host', '127.0.0.1', '--port', '18765', '--no-voice'];
  const wizard = await pairingWizard(f);
  const command = setupCommand(wizard.root, {}, args.slice(1));
  const chooseLan = ['手机如何连接开发主机', '1\r'];
  const skipConnection = ['手机如何连接开发主机', '3\r'];
  const chooseAutostart = ['开机自动启动 Xon', '2\r'];
  const calls = async () => (await readFile(log, 'utf8')).trim().split('\n').map(line => JSON.parse(line));
  const enablesAutostart = call => call.includes('enable') || call.includes('enable-linger');

  const missingConfig = await setupTerminal(f, command, [chooseAutostart, skipConnection]);
  assert.match(missingConfig, /连接：暂不配置[\s\S]*开机自启动尚未开启，请先完成主机配置/);
  await assert.rejects(readFile(f.env.XON_CONFIG), { code: 'ENOENT' });
  await assert.rejects(readFile(unit), { code: 'ENOENT' });
  assert.ok(!(await calls()).some(enablesAutostart));
  assert.deepEqual(await wizard.actions(), []);

  const enabled = await setupTerminal(f, command, [chooseAutostart, chooseLan]);
  assert.match(enabled, /\[1\/3\] 电脑端设置[\s\S]*开机自动启动 Xon[\s\S]*\[2\/3\] 语音配置[\s\S]*\[3\/3\] 连接手机/);
  assert.match(enabled, /服务配置和 TLS 证书已就绪[\s\S]*开机自启动已启用[\s\S]*QR-FIXTURE/);
  const unitText = await readFile(unit, 'utf8');
  assert.ok(unitText.includes(`ExecStart="${f.bin}/xon" _supervise`));
  assert.match(unitText, /\[Install\]\nWantedBy=default\.target/);

  const afterFirstEnable = await calls();
  assert.ok(afterFirstEnable.some(call => call.includes('enable')));
  assert.ok(afterFirstEnable.some(call => call.includes('enable-linger')));
  const unattended = await f.run(...args);
  assert.equal(unattended.code, 0, unattended.stderr);
  assert.match(unattended.stdout, /手动启动并配对[\s\S]*xon start[\s\S]*xon pair/);
  assert.deepEqual(await calls(), afterFirstEnable);
  await rm(unit);

  const later = await setupTerminal(f, command, [['开机自动启动 Xon', '\r'], chooseLan]);
  assert.match(later, /› 1\. 暂不开启[\s\S]*QR-FIXTURE/);
  await assert.rejects(readFile(unit), { code: 'ENOENT' });
  assert.ok(!(await calls()).slice(afterFirstEnable.length).some(enablesAutostart));

  f.env.XON_TEST_LINGER_DENIED = '1';
  const denied = await setupTerminal(f, command, [chooseAutostart, chooseLan]);
  delete f.env.XON_TEST_LINGER_DENIED;
  assert.match(denied, /开机自启动设置未完成[\s\S]*QR-FIXTURE/);
  await assert.rejects(readFile(unit), { code: 'ENOENT' });

  const beforeSkip = await wizard.actions();
  const skipped = await setupTerminal(f, command, [chooseAutostart, skipConnection]);
  assert.match(skipped, /连接：暂不配置[\s\S]*开机自启动已启用/);
  assert.equal(await readFile(unit, 'utf8'), unitText);
  assert.deepEqual(await wizard.actions(), beforeSkip);

  const recorded = await calls();
  assert.ok(!recorded.some(call => call.some(arg => ['start', 'restart', '--now'].includes(arg))));

  for (const option of ['XON_TEST_ENABLED', 'XON_TEST_CONTAINER', 'XON_TEST_NO_USER_SYSTEMD']) {
    f.env[option] = '1';
    const output = await setupTerminal(f, command, [chooseLan]);
    delete f.env[option];
    assert.doesNotMatch(output, /开机自动启动 Xon/);
    assert.match(output, /QR-FIXTURE/);
    assert.equal(await readFile(unit, 'utf8'), unitText);
  }
  assert.ok(!(await calls()).slice(recorded.length).some(enablesAutostart));
  assert.deepEqual(await wizard.actions(), Array.from({ length: 6 }, () => [['start'], ['pair']]).flat());
});

test('setup can skip phone configuration before creating host settings', { timeout: 20000 }, async t => {
  if (process.platform === 'win32' || spawnSync('python3', ['--version'], { stdio: 'ignore' }).status !== 0) {
    t.skip('Python3 PTY support unavailable');
    return;
  }
  const f = await fixture(t);
  const command = setupCommand(source, {}, ['--no-voice']);
  const output = await setupTerminal(f, command, [['手机如何连接开发主机', '3\r']]);
  assert.match(output, /3\. 暂不配置/);
  assert.match(output, /连接：暂不配置[\s\S]*稍后配置[\s\S]*xon setup/);
  assert.doesNotMatch(output, /手机扫码配对|配对地址|服务端口|准备本机证书|中继配置已保存|配置存放位置|xon start|xon pair/);
  await assert.rejects(readFile(f.env.XON_CONFIG), { code: 'ENOENT' });
  await assert.rejects(readFile(join(dirname(f.env.XON_CONFIG), 'runtime.env')), { code: 'ENOENT' });
});

test('setup goes straight to LAN pairing with one address and the default port', { timeout: 20000 }, async t => {
  if (process.platform === 'win32' || spawnSync('python3', ['--version'], { stdio: 'ignore' }).status !== 0) {
    t.skip('Python3 PTY support unavailable');
    return;
  }
  try { await probeServicePort('127.0.0.1', 8765); }
  catch (error) {
    if (error.code !== 'EADDRINUSE') throw error;
    t.skip('Default Xon port is already in use');
    return;
  }
  const f = await fixture(t);
  const wizard = await pairingWizard(f);
  const command = setupCommand(wizard.root, { lan0: interfaceAddress('127.0.0.1') }, ['--no-voice']);
  const output = await setupTerminal(f, command, [['手机如何连接开发主机', '\r']]);
  assert.doesNotMatch(output, /多个 IPv4 地址|服务端口|按 Enter 使用默认|现在启动并显示手机配对码/);
  assert.match(output, /配对地址：https:\/\/127\.0\.0\.1:8765/);
  assert.match(output, /点击「扫描配对二维码」并扫描下方二维码。\r?\nQR-FIXTURE/);
  assert.deepEqual(await wizard.actions(), [['start'], ['pair']]);
  const config = JSON.parse(await readFile(f.env.XON_CONFIG, 'utf8'));
  assert.equal(config.host, '127.0.0.1');
  assert.equal(config.port, 8765);
});

test('setup asks for a LAN interface and shows an editable default when the port is occupied', { timeout: 20000 }, async t => {
  if (process.platform === 'win32' || spawnSync('python3', ['--version'], { stdio: 'ignore' }).status !== 0) {
    t.skip('Python3 PTY support unavailable');
    return;
  }
  const f = await fixture(t);
  const wizard = await pairingWizard(f);
  await occupyDefaultSetupPort(t);
  const port = await probeServicePort('127.0.0.1', 0);
  const command = setupCommand(wizard.root, { lan0: interfaceAddress('192.0.2.10'), vpn0: interfaceAddress('127.0.0.1') }, ['--no-voice']);
  const output = await setupTerminal(f, command, [
    ['手机如何连接开发主机', '\r'],
    ['127.0.0.1（vpn0）', '2\r'],
    ['按 Enter 使用默认 ', `${port}\r`],
  ], true);
  const rule = `\x1b[38;5;75m${'─'.repeat(72)}\x1b[0m`;
  const banner = [
    '', rule, '', '  \x1b[38;5;75mXON\x1b[0m  配置向导',
    '  连接你的开发主机 · 随时可按 Esc / Ctrl+C 退出', '', rule, '',
    '\x1b[38;5;75m[1/3]\x1b[0m 电脑端设置',
  ].join('\r\n');
  assert.ok(output.startsWith(banner));
  assert.ok(output.includes('  \x1b[38;5;114m✓\x1b[0m Claude Code：已找到'));
  assert.ok(output.includes('\x1b[38;5;75m  › 1. 局域网 / VPN 直连'));
  assert.match(output, /手机如何连接开发主机[\s\S]*开发主机有多个 IPv4 地址[\s\S]*服务端口 8765 已被占用/);
  assert.match(output, /\x1b\[\?25h  \x1b\[1m服务端口\x1b\[0m\x1b\[2m  按 Enter 使用默认 \x1b\[0m\x1b\[1;38;5;75m/);
  const config = JSON.parse(await readFile(f.env.XON_CONFIG, 'utf8'));
  assert.equal(config.host, '127.0.0.1');
  assert.equal(config.port, port);
  assert.deepEqual(await wizard.actions(), [['start'], ['pair']]);
});

test('setup pairs using the selected connection mode and preserves an existing relay', { timeout: 20000 }, async t => {
  if (process.platform === 'win32' || spawnSync('python3', ['--version'], { stdio: 'ignore' }).status !== 0) {
    t.skip('Python3 PTY support unavailable');
    return;
  }
  const f = await fixture(t);
  const wizard = await pairingWizard(f);
  await occupyDefaultSetupPort(t);
  const command = setupCommand(wizard.root, { lan0: interfaceAddress('127.0.0.1'), vpn0: interfaceAddress('192.0.2.10') });
  async function terminal(mode) {
    const steps = [
      ['选择语音能力', '\r'], ['手机如何连接开发主机', mode],
    ];
    const output = await setupTerminal(f, command, steps);
    return output.replace(/\x1b\[[0-9;?]*[A-Za-z]/g, '');
  }
  const config = async () => JSON.parse(await readFile(f.env.XON_CONFIG, 'utf8'));
  const defaultAddress = 'https://relay.xon.ease365.me';
  const first = await terminal('2\r');
  assert.match(first, /\[2\/3\] 语音配置[\s\S]*\[3\/3\] 连接手机[\s\S]*QR-FIXTURE/);
  assert.ok(first.includes('1. 暂不配置（后续可执行xon setup重新配置）'));
  assert.ok(first.includes('2. 听写&播报（语音转文字+文字转语音，需要配置火山/小米 TTS&ASR apikey）'));
  assert.ok(first.includes('3. 听写&播报&实时通话（完整语音能力，需要配置火山/小米 TTS&ASR apikey）'));
  assert.doesNotMatch(first, /IPv4 地址|服务端口|配对地址|中继 HTTPS 地址|现在启动并显示手机配对码/);
  assert.ok(!first.includes(defaultAddress));
  const initial = await config();
  assert.equal(initial.relay.url, defaultAddress);
  assert.equal(initial.host, '127.0.0.1');
  assert.notEqual(initial.port, 8765);
  const firstPair = [['start'], ['pair', '--transport', 'relay']];
  assert.deepEqual(await wizard.actions(), firstPair);
  const custom = 'https://relay.example.test';
  assert.equal((await f.run('relay', 'enable', custom)).code, 0);
  const existingConfig = await readFile(f.env.XON_CONFIG);
  const skipped = await setupTerminal(f, command, [
    ['选择语音能力', '\r'], ['手机如何连接开发主机', '3\r'],
  ]);
  assert.match(skipped, /连接：暂不配置[\s\S]*配置存放位置[\s\S]*主机配置/);
  assert.doesNotMatch(skipped, /手机扫码配对|中继配置已保存|QR-FIXTURE/);
  assert.deepEqual(await readFile(f.env.XON_CONFIG), existingConfig);
  assert.deepEqual(await wizard.actions(), firstPair);
  const reopened = await terminal('\r');
  const updated = await config();
  assert.equal(updated.relay.url, custom);
  assert.equal(updated.host, initial.host);
  assert.equal(updated.port, initial.port);
  assert.match(reopened, /1\. 局域网 \/ VPN 直连并配对[\s\S]*2\. 跨网络连接（Xon 中继）并配对/);
  assert.doesNotMatch(reopened, /本机地址|配对地址|中继 HTTPS 地址|中继配置已保存/);
  assert.ok(!reopened.includes(custom));
  assert.match(reopened, /点击「扫描配对二维码」并扫描下方二维码。\r?\nQR-FIXTURE/);
  assert.match(reopened, /QR-FIXTURE[\s\S]*配置存放位置[\s\S]*下次修改配置/);

  const direct = await terminal('1\r');
  assert.doesNotMatch(direct, /保留现有连接配置|中继 HTTPS 地址/);
  assert.match(direct, /连接：局域网 \/ VPN 直连/);
  assert.match(direct, /点击「扫描配对二维码」并扫描下方二维码。\r?\nQR-FIXTURE/);
  assert.deepEqual(await config(), updated);
  assert.deepEqual(await wizard.actions(), [...firstPair, ...firstPair, ['start'], ['pair']]);
});
