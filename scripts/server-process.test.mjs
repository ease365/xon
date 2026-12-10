import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { createServer } from 'node:net';
import { once } from 'node:events';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { mkdtemp, mkdir, cp, writeFile, readFile, rm, access, realpath } from 'node:fs/promises';

const repo = fileURLToPath(new URL('../', import.meta.url));
async function fixture(t) {
  const root = await mkdtemp(join(tmpdir(), 'xon scripts '));
  for (const path of ['scripts', 'server/dist/src/storage', 'runtime']) await mkdir(join(root, path), { recursive: true });
  for (const path of ['scripts/start.sh', 'scripts/stop.sh', 'scripts/status.sh', 'scripts/server-process.mjs', 'scripts/xon.mjs']) await cp(join(repo, path), join(root, path));
  await cp(join(repo, 'scripts/xon'), join(root, 'scripts/xon'), { recursive: true });
  await cp(join(repo, 'server/src/storage/task-activity.mjs'), join(root, 'server/dist/src/storage/task-activity.mjs'));
  await cp(join(repo, 'server/src/storage/file-lock.mjs'), join(root, 'server/dist/src/storage/file-lock.mjs'));
  const key = join(root, 'key.pem'), cert = join(root, 'cert.pem');
  assert.equal(spawnSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', key, '-out', cert, '-days', '1', '-subj', '/CN=localhost'], { stdio: 'ignore' }).status, 0);
  const net = createServer(); net.listen(0, '127.0.0.1'); await once(net, 'listening');
  const port = net.address().port; await new Promise(resolve => net.close(resolve));
  const config = join(root, 'config.json'), entered = join(root, 'entry-started');
  const injection = join(root, 'must-not-exist');
  const token = 'literal $HOME $(touch ' + injection + ') `echo unsafe` "quoted" \\ value';
  await writeFile(join(root, 'expected.json'), JSON.stringify(token));
  await writeFile(config, JSON.stringify({ host: '127.0.0.1', port, tls: { key, cert }, entered, expected: join(root, 'expected.json') }));
  await writeFile(join(root, 'runtime.env'), `ANTHROPIC_AUTH_TOKEN="${token.replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"\n`);
  await writeFile(join(root, 'speech.env'), 'VOLCENGINE_SPEECH_API_KEY="fixture-speech-key"\n');
  await writeFile(join(root, 'server/dist/src/main.js'), `
    const fs = require('node:fs'), https = require('node:https');
    const config = JSON.parse(fs.readFileSync(process.env.XON_CONFIG, 'utf8'));
    if (process.env.ANTHROPIC_AUTH_TOKEN !== JSON.parse(fs.readFileSync(config.expected, 'utf8'))) process.exit(7);
    const speechKey = process.env.XON_SPEECH_PROVIDER === 'mimo' ? process.env.MIMO_API_KEY : process.env.VOLCENGINE_SPEECH_API_KEY;
    if (!speechKey?.startsWith('fixture-speech-key')) process.exit(8);
    fs.writeFileSync(config.entered, speechKey);
    const server = https.createServer({ key: fs.readFileSync(config.tls.key), cert: fs.readFileSync(config.tls.cert) }, (_req, res) => { res.setHeader('content-type', 'application/json'); res.end('{"status":"ok"}'); });
    server.listen(config.port, config.host, () => console.log('fixture-ready'));
    const stop = () => {
      if (config.lateAdmission) {
        const { DatabaseSync } = require('node:sqlite');
        const db = new DatabaseSync(require('node:path').join(config.dataDir, 'xon.sqlite'));
        try { db.exec("INSERT INTO runs VALUES('queued')"); }
        catch (error) { fs.writeFileSync(config.lateAdmission, String(error.errcode)); }
        finally { db.close(); }
      }
      server.close(() => process.exit(0));
    };
    process.on('SIGTERM', stop); process.on('SIGINT', stop);
  `);
  const env = { ...process.env, XON_CONFIG: config, XON_RUNTIME_DIR: join(root, 'runtime'), XON_NODE_BIN: process.execPath };
  const launch = (action, args = [], extraEnv = {}) => {
    const options = { env: { ...env, ...extraEnv }, cwd: dirname(root), stdio: ['ignore', 'pipe', 'pipe'] };
    if (action === 'xon') return spawn(process.execPath, [join(root, 'scripts/xon.mjs'), ...args], options);
    if (['ensure', 'inspect'].includes(action)) {
      return spawn(process.execPath, [join(root, 'scripts/server-process.mjs'), action, ...args], options);
    }
    return spawn('bash', [join(root, `scripts/${action}.sh`), ...args], options);
  };
  const run = async (action, args = [], extraEnv) => {
    const child = launch(action, args, extraEnv);
    let stdout = '', stderr = '';
    child.stdout.on('data', chunk => { stdout += chunk; });
    child.stderr.on('data', chunk => { stderr += chunk; });
    const timer = setTimeout(() => child.kill('SIGTERM'), 40000);
    try { const [code] = await once(child, 'close'); return { code, stdout, stderr }; }
    finally { clearTimeout(timer); }
  };
  t.after(async () => { await run('stop'); await rm(root, { recursive: true, force: true }); });
  return { root, port, config, entered, injection, run, launch, pidPath: join(root, 'runtime/server.pid.json') };
}

test('start restarts an existing Server and reloads the environment from another cwd', { timeout: 60000 }, async t => {
  const f = await fixture(t);
  assert.equal((await f.run('status')).code, 3);
  const start = await f.run('start');
  assert.equal(start.code, 0, start.stderr);
  const first = JSON.parse(await readFile(f.pidPath, 'utf8'));
  await writeFile(join(f.root, 'speech.env'), 'VOLCENGINE_SPEECH_API_KEY="fixture-speech-key-reloaded"\n');
  const duplicate = await f.run('start');
  assert.equal(duplicate.code, 0, duplicate.stderr);
  const restarted = JSON.parse(await readFile(f.pidPath, 'utf8'));
  assert.notEqual(restarted.pid, first.pid);
  assert.notEqual(restarted.marker, first.marker);
  assert.match(duplicate.stdout, /正在重启/);
  assert.equal(await readFile(f.entered, 'utf8'), 'fixture-speech-key-reloaded');
  const status = await f.run('status');
  assert.equal(status.code, 0, status.stderr); assert.match(status.stdout, /运行中/);
  assert.match(await readFile(join(f.root, 'runtime/server.log'), 'utf8'), /fixture-ready/);
  await assert.rejects(access(f.injection), { code: 'ENOENT' });
  assert.equal((await f.run('stop')).code, 0);
  assert.equal((await f.run('status')).code, 3);
  assert.equal((await f.run('stop')).code, 0);
});

test('concurrent managers serialize stale lock recovery and retain the running PID record', { timeout: 60000 }, async t => {
  const f = await fixture(t);
  const marker = join(f.root, 'runtime/control.lock');
  await mkdir(marker);
  // This PID is live, with a creation stamp that cannot match its real identity.
  await writeFile(join(marker, 'owner.json'), JSON.stringify({ pid: process.pid, stamp: 'stale' }));
  const results = await Promise.all(Array.from({ length: 4 }, () => f.run('ensure')));
  assert.equal(results.filter(result => result.stdout.includes('电脑端服务启动中')).length, 1);
  for (const result of results) {
    if (result.code !== 0) assert.match(result.stderr, /另一个启动\/停止操作正在执行/);
  }
  const current = JSON.parse(await readFile(f.pidPath, 'utf8'));
  assert.equal((await f.run('ensure')).code, 0);
  assert.equal(JSON.parse(await readFile(f.pidPath, 'utf8')).pid, current.pid);
  await assert.rejects(access(marker), { code: 'ENOENT' });
});

test('a legacy service cannot commit a late run after the manager starts stopping it', { timeout: 60000 }, async t => {
  const f = await fixture(t);
  const { DatabaseSync } = await import('node:sqlite');
  const config = JSON.parse(await readFile(f.config, 'utf8'));
  config.dataDir = f.root;
  config.lateAdmission = join(f.root, 'late-admission');
  await writeFile(f.config, JSON.stringify(config));
  const db = new DatabaseSync(join(f.root, 'xon.sqlite'));
  t.after(() => db.close());
  db.exec('CREATE TABLE runs(status TEXT); PRAGMA user_version=9');
  assert.equal((await f.run('start')).code, 0);
  const stopped = await f.run('stop');
  assert.equal(stopped.code, 0, stopped.stderr);
  assert.equal(await readFile(config.lateAdmission, 'utf8'), '5');
  assert.equal(db.prepare('SELECT count(*) AS count FROM runs').get().count, 0);
  assert.equal(db.prepare('PRAGMA user_version').get().user_version, 9);
});

test('renamed manager reads a running legacy record without mutation and restarts into server filenames', { timeout: 60000 }, async t => {
  const f = await fixture(t);
  const manager = join(f.root, 'scripts/server-process.mjs');
  const legacyPid = join(f.root, 'runtime/host.pid.json');
  await writeFile(manager, (await readFile(manager, 'utf8')).replaceAll('server.pid.json', 'host.pid.json').replaceAll('server.log', 'host.log'));
  assert.equal((await f.run('start')).code, 0);
  const first = JSON.parse(await readFile(legacyPid, 'utf8'));
  await cp(join(repo, 'scripts/server-process.mjs'), manager);
  const status = await f.run('status');
  assert.equal(status.code, 0, status.stderr);
  assert.match(status.stdout, /host\.log/);
  assert.equal(JSON.parse(await readFile(legacyPid, 'utf8')).pid, first.pid);
  await assert.rejects(access(f.pidPath), { code: 'ENOENT' });
  const restart = await f.run('start');
  assert.equal(restart.code, 0, restart.stderr);
  const current = JSON.parse(await readFile(f.pidPath, 'utf8'));
  assert.notEqual(current.pid, first.pid);
  await assert.rejects(access(legacyPid), { code: 'ENOENT' });
  assert.match(await readFile(join(f.root, 'runtime/server.log'), 'utf8'), /fixture-ready/);
  assert.equal((await f.run('stop')).code, 0);
});

test('new layout safely replaces a verified process started from the former apps directory', { timeout: 60000 }, async t => {
  const f = await fixture(t);
  const legacyEntry = join(f.root, 'apps/host/dist/src/main.js');
  await mkdir(dirname(legacyEntry), { recursive: true });
  await cp(join(f.root, 'server/dist/src/main.js'), legacyEntry);
  const manager = join(f.root, 'scripts/server-process.mjs');
  await writeFile(manager, (await readFile(manager, 'utf8')).replace('server/dist/src/main.js', 'apps/host/dist/src/main.js'));
  assert.equal((await f.run('start')).code, 0);
  const first = JSON.parse(await readFile(f.pidPath, 'utf8'));
  assert.equal(first.entry, await realpath(legacyEntry));
  await cp(join(repo, 'scripts/server-process.mjs'), manager);
  await rm(join(f.root, 'apps'), { recursive: true });
  assert.equal((await f.run('status')).code, 0);
  const result = await f.run('start');
  assert.equal(result.code, 0, result.stderr);
  const next = JSON.parse(await readFile(f.pidPath, 'utf8'));
  assert.notEqual(next.pid, first.pid);
  assert.equal(next.entry, await realpath(join(f.root, 'server/dist/src/main.js')));
  assert.match(result.stdout, /正在重启/);
  assert.equal((await f.run('status')).code, 0);
});

test('an invalid replacement environment leaves the running Server untouched', { timeout: 60000 }, async t => {
  const f = await fixture(t);
  assert.equal((await f.run('start')).code, 0);
  const first = JSON.parse(await readFile(f.pidPath, 'utf8'));
  await writeFile(join(f.root, 'speech.env'), 'VOLCENGINE_SPEECH_API_KEY=missing-quotes\n');
  const result = await f.run('start');
  assert.equal(result.code, 1);
  assert.match(result.stderr, /speech.env.*格式无效/);
  assert.equal(JSON.parse(await readFile(f.pidPath, 'utf8')).pid, first.pid);
  assert.equal((await f.run('status')).code, 0);
});

test('MiMo environment is loaded privately and invalid provider refuses restart before stopping the server', { timeout: 60000 }, async t => {
  const f = await fixture(t);
  await writeFile(join(f.root, 'speech.env'), 'XON_SPEECH_PROVIDER="mimo"\nMIMO_API_KEY="fixture-speech-key-mimo"\nMIMO_TTS_VOICE="茉莉"\n');
  const start = await f.run('start'); assert.equal(start.code, 0, start.stderr);
  assert.equal(await readFile(f.entered, 'utf8'), 'fixture-speech-key-mimo');
  assert.equal(start.stdout.includes('fixture-speech-key'), false);
  const first = JSON.parse(await readFile(f.pidPath, 'utf8'));
  await writeFile(join(f.root, 'speech.env'), 'XON_SPEECH_PROVIDER="unknown"\n');
  const failed = await f.run('start'); assert.equal(failed.code, 1);
  assert.match(failed.stderr, /语音服务商无效/);
  assert.equal(JSON.parse(await readFile(f.pidPath, 'utf8')).pid, first.pid);
  assert.equal((await f.run('status')).code, 0);
});

test('a busy port is rejected before the application starts', { timeout: 60000 }, async t => {
  const f = await fixture(t);
  const server = createServer(); server.listen(f.port, '127.0.0.1'); await once(server, 'listening');
  t.after(() => new Promise(resolve => server.close(resolve)));
  const result = await f.run('start');
  assert.equal(result.code, 1); assert.match(result.stderr, /端口.*已被占用/);
  await assert.rejects(access(f.entered), { code: 'ENOENT' });
});

test('a stale PID record cannot signal an unrelated live process', { timeout: 60000 }, async t => {
  const f = await fixture(t);
  await writeFile(f.pidPath, JSON.stringify({ pid: process.pid, stamp: 'stale', entry: process.execPath, marker: '--xon-managed=old' }));
  assert.equal((await f.run('status')).code, 3);
  assert.equal((await f.run('stop')).code, 0);
  assert.doesNotThrow(() => process.kill(process.pid, 0));
  await assert.rejects(access(f.pidPath), { code: 'ENOENT' });
});

test('foreground mode forwards Ctrl+C and removes its PID record', { timeout: 60000 }, async t => {
  const f = await fixture(t);
  const child = f.launch('start', ['--foreground']);
  const closed = once(child, 'close');
  t.after(() => { if (child.exitCode === null) child.kill('SIGTERM'); });
  let stdout = '', stderr = '';
  child.stdout.on('data', chunk => { stdout += chunk; });
  child.stderr.on('data', chunk => { stderr += chunk; });
  const deadline = Date.now() + 15000;
  while (!stdout.includes('电脑端服务已启动')) {
    if (Date.now() > deadline || child.exitCode !== null) throw new Error(`Foreground did not start: ${stderr}`);
    await new Promise(resolve => setTimeout(resolve, 100));
  }
  assert.equal((await f.run('status')).code, 0);
  child.kill('SIGINT');
  const [code] = await closed;
  assert.equal(code, 0, stderr);
  await assert.rejects(access(f.pidPath), { code: 'ENOENT' });
});

test('ensure is idempotent and a read-only activity guard refuses restart/stop without killing the Server', { timeout: 60000 }, async t => {
  const f = await fixture(t);
  const { DatabaseSync } = await import('node:sqlite');
  const config = JSON.parse(await readFile(f.config, 'utf8')); config.dataDir = f.root;
  await writeFile(f.config, JSON.stringify(config));
  const db = new DatabaseSync(join(f.root, 'xon.sqlite'));
  db.exec("CREATE TABLE runs(status TEXT); INSERT INTO runs VALUES('completed'); PRAGMA user_version=9");
  try {
    assert.equal((await f.run('ensure')).code, 0);
    const first = JSON.parse(await readFile(f.pidPath, 'utf8'));
    assert.equal(JSON.parse((await f.run('inspect')).stdout).running, true);
    assert.equal((await f.run('ensure')).code, 0);
    assert.equal(JSON.parse(await readFile(f.pidPath, 'utf8')).pid, first.pid);
    db.exec("UPDATE runs SET status='running'");
    for (const action of ['start', 'stop']) {
      const result = await f.run(action); assert.equal(result.code, 1); assert.match(result.stderr, /仍有执行中任务/);
    }
    assert.equal((await f.run('status')).code, 0);
    assert.equal(JSON.parse(await readFile(f.pidPath, 'utf8')).pid, first.pid);
    assert.equal(db.prepare('PRAGMA user_version').get().user_version, 9);
    config.dataDir = join(f.root, 'other-data');
    await writeFile(f.config, JSON.stringify(config));
    assert.equal((await f.run('stop')).code, 1);
  } finally { db.exec("UPDATE runs SET status='completed'"); db.close(); }
});

test('systemd stop and restart verify the running instance and guard its original data directory', {
  skip: process.platform !== 'linux',
  timeout: 60000,
}, async t => {
  const f = await fixture(t);
  const { DatabaseSync } = await import('node:sqlite');
  const config = JSON.parse(await readFile(f.config, 'utf8'));
  config.dataDir = f.root;
  await writeFile(f.config, JSON.stringify(config));
  assert.equal((await f.run('ensure')).code, 0);
  const first = JSON.parse(await readFile(f.pidPath, 'utf8'));
  const db = new DatabaseSync(join(f.root, 'xon.sqlite'));
  db.exec("CREATE TABLE runs(status TEXT); INSERT INTO runs VALUES('running')");
  try {
    const unitDir = join(f.root, 'config/systemd/user');
    const bin = join(f.root, 'bin');
    const calls = join(f.root, 'systemctl-actions');
    await mkdir(unitDir, { recursive: true });
    await mkdir(bin);
    await writeFile(join(unitDir, 'xon-server.service'),
      '# Managed by Xon installer v1\n# Xon config: ' + JSON.stringify(f.config) + '\n');
    await writeFile(join(bin, 'systemctl'), `#!${process.execPath}
const { appendFileSync } = require('node:fs');
const action = process.argv[3];
if (action === 'show') console.log(process.env.FIXTURE_MAIN_PID);
if (['stop', 'restart'].includes(action)) appendFileSync(${JSON.stringify(calls)}, action + '\\n');
`, { mode: 0o700 });
    const env = { PATH: bin + ':' + process.env.PATH, XDG_CONFIG_HOME: join(f.root, 'config'), FIXTURE_MAIN_PID: String(first.pid) };
    config.dataDir = join(f.root, 'other-data');
    await writeFile(f.config, JSON.stringify(config));
    for (const command of ['stop', 'restart']) {
      const result = await f.run('xon', [command], env);
      assert.equal(result.code, 1);
      assert.match(result.stderr, /仍有执行中任务/);
    }
    await assert.rejects(access(calls), { code: 'ENOENT' });
    assert.equal(JSON.parse(await readFile(f.pidPath, 'utf8')).pid, first.pid);
    db.exec("UPDATE runs SET status='completed'");
    const wrong = await f.run('xon', ['stop'], { ...env, FIXTURE_MAIN_PID: '99999999' });
    assert.equal(wrong.code, 1);
    assert.match(wrong.stderr, /无法核对 systemd 服务/);
    await assert.rejects(access(calls), { code: 'ENOENT' });
    assert.equal((await f.run('xon', ['stop'], env)).code, 0);
    assert.equal(await readFile(calls, 'utf8'), 'stop\n');
  } finally {
    db.exec("UPDATE runs SET status='completed'");
    db.close();
  }
});
