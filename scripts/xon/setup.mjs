import { mkdir, readFile, writeFile, rename, access } from 'node:fs/promises';
import { join, dirname, resolve, isAbsolute } from 'node:path';
import { homedir, networkInterfaces } from 'node:os';
import { spawnSync } from 'node:child_process';
import { isIPv4 } from 'node:net';
import { createInterface } from 'node:readline/promises';
import { Writable } from 'node:stream';
import { randomUUID } from 'node:crypto';
import { configFile, optionalJson, encodeEnvironment } from './environment.mjs';

const agents = [
  { id: 'claude', name: 'Claude Code', command: 'claude', option: 'claudeBinary', variable: 'XON_CLAUDE_BIN', fallback: '.local/bin/claude' },
  { id: 'codex', name: 'Codex', command: 'codex', option: 'codexBinary', variable: 'XON_CODEX_BIN', fallback: '.local/bin/codex' },
  { id: 'opencode', name: 'OpenCode', command: 'opencode', option: 'opencodeBinary', variable: 'XON_OPENCODE_BIN', fallback: '.opencode/bin/opencode' },
  { id: 'pi', name: 'Pi', command: 'pi', option: 'piBinary', variable: 'XON_PI_BIN', fallback: '.local/bin/pi' },
];
export async function discoverAgents(config = {}, env = process.env) {
  const result = [];
  for (const agent of agents) {
    const fixed = env[agent.variable] ?? config[agent.option];
    const candidates = fixed ? [fixed] : [...(env.PATH ?? '').split(':').filter(Boolean).map(path => join(path, agent.command)), join(homedir(), agent.fallback)];
    let binary = fixed ?? join(homedir(), agent.fallback), available = false;
    for (const path of [...new Set(candidates)]) {
      if (!isAbsolute(path)) continue;
      try { await access(path); } catch { continue; }
      if (spawnSync(path, ['--version'], { env, stdio: 'ignore', timeout: 10000 }).status === 0) { binary = path; available = true; break; }
    }
    result.push({ ...agent, binary, available });
  }
  return result;
}
function run(root, script, args = [], env = process.env) {
  if (spawnSync(process.execPath, [join(root, script), ...args], { env, stdio: 'inherit' }).status !== 0) throw new Error('配置步骤失败；已保留现有数据，可修正后重试。');
}
function terminal() {
  let muted = false;
  const output = new Writable({ write(chunk, encoding, done) { if (!muted) process.stdout.write(chunk, encoding); done(); } });
  output.isTTY = process.stdout.isTTY; output.columns = process.stdout.columns;
  const rl = createInterface({ input: process.stdin, output, terminal: true });
  return {
    ask: question => rl.question(question),
    async secret(question) { process.stdout.write(question); muted = true; try { return await rl.question(''); } finally { muted = false; process.stdout.write('\n'); } },
    close() { muted = false; rl.close(); },
  };
}
async function writePrivate(path, text) {
  await mkdir(dirname(path), { recursive: true, mode: 0o700 });
  const temporary = `${path}.${randomUUID()}.tmp`;
  await writeFile(temporary, text, { mode: 0o600, flag: 'wx' }); await rename(temporary, path);
}
export async function setup(root, args) {
  const options = {};
  for (let i = 0; i < args.length; i++) {
    if (args[i] === '--no-voice') options.voice = false;
    else if (['--host', '--port'].includes(args[i]) && args[i + 1]) options[args[i].slice(2)] = args[++i];
    else throw new Error('用法：xon setup [--host IPv4 --port PORT --no-voice]');
  }
  const interactive = process.stdin.isTTY && process.stdout.isTTY;
  const existing = await optionalJson(configFile());
  const found = await discoverAgents(existing ?? {});
  for (const agent of found) console.log(`${agent.name}：${agent.available ? '已找到' : '未找到或不能运行'}`);
  if (!found.some(agent => agent.available)) throw new Error('请先安装并登录至少一种 Agent CLI，再运行 xon setup。');
  let prompts;
  try {
    if (interactive) prompts = terminal();
    let config = existing;
    if (!existing) {
      const addresses = Object.values(networkInterfaces()).flat().filter(item => item && !item.internal && item.family === 'IPv4').map(item => item.address);
      let host = options.host;
      if (!host && prompts) host = (await prompts.ask(`手机可访问的电脑 IPv4 地址 [${addresses[0] ?? '127.0.0.1'}]：`)).trim() || addresses[0] || '127.0.0.1';
      if (!isIPv4(host ?? '') || host === '0.0.0.0') throw new Error('请输入电脑的具体 IPv4 地址；非交互配置需提供 --host。');
      const port = Number(options.port ?? (prompts ? (await prompts.ask('服务端口 [8765]：')).trim() || 8765 : 8765));
      if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error('端口需在 1–65535 之间。');
      if (spawnSync('openssl', ['version'], { stdio: 'ignore' }).status !== 0) throw new Error('缺少 openssl，请先通过系统包管理器安装。');
      run(root, 'server/dist/src/main.js', ['init'], { ...process.env, XON_CONFIG: configFile(), XON_BIND_ADDRESS: host });
      config = await optionalJson(configFile()); config.port = port;
      for (const agent of found) if (agent.available || agent.id === 'claude') config[agent.option] = agent.binary;
      await writePrivate(configFile(), JSON.stringify(config, null, 2) + '\n');
    } else console.log('已有配置、证书和项目已保留。');
    const directory = dirname(configFile());
    const envFile = process.env.XON_ENV_FILE ?? join(directory, 'runtime.env');
    let hasEnvironment = true; try { await access(envFile); } catch (e) { if (e.code !== 'ENOENT') throw e; hasEnvironment = false; }
    if (!hasEnvironment) run(root, 'scripts/export-runtime-env.mjs', [envFile]);
    let speechExists = true; try { await access(join(directory, 'speech.env')); } catch (e) { if (e.code !== 'ENOENT') throw e; speechExists = false; }
    const voice = options.voice !== false && prompts && /^(y|yes)$/i.test((await prompts.ask('配置连续语音（云语音及本地 LiveKit）？[y/N]：')).trim());
    if (voice) {
      if (!isIPv4(config.host) || config.host === '0.0.0.0') throw new Error('语音配置需要具体电脑 IPv4 地址。');
      if (!speechExists) {
        const provider = (await prompts.ask('语音服务商 [volcengine/mimo，默认 volcengine]：')).trim() || 'volcengine';
        if (!['volcengine', 'mimo'].includes(provider)) throw new Error('语音服务商无效；未写入语音配置。');
        const key = (await prompts.secret(provider === 'mimo' ? 'MiMo API Key（输入隐藏）：' : '豆包语音 API Key（输入隐藏）：')).trim();
        if (!key) throw new Error('语音 Key 不能为空；未写入语音配置。');
        let speech;
        if (provider === 'mimo') {
          const voice = (await prompts.ask('MiMo 音色 [mimo_default]：')).trim() || 'mimo_default';
          speech = { XON_SPEECH_PROVIDER: provider, MIMO_API_KEY: key, MIMO_TTS_VOICE: voice };
        } else {
          const resource = (await prompts.ask('ASR 资源 ID [volc.seedasr.sauc.duration]：')).trim() || 'volc.seedasr.sauc.duration';
          const tts = (await prompts.ask('TTS 资源 ID [seed-tts-2.0]：')).trim() || 'seed-tts-2.0';
          const speaker = (await prompts.ask('音色 [zh_female_vv_uranus_bigtts]：')).trim() || 'zh_female_vv_uranus_bigtts';
          speech = { XON_SPEECH_PROVIDER: provider, VOLCENGINE_SPEECH_API_KEY: key, VOLCENGINE_ASR_RESOURCE_ID: resource, VOLCENGINE_TTS_RESOURCE_ID: tts, VOLCENGINE_TTS_SPEAKER: speaker };
        }
        await writePrivate(join(directory, 'speech.env'), encodeEnvironment(speech));
      }
      run(root, 'scripts/setup-livekit.mjs', [config.host], { ...process.env, XON_CONFIG: configFile() });
    }
    console.log(`配置完成：https://${config.host}:${config.port}\n请确认所用 CLI 已登录，然后运行 xon start 和 xon pair。项目和 Agent 可在手机中选择。`);
  } finally { prompts?.close(); }
}
