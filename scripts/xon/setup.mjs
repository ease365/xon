import { mkdir, writeFile, rename, access } from 'node:fs/promises';
import { join, dirname, isAbsolute } from 'node:path';
import { homedir, networkInterfaces } from 'node:os';
import { spawnSync } from 'node:child_process';
import { isIPv4 } from 'node:net';
import { randomUUID } from 'node:crypto';
import { configFile, optionalJson, encodeEnvironment } from './environment.mjs';
import { terminalUI } from './terminal-ui.mjs';
import { ensureVoiceComponent } from './components.mjs';

const defaultRelayUrl = 'https://relay.xon.ease365.me';
const agents = [
  { id: 'claude', name: 'Claude Code', command: 'claude', option: 'claudeBinary', variable: 'XON_CLAUDE_BIN', fallback: '.local/bin/claude' },
  { id: 'codex', name: 'Codex', command: 'codex', option: 'codexBinary', variable: 'XON_CODEX_BIN', fallback: '.local/bin/codex' },
  { id: 'opencode', name: 'OpenCode', command: 'opencode', option: 'opencodeBinary', variable: 'XON_OPENCODE_BIN', fallback: '.opencode/bin/opencode' },
  { id: 'pi', name: 'Pi', command: 'pi', option: 'piBinary', variable: 'XON_PI_BIN', fallback: '.local/bin/pi' },
  { id: 'trae', name: 'TRAE', command: 'traecli', alternate: 'traex', option: 'traeBinary', variable: 'XON_TRAE_BIN', fallback: '.local/bin/traecli', probe: ['acp', 'serve', '--help'] },
];
export async function discoverAgents(config = {}, env = process.env) {
  const result = [];
  for (const agent of agents) {
    const fixed = env[agent.variable] ?? config[agent.option];
    const paths = (env.PATH ?? '').split(':').filter(Boolean);
    const candidates = fixed !== undefined ? [fixed] : [
      ...paths.map(path => join(path, agent.command)),
      join(homedir(), agent.fallback),
      ...(agent.alternate ? [...paths, join(homedir(), '.local/bin')].map(path => join(path, agent.alternate)) : []),
    ];
    let binary = fixed ?? join(homedir(), agent.fallback), available = false;
    for (const path of [...new Set(candidates)]) {
      if (!isAbsolute(path)) continue;
      try { await access(path); } catch { continue; }
      if (spawnSync(path, agent.probe ?? ['--version'], { env, stdio: 'ignore', timeout: 10000 }).status === 0) { binary = path; available = true; break; }
    }
    result.push({ ...agent, binary, available });
  }
  return result;
}
function run(root, script, args = [], env = process.env, quiet = false) {
  if (spawnSync(process.execPath, [join(root, script), ...args], { env, stdio: quiet ? 'ignore' : 'inherit' }).status !== 0) throw new Error('当前步骤未完成；已保存的数据会保留，可修正后重新运行 xon setup。');
}
async function writePrivate(path, text) {
  await mkdir(dirname(path), { recursive: true, mode: 0o700 });
  const temporary = `${path}.${randomUUID()}.tmp`;
  await writeFile(temporary, text, { mode: 0o600, flag: 'wx' }); await rename(temporary, path);
}
async function exists(path) { try { await access(path); return true; } catch (error) { if (error.code !== 'ENOENT') throw error; return false; } }
export async function setup(root, args) {
  const options = {};
  for (let i = 0; i < args.length; i++) {
    if (args[i] === '--no-voice') options.voice = false;
    else if (['--host', '--port'].includes(args[i]) && args[i + 1]) options[args[i].slice(2)] = args[++i];
    else throw new Error('用法：xon setup [--host IPv4 --port PORT --no-voice]');
  }
  const interactive = Boolean(process.stdin.isTTY && process.stdout.isTTY);
  const ui = terminalUI();
  const settingsPath = configFile();
  const directory = dirname(settingsPath);
  const existing = await optionalJson(settingsPath);
  ui.banner('配置向导', '连接你的开发主机 · 随时可按 Esc / Ctrl+C 退出');
  if (existing) ui.status('发现已有配置，证书、配对、项目和登录状态会保留。');
  ui.step('1/3', '检测 Agent CLI', '沿用主机上的安装与登录；在手机中选择 Agent 和项目。');
  const found = await discoverAgents(existing ?? {});
  for (const agent of found) ui.status(`${agent.name}：${agent.available ? '已找到' : '未找到，可稍后安装'}`, agent.available);
  if (!found.some(agent => agent.available)) throw new Error('未找到可用 Agent CLI。请先安装并登录 Claude Code、Codex、OpenCode、Pi 或 TRAE，再运行 xon setup。');
  let voiceLabel = '稍后配置', transport = existing?.relay ? 'relay' : 'lan';
  try {
    ui.step('2/3', '可选语音', '普通听写和播报使用云服务；连续语音另需本地运行库，暂限局域网。');
    const speechExists = await exists(join(directory, 'speech.env'));
    if (speechExists) voiceLabel = '保留已有语音配置';
    let voice = 'none';
    if (options.voice !== false && interactive) voice = await ui.select('选择语音能力', [
      { value: 'none', label: speechExists ? '保留已有语音配置' : '稍后配置（推荐先完成手机连接）' },
      { value: 'basic', label: '普通听写与手动播报' },
      { value: 'continuous', label: '连续语音（同时准备本地运行库）' },
    ]);
    if (voice === 'continuous' && spawnSync('ffmpeg', ['-version'], { stdio: 'ignore', timeout: 5000 }).status !== 0) {
      throw new Error('连续语音需要可用的 FFmpeg。请通过系统软件源安装 ffmpeg 后重新运行 xon setup。');
    }
    if (voice !== 'none') {
      if (!speechExists) {
        const provider = await ui.select('语音服务商', [
          { value: 'volcengine', label: '火山云 / 豆包语音' }, { value: 'mimo', label: '小米 MiMo' },
        ]);
        const key = (await ui.secret(provider === 'mimo' ? 'MiMo API Key（输入已遮挡）' : '豆包语音 API Key（输入已遮挡）')).trim();
        if (!key) throw new Error('API Key 不能为空；语音配置未保存。');
        let speech;
        if (provider === 'mimo') speech = { XON_SPEECH_PROVIDER: provider, MIMO_API_KEY: key, MIMO_TTS_VOICE: await ui.ask('MiMo 音色', 'mimo_default') };
        else speech = { XON_SPEECH_PROVIDER: provider, VOLCENGINE_SPEECH_API_KEY: key,
          VOLCENGINE_ASR_RESOURCE_ID: await ui.ask('ASR 资源 ID', 'volc.seedasr.sauc.duration'),
          VOLCENGINE_TTS_RESOURCE_ID: await ui.ask('TTS 资源 ID', 'seed-tts-2.0'),
          VOLCENGINE_TTS_SPEAKER: await ui.ask('音色', 'zh_female_vv_uranus_bigtts') };
        await writePrivate(join(directory, 'speech.env'), encodeEnvironment(speech));
        ui.status('云语音配置已保存，密钥不会显示在摘要中。');
      } else ui.status('复用已有云语音密钥与服务配置。');
      voiceLabel = voice === 'continuous' ? '连续语音 + 普通听写 / 播报' : `普通听写 / 播报${await exists(join(directory, 'livekit.env')) ? '（保留已有连续语音配置）' : ''}`;
      if (voice === 'continuous') {
        ui.line('→ 检查连续语音依赖…');
        await ensureVoiceComponent(root, { announce: ui.line });
        ui.status('连续语音依赖已就绪，确认主机地址后会配置本机 LiveKit。');
      }
    } else if (!speechExists) ui.status('语音已跳过，无需下载连续语音组件。');
    ui.step('3/3', '连接手机', '选择连接方式，再启动服务并扫码配对。');
    let config = existing;
    if (!existing) {
      const addresses = [...new Set(Object.values(networkInterfaces()).flat().filter(item => item && !item.internal && item.family === 'IPv4').map(item => item.address))];
      let host = options.host;
      if (!host && interactive) host = (await ui.ask('开发主机 IPv4 地址', addresses[0] ?? '127.0.0.1')).trim();
      if (!isIPv4(host ?? '') || host === '0.0.0.0') throw new Error('请输入开发主机的具体 IPv4 地址；非交互配置需提供 --host。');
      const port = Number(options.port ?? (interactive ? await ui.ask('服务端口', '8765') : 8765));
      if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error('端口需在 1–65535 之间。');
      if (spawnSync('openssl', ['version'], { stdio: 'ignore' }).status !== 0) throw new Error('缺少 OpenSSL，请先通过系统包管理器安装后重试。');
      ui.line('→ 准备本机证书与服务配置…');
      run(root, 'server/dist/src/main.js', ['init'], { ...process.env, XON_CONFIG: settingsPath, XON_BIND_ADDRESS: host }, true);
      config = await optionalJson(settingsPath); config.port = port;
      for (const agent of found) if (agent.available || agent.id === 'claude') config[agent.option] = agent.binary;
      await writePrivate(settingsPath, JSON.stringify(config, null, 2) + '\n');
      ui.status('服务配置和 TLS 证书已就绪。');
    } else ui.status(`保留主机地址：https://${config.host}:${config.port}`);
    if (interactive) {
      transport = await ui.select('手机如何连接开发主机？', [
        { value: 'lan', label: existing?.relay ? '保留现有连接配置' : '局域网 / VPN 直连' },
        { value: 'relay', label: '跨网络连接（Xon 中继）' },
      ]);
      if (transport === 'relay') {
        const url = (await ui.ask('中继 HTTPS 地址', config.relay?.url ?? defaultRelayUrl)).trim();
        const parsed = URL.canParse(url) ? new URL(url) : null;
        if (parsed?.protocol !== 'https:' || parsed.username || parsed.password || parsed.search || parsed.hash || parsed.pathname !== '/') throw new Error('请填写可信的中继 HTTPS 根地址。');
        run(root, 'server/dist/src/main.js', ['relay', 'enable', parsed.origin], { ...process.env, XON_CONFIG: settingsPath }, true);
        ui.status('中继配置已保存，将在服务下次启动后生效。');
      } else if (config.relay) transport = 'relay';
    }
    const envFile = process.env.XON_ENV_FILE ?? join(directory, 'runtime.env');
    if (!await exists(envFile)) {
      run(root, 'scripts/export-runtime-env.mjs', [envFile], process.env, true);
      ui.status('终端环境已保存，变量内容不会显示。');
    } else ui.status('复用已有终端环境。');
    if (voice === 'continuous') {
      run(root, 'scripts/setup-livekit.mjs', [config.host], { ...process.env, XON_CONFIG: settingsPath });
      ui.status('本机 LiveKit 已就绪。');
    }
    ui.line();
    ui.status('配置完成');
    ui.status(`Agent：${found.filter(a => a.available).map(a => a.name).join('、')}`);
    ui.status(`地址：https://${config.host}:${config.port}`);
    ui.status(`连接：${transport === 'relay' ? 'Xon 中继' : '局域网 / VPN 直连'}`);
    ui.status(`语音：${voiceLabel}`);
    ui.line('项目和模型在手机中管理；已有服务不会被自动重启。');
    if (existing) ui.line('若更改了连接或语音配置，任务结束后运行 xon restart 生效。');
    const pairArgs = transport === 'relay' ? ['--transport', 'relay'] : [];
    if (interactive) {
      const action = await ui.select('手机扫码配对', [
        { value: 'later', label: '稍后启动，保留当前服务状态' },
        { value: 'start', label: '现在启动并显示手机配对码' },
      ]);
      if (action === 'start') {
        run(root, 'scripts/xon.mjs', ['start']);
        ui.line(`在手机 Xon 中打开「连接开发主机」或「添加开发主机」，选择「${transport === 'relay' ? 'Xon 中继' : '局域网'}」并扫描下方二维码。`);
        run(root, 'scripts/xon.mjs', ['pair', ...pairArgs]);
        return;
      }
    }
    ui.line(); ui.line('随时可用：');
    ui.line('  xon setup    重新打开配置向导');
    ui.line('  xon start    启动服务（重复执行不重启）');
    ui.line(`  xon pair${pairArgs.length ? ' ' + pairArgs.join(' ') : ''}    生成手机配对码`);
    ui.line('  xon doctor   检查 Agent 与环境');
    ui.line('  xon status   查看服务状态');
  } finally { if (interactive) ui.close(); }
}
