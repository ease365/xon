// Shared implementation for scripts/{start,stop,status}.sh. Node built-ins only.
import { spawn, spawnSync } from 'node:child_process';
import { mkdir, readFile, writeFile, rename, rm, stat, realpath, open } from 'node:fs/promises';
import { createHash, randomUUID, X509Certificate } from 'node:crypto';
import { dirname, join, resolve } from 'node:path';
import { homedir } from 'node:os';
import { fileURLToPath } from 'node:url';
import { createServer } from 'node:net';
import { get } from 'node:https';
import { parseEnvironment as environment } from './xon/environment.mjs';
import { requireIdle } from './xon/service-state.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
const action = process.argv[2];
const args = process.argv.slice(3);
const foreground = args.includes('--foreground');
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
let logPath;

async function json(path) {
  try { return JSON.parse(await readFile(path, 'utf8')); }
  catch (error) { if (error.code === 'ENOENT') return null; throw error; }
}
async function identity(pid) {
  if (!Number.isSafeInteger(pid) || pid <= 1) return null;
  try {
    if (process.platform === 'linux') {
      const value = await readFile(`/proc/${pid}/stat`, 'utf8');
      const fields = value.slice(value.lastIndexOf(')') + 2).trim().split(/\s+/);
      if (fields[0] === 'Z') return null;
      return { stamp: fields[19], argv: (await readFile(`/proc/${pid}/cmdline`, 'utf8')).split('\0').filter(Boolean) };
    }
    const stamp = spawnSync('ps', ['-p', String(pid), '-o', 'lstart='], { encoding: 'utf8' });
    const command = spawnSync('ps', ['-p', String(pid), '-o', 'command='], { encoding: 'utf8' });
    if (stamp.status !== 0 || command.status !== 0) return null;
    return { stamp: stamp.stdout.trim(), command: command.stdout.trim() };
  } catch (error) {
    if (['ENOENT', 'ESRCH'].includes(error.code)) return null;
    throw error;
  }
}
async function owned(record) {
  if (!record || typeof record.entry !== 'string' || typeof record.marker !== 'string' || !record.marker.startsWith('--xon-managed=')) return false;
  const live = await identity(record.pid);
  return !!live && live.stamp === record.stamp && (live.argv ? live.argv.includes(record.entry) && live.argv.includes(record.marker) : live.command.includes(record.entry) && live.command.includes(record.marker));
}
async function stopManaged(record, pidPath) {
  // Recheck identity immediately before signalling, including on restart.
  if (!(await owned(record))) { await rm(pidPath, { force: true }); return; }
  try { process.kill(record.pid, 'SIGTERM'); } catch (error) { if (error.code !== 'ESRCH') throw error; }
  for (let count = 0; count < 100; count++) {
    if (!(await owned(record))) { await rm(pidPath, { force: true }); console.log(`电脑端服务已停止，原 PID：${record.pid}`); return; }
    await sleep(200);
  }
  throw new Error(`电脑端服务仍在退出中，未强制终止。请查看日志：${logPath}`);
}
function available(config) {
  return new Promise((resolve, reject) => {
    const server = createServer();
    server.once('error', reject);
    server.listen({ host: config.host, port: config.port, exclusive: true }, () => server.close(error => error ? reject(error) : resolve()));
  });
}
async function healthy(config) {
  const certificate = await readFile(config.tls.cert);
  const fingerprint = new X509Certificate(certificate).fingerprint256;
  const hostname = config.host === '0.0.0.0' ? '127.0.0.1' : config.host === '::' ? '::1' : config.host;
  return new Promise(resolve => {
    const request = get({ hostname, port: config.port, path: '/health', ca: certificate, agent: false, timeout: 700,
      checkServerIdentity: (_hostname, peer) => peer.fingerprint256 === fingerprint ? undefined : new Error('Certificate mismatch'),
    }, response => {
      let body = '';
      response.on('data', chunk => { body += chunk; if (body.length > 4096) request.destroy(); });
      response.on('end', () => { try { resolve(response.statusCode === 200 && JSON.parse(body).status === 'ok'); } catch { resolve(false); } });
      response.on('error', () => resolve(false));
    });
    request.on('timeout', () => request.destroy());
    request.on('error', () => resolve(false));
  });
}

async function main() {
  if (args.includes('--help')) {
    console.log('scripts/start.sh [--foreground]：未运行时启动，已运行时重启电脑端服务；stop.sh：停止脚本启动的电脑端服务；status.sh：查看状态。'); return;
  }
  if (!['start', 'ensure', 'stop', 'status', 'inspect'].includes(action) || args.some(arg => arg !== '--foreground') || (foreground && !['start', 'ensure'].includes(action))) throw new Error('用法：start.sh [--foreground] / stop.sh / status.sh');
  const configFile = resolve(process.env.XON_CONFIG ?? join(process.env.XDG_CONFIG_HOME ?? join(homedir(), '.config'), 'xon/config.json'));
  const configPath = await realpath(configFile).catch(error => {
    if (error.code === 'ENOENT') throw new Error(`未找到配置：${configFile}。请先部署电脑端服务或运行初始化命令。`);
    throw error;
  });
  const config = await json(configPath);
  if (!config || typeof config.host !== 'string' || !Number.isInteger(config.port) || !config.tls?.cert) throw new Error('电脑端服务配置无效。');
  const hash = createHash('sha256').update(configPath).digest('hex').slice(0, 16);
  const runtime = process.env.XON_RUNTIME_DIR ?? join(process.env.XDG_STATE_HOME ?? join(homedir(), '.local/state'), 'xon/manual', hash);
  await mkdir(runtime, { recursive: true, mode: 0o700 });
  const pidPath = join(runtime, 'server.pid.json');
  const legacyPidPath = join(runtime, 'host.pid.json');
  logPath = join(runtime, 'server.log');
  const lockPath = join(runtime, 'control.lock');
  let locked = false;
  if (!['status', 'inspect'].includes(action)) {
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        await mkdir(lockPath, { mode: 0o700 }); locked = true;
        await writeFile(join(lockPath, 'owner.json'), JSON.stringify({ pid: process.pid, ...(await identity(process.pid)) }), { mode: 0o600 });
        break;
      } catch (error) {
        if (error.code !== 'EEXIST') throw error;
        const owner = await json(join(lockPath, 'owner.json'));
        const live = owner ? await identity(owner.pid) : null;
        const fresh = Date.now() - (await stat(lockPath)).mtimeMs < 30000;
        if ((live && live.stamp === owner.stamp) || (!owner && fresh)) throw new Error('另一个启动/停止操作正在执行，请稍后重试。');
        await rm(lockPath, { recursive: true, force: true });
      }
    }
    if (!locked) throw new Error('无法获取电脑端服务管理锁。');
  }
  const unlock = async () => { if (locked) { await rm(lockPath, { recursive: true, force: true }); locked = false; } };
  try {
    // Read the former record without mutating status; restart writes the new name.
    const currentRecord = await json(pidPath);
    const record = currentRecord ?? await json(legacyPidPath);
    const recordPath = currentRecord ? pidPath : legacyPidPath;
    if (action === 'status' && recordPath === legacyPidPath) logPath = join(runtime, 'host.log');
    const running = await owned(record);
    const idle = () => {
      requireIdle(record?.dataDir ? { ...config, dataDir: record.dataDir } : config);
      if (record?.dataDir && record.dataDir !== config.dataDir) requireIdle(config);
    };
    if (action === 'inspect') {
      console.log(JSON.stringify({ running, ...(running ? { pid: record.pid, healthy: await healthy(config) } : {}) })); return;
    }
    if (action === 'ensure' && running) {
      const ready = await healthy(config);
      console.log(`电脑端服务已在运行，PID：${record.pid}；未重启。`);
      if (!ready) throw new Error('服务进程存在但健康检查未通过；请先查看 xon status。');
      return;
    }
    if (action === 'status') {
      if (running) {
        const ready = await healthy(config);
        console.log(`电脑端服务${ready ? '运行中' : '进程存在，但健康检查未通过'}，PID：${record.pid}\n地址：https://${config.host}:${config.port}\n日志：${logPath}`);
        try {
          const voiceEnv = environment(await readFile(join(dirname(configPath), 'livekit.env'), 'utf8'), 'livekit.env');
          const endpoint = new URL(voiceEnv.XON_LIVEKIT_URL);
          if (endpoint.hostname !== '127.0.0.1' || endpoint.protocol !== 'ws:') throw new Error('invalid_livekit_url');
          let available = false;
          try { available = (await fetch(endpoint.origin.replace(/^ws/, 'http'), { signal: AbortSignal.timeout(700) })).ok; } catch {}
          console.log(`LiveKit ${available ? '运行中' : '未就绪'}（电脑端服务管理的本地语音服务）`);
        } catch (error) { if (error.code !== 'ENOENT') throw error; }
        process.exitCode = ready ? 0 : 1;
      } else {
        try { await available(config); console.log('脚本启动的电脑端服务未运行。'); }
        catch (error) {
          if (error.code !== 'EADDRINUSE') throw error;
          console.log(`脚本启动的电脑端服务未运行；${config.host}:${config.port} 已被其他进程占用（可能是 systemd 服务）。\n可检查：systemctl --user status xon-server`);
        }
        process.exitCode = 3;
      }
      return;
    }
    if (action === 'stop') {
      if (!running) { await rm(recordPath, { force: true }); console.log('脚本启动的电脑端服务未运行；未停止其他进程或 systemd 服务。'); return; }
      idle();
      await stopManaged(record, recordPath); return;
    }
    const envPath = process.env.XON_ENV_FILE ?? join(dirname(configPath), 'runtime.env');
    let saved = {};
    try { saved = environment(await readFile(envPath, 'utf8')); }
    catch (error) { if (error.code !== 'ENOENT') throw error; }
    const speechPath = process.env.XON_SPEECH_ENV_FILE ?? join(dirname(configPath), 'speech.env');
    let speech = {};
    try { speech = environment(await readFile(speechPath, 'utf8'), 'speech.env'); }
    catch (error) { if (error.code !== 'ENOENT') throw error; }
    const speechNames = new Set(['VOLCENGINE_SPEECH_API_KEY', 'VOLCENGINE_ASR_RESOURCE_ID', 'VOLCENGINE_TTS_RESOURCE_ID', 'VOLCENGINE_TTS_SPEAKER']);
    if (Object.keys(speech).some(name => !speechNames.has(name))) throw new Error('speech.env 只接受火山语音配置项。');
    let livekit = {};
    try { livekit = environment(await readFile(join(dirname(configPath), 'livekit.env'), 'utf8'), 'livekit.env'); }
    catch (error) { if (error.code !== 'ENOENT') throw error; }
    const livekitNames = new Set(['XON_LIVEKIT_URL', 'XON_LIVEKIT_API_KEY', 'XON_LIVEKIT_API_SECRET', 'XON_LIVEKIT_BINARY', 'XON_LIVEKIT_CONFIG']);
    if (Object.keys(livekit).some(name => !livekitNames.has(name))) throw new Error('livekit.env 配置项无效。');
    if (Object.keys(livekit).length) {
      if (Object.keys(livekit).length !== 5) throw new Error('livekit.env 配置不完整。');
      await stat(livekit.XON_LIVEKIT_BINARY); await stat(livekit.XON_LIVEKIT_CONFIG);
    }
    const env = { ...process.env, ...saved, ...speech, ...livekit, XON_CONFIG: configPath };
    if (process.execPath === join(root, 'runtime/bin/node')) env.PATH = `${dirname(process.execPath)}:${env.PATH ?? '/usr/local/bin:/usr/bin:/bin'}`;
    const entry = join(root, 'server/dist/src/main.js');
    try { await stat(entry); }
    catch (error) {
      if (error.code !== 'ENOENT') throw error;
      console.log('未找到编译产物，正在构建电脑端服务…');
      const build = spawnSync('npm', ['run', 'build'], { cwd: root, env, stdio: 'inherit' });
      if (build.status !== 0) throw new Error('构建失败；请先在项目根目录运行 npm ci，再重新启动。');
    }
    // Validate the new environment/build before stopping the old process. Keep
    // the same control lock throughout stop + start to prevent duplicate hosts.
    if (running) {
      idle();
      console.log(`电脑端服务已运行，正在重启，原 PID：${record.pid}`);
      await stopManaged(record, recordPath);
    } else await rm(recordPath, { force: true });
    try { await available(config); }
    catch (error) {
      if (error.code === 'EADDRINUSE') throw new Error(`端口 ${config.host}:${config.port} 已被占用。若要临时启动，请先执行 systemctl --user stop xon-server。`);
      throw error;
    }
    const marker = `--xon-managed=${randomUUID()}`;
    const log = foreground ? null : await open(logPath, 'a', 0o600);
    const child = spawn(process.execPath, [entry, 'serve', marker], { cwd: root, env, detached: true, stdio: foreground ? 'inherit' : ['ignore', log.fd, log.fd] });
    let exited = false, exitCode = 1, spawnError;
    const done = new Promise(resolve => {
      child.once('error', error => { spawnError = error; exited = true; resolve(); });
      child.once('close', code => { exited = true; exitCode = code ?? 1; resolve(); });
    });
    await log?.close();
    const stamp = child.pid ? await identity(child.pid) : null;
    if (!stamp || exited) throw new Error('电脑端服务启动失败，请查看日志。');
    const current = { pid: child.pid, stamp: stamp.stamp, entry, marker, config: configPath, ...(config.dataDir ? { dataDir: config.dataDir } : {}) };
    const temporary = `${pidPath}.${process.pid}.tmp`;
    await writeFile(temporary, JSON.stringify(current), { mode: 0o600, flag: 'wx' });
    await rename(temporary, pidPath);
    const forward = signal => { if (!exited) child.kill(signal); };
    const onInt = () => forward('SIGINT'), onTerm = () => forward('SIGTERM');
    process.once('SIGINT', onInt); process.once('SIGTERM', onTerm);
    let ready = false;
    try {
      console.log(`电脑端服务启动中，PID：${child.pid}${foreground ? '（Ctrl+C 停止）' : `\n日志：${logPath}`}`);
      for (let count = 0; count < 150 && !exited; count++) {
        if (await healthy(config)) { ready = !exited; break; }
        await sleep(200);
      }
      if (!ready) {
        forward('SIGTERM');
        throw new Error(spawnError ? '无法启动 Node 进程。' : `电脑端服务启动失败或健康检查超时。日志：${logPath}`);
      }
      console.log(`电脑端服务已启动：https://${config.host}:${config.port}`);
      await unlock();
      if (foreground) { await done; process.exitCode = exitCode; }
      else child.unref();
    } finally {
      if (!ready && !exited) {
        forward('SIGTERM');
        await Promise.race([done, sleep(5000)]);
        if (!exited) { child.kill('SIGKILL'); await done; }
      }
      process.off('SIGINT', onInt); process.off('SIGTERM', onTerm);
      if (exited) {
        const latest = await json(pidPath);
        if (latest?.marker === marker) await rm(pidPath, { force: true });
      }
    }
  } finally { await unlock(); }
}

try { await main(); }
catch (error) { console.error(error.message); process.exitCode = 1; }
