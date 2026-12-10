import { mkdir, writeFile, rename, access } from 'node:fs/promises';
import { join, dirname, isAbsolute, resolve } from 'node:path';
import { homedir, networkInterfaces } from 'node:os';
import { spawnSync } from 'node:child_process';
import { isIPv4 } from 'node:net';
import { randomUUID } from 'node:crypto';
import { configFile, optionalJson, encodeEnvironment } from './environment.mjs';
import { terminalUI } from './terminal-ui.mjs';
import { ensureVoiceComponent } from './components.mjs';
import { probeServicePort } from './service-instance.mjs';
import { canOfferAutostart } from './autostart.mjs';

const defaultRelayUrl = 'https://relay.xon.ease365.me';
const defaultPort = 8765;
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
function run(root, script, args = [], env = process.env, stdio = 'inherit') {
  if (spawnSync(process.execPath, [join(root, script), ...args], { env, stdio }).status !== 0) throw new Error('当前步骤未完成；已保存的数据会保留，可修正后重新运行 xon setup。');
}
async function writePrivate(path, text) {
  await mkdir(dirname(path), { recursive: true, mode: 0o700 });
  const temporary = `${path}.${randomUUID()}.tmp`;
  await writeFile(temporary, text, { mode: 0o600, flag: 'wx' }); await rename(temporary, path);
}
async function exists(path) { try { await access(path); return true; } catch (error) { if (error.code !== 'ENOENT') throw error; return false; } }

function validPort(port) { return Number.isInteger(port) && port >= 1 && port <= 65535; }

async function chooseSetupPort(ui, host, transport) {
  let port = defaultPort;
  while (true) {
    try { return await probeServicePort(host, port); }
    catch (error) { if (error.code !== 'EADDRINUSE') throw error; }
    const availablePort = await probeServicePort(host, 0);
    if (transport === 'relay') return availablePort;
    ui.status(`服务端口 ${port} 已被占用，可以改用其他端口。`, false);
    do {
      port = Number((await ui.ask('服务端口', String(availablePort))).trim());
      if (!validPort(port)) ui.status('端口需在 1–65535 之间。', false);
    } while (!validPort(port));
  }
}

async function configureVoice(root, ui, directory, promptForVoice) {
  const speechPath = join(directory, 'speech.env');
  const speechExists = await exists(speechPath);
  const mode = promptForVoice ? await ui.select('选择语音能力', [
    { value: 'none', label: speechExists ? '保留已有语音配置' : '暂不配置（后续可执行xon setup重新配置）' },
    { value: 'basic', label: '听写&播报（语音转文字+文字转语音，需要配置火山/小米 TTS&ASR apikey）' },
    { value: 'continuous', label: '听写&播报&实时通话（完整语音能力，需要配置火山/小米 TTS&ASR apikey）' },
  ]) : 'none';

  if (mode === 'none') {
    if (!speechExists) ui.status('语音已跳过，无需下载连续语音组件。');
    return { label: speechExists ? '保留已有语音配置' : '稍后配置', continuous: false };
  }

  const continuous = mode === 'continuous';
  if (continuous && spawnSync('ffmpeg', ['-version'], { stdio: 'ignore', timeout: 5000 }).status !== 0) {
    throw new Error('连续语音需要可用的 FFmpeg。请通过系统软件源安装 ffmpeg 后重新运行 xon setup。');
  }

  if (speechExists) {
    ui.status('复用已有云语音密钥与服务配置。');
  } else {
    const provider = await ui.select('语音服务商', [
      { value: 'volcengine', label: '火山云 / 豆包语音' },
      { value: 'mimo', label: '小米 MiMo' },
    ]);
    const key = (await ui.secret(provider === 'mimo' ? 'MiMo API Key（输入已遮挡）' : '豆包语音 API Key（输入已遮挡）')).trim();
    if (!key) throw new Error('API Key 不能为空；语音配置未保存。');
    const speech = provider === 'mimo' ? {
      XON_SPEECH_PROVIDER: provider,
      MIMO_API_KEY: key,
      MIMO_TTS_VOICE: await ui.ask('MiMo 音色', 'mimo_default'),
    } : {
      XON_SPEECH_PROVIDER: provider,
      VOLCENGINE_SPEECH_API_KEY: key,
      VOLCENGINE_ASR_RESOURCE_ID: await ui.ask('ASR 资源 ID', 'volc.seedasr.sauc.duration'),
      VOLCENGINE_TTS_RESOURCE_ID: await ui.ask('TTS 资源 ID', 'seed-tts-2.0'),
      VOLCENGINE_TTS_SPEAKER: await ui.ask('音色', 'zh_female_vv_uranus_bigtts'),
    };
    await writePrivate(speechPath, encodeEnvironment(speech));
    ui.status('云语音配置已保存，密钥不会显示在摘要中。');
  }

  if (continuous) {
    ui.line('→ 检查连续语音依赖…');
    await ensureVoiceComponent(root, { announce: ui.line });
    ui.status('连续语音依赖已就绪，连接设置完成后会配置本机 LiveKit。');
    return { label: '连续语音 + 普通听写 / 播报', continuous };
  }
  const hasLiveKit = await exists(join(directory, 'livekit.env'));
  return { label: hasLiveKit ? '普通听写 / 播报（保留已有连续语音配置）' : '普通听写 / 播报', continuous };
}

async function initializeService({ root, ui, settingsPath, interactive, options, transport, found }) {
  let host = options.host;
  if (!host && interactive) {
    const addresses = new Map();
    for (const [name, interfaces] of Object.entries(networkInterfaces())) {
      for (const item of interfaces ?? []) {
        if (item?.family === 'IPv4' && !item.internal && !addresses.has(item.address)) {
          addresses.set(item.address, name);
        }
      }
    }
    if (transport === 'lan' && addresses.size === 0) {
      throw new Error('未检测到用于直连的 IPv4 地址。请连接局域网或 VPN，或重新配置并选择 Xon 中继。');
    }
    host = addresses.keys().next().value ?? '127.0.0.1';
    if (transport === 'lan' && addresses.size > 1) {
      host = await ui.select('开发主机有多个 IPv4 地址，请选择手机可访问的地址',
        [...addresses].map(([address, name]) => ({ value: address, label: `${address}（${name}）` })));
    }
  }
  if (!isIPv4(host ?? '') || host === '0.0.0.0') {
    throw new Error('请输入开发主机的具体 IPv4 地址；非交互配置需提供 --host。');
  }

  const port = interactive && options.port === undefined
    ? await chooseSetupPort(ui, host, transport)
    : Number(options.port ?? defaultPort);
  if (!validPort(port)) throw new Error('端口需在 1–65535 之间。');
  if (spawnSync('openssl', ['version'], { stdio: 'ignore' }).status !== 0) {
    throw new Error('缺少 OpenSSL，请先通过系统包管理器安装后重试。');
  }

  ui.line('→ 准备本机证书与服务配置…');
  run(root, 'server/dist/src/main.js', ['init'], { ...process.env, XON_CONFIG: settingsPath, XON_BIND_ADDRESS: host }, 'ignore');
  const { withConfigTransaction } = await import('../../server/dist/src/config.js');
  const config = await withConfigTransaction(settingsPath, async (current, save) => {
    current.port = port;
    for (const agent of found) {
      if (agent.available || agent.id === 'claude') current[agent.option] = agent.binary;
    }
    await save();
    return current;
  });
  ui.status('服务配置和 TLS 证书已就绪。');
  return config;
}

async function configureConnection({ root, ui, settingsPath, interactive, options, existing, found }) {
  const relayConfigured = Boolean(existing?.relay?.url);
  const defaultTransport = relayConfigured ? 'relay' : 'lan';
  const transport = interactive
    ? await ui.select('手机如何连接开发主机？', [
      { value: 'lan', label: '局域网 / VPN 直连并配对' },
      { value: 'relay', label: '跨网络连接（Xon 中继）并配对' },
      { value: 'later', label: '暂不配置' },
    ], defaultTransport === 'relay' ? 1 : 0)
    : defaultTransport;

  if (transport === 'later') return;
  const config = existing ?? await initializeService({ root, ui, settingsPath, interactive, options, transport, found });
  if (transport === 'relay' && !relayConfigured) {
    run(root, 'server/dist/src/main.js', ['relay', 'enable', defaultRelayUrl], { ...process.env, XON_CONFIG: settingsPath }, 'ignore');
    ui.status('中继配置已保存，将在服务下次启动后生效。');
  }
  return { config, transport };
}

async function chooseAutostart(ui) {
  if (!await canOfferAutostart().catch(() => false)) return false;
  ui.line('选择开启后，将在主机配置就绪时启用自启动。');
  const action = await ui.select('开机自动启动 Xon？', [
    { value: 'later', label: '暂不开启' },
    { value: 'enable', label: '开启开机自启动' },
  ]);
  return action === 'enable';
}

function enableAutostart(root, ui, hasHostConfiguration) {
  if (!hasHostConfiguration) {
    ui.status('开机自启动尚未开启，请先完成主机配置。', false);
    return;
  }
  try { run(root, 'scripts/xon.mjs', ['autostart', 'enable']); }
  catch { ui.status('开机自启动设置未完成，可稍后运行 xon autostart enable。', false); }
}

function finishConnection(root, ui, interactive, transport) {
  const relay = transport === 'relay';
  const pairArgs = relay ? ['--transport', 'relay'] : [];
  if (interactive) {
    if (relay) {
      ui.line('→ 启动电脑端服务…');
      run(root, 'scripts/xon.mjs', ['start'], process.env, ['inherit', 'ignore', 'inherit']);
      ui.status('电脑端服务已启动。');
    } else {
      run(root, 'scripts/xon.mjs', ['start']);
    }
    ui.line('在手机 Xon 中打开「连接开发主机」或「添加开发主机」，点击「扫描配对二维码」并扫描下方二维码。');
    run(root, 'scripts/xon.mjs', ['pair', ...pairArgs]);
    return;
  }
  ui.line();
  ui.line('随时可用：');
  ui.line('  xon start    启动服务（重复执行不重启）');
  ui.line(`  xon pair${pairArgs.length ? ' ' + pairArgs.join(' ') : ''}    生成手机配对码`);
  ui.line('  xon doctor   检查 Agent 与环境');
  ui.line('  xon status   查看服务状态');
}

async function showConfigurationSummary(ui, settingsPath, envFile, hasHostConfiguration) {
  const directory = dirname(settingsPath);
  const speechPath = join(directory, 'speech.env');
  const speechConfigured = await exists(speechPath);
  const files = [];
  if (hasHostConfiguration) files.push(`  主机配置  ${settingsPath}`);
  if (await exists(envFile)) files.push(`  终端环境  ${resolve(envFile)}`);
  if (speechConfigured) files.push(`  云语音配置  ${speechPath}`);
  for (const file of ['livekit.env', 'livekit.yaml']) {
    const path = join(directory, file);
    if (await exists(path)) files.push(`  LiveKit  ${path}`);
  }

  if (files.length) {
    ui.line();
    ui.line('配置存放位置');
    for (const file of files) ui.line(file);
  }

  ui.line();
  ui.line(hasHostConfiguration ? '下次修改配置' : '稍后配置');
  ui.line('  xon setup  配置连接方式和语音');
  if (hasHostConfiguration) {
    ui.line('  xon env    从当前终端更新后台运行环境');
    ui.line('  修改监听地址或端口，编辑主机配置中的 host 或 port。');
  }
  if (speechConfigured) ui.line('  修改已保存的语音服务商、密钥或音色，编辑上面的云语音配置。');
  if (hasHostConfiguration) ui.line('  服务运行中时，请在任务结束后执行 xon restart 应用修改。');
}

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
  ui.step('1/3', '电脑端设置', '检测 Agent CLI，沿用电脑上的安装与登录。在手机中选择 Agent 和项目。');
  const found = await discoverAgents(existing ?? {});
  const available = found.filter(agent => agent.available);
  for (const agent of found) {
    ui.status(`${agent.name}：${agent.available ? '已找到' : '未找到，可稍后安装'}`, agent.available);
  }
  if (available.length === 0) {
    throw new Error('未找到可用 Agent CLI。请先安装并登录 Claude Code、Codex、OpenCode、Pi 或 TRAE，再运行 xon setup。');
  }

  try {
    const enableAtBoot = interactive && await chooseAutostart(ui);

    ui.step('2/3', '语音配置', '普通听写和播报使用云服务；连续语音另需本地运行库，暂限局域网。');
    const voice = await configureVoice(root, ui, directory, interactive && options.voice !== false);

    ui.step('3/3', '连接手机', interactive
      ? '选择直连或中继后会启动服务并显示配对码。已有服务继续运行。'
      : '保存连接配置后，可按提示手动启动并配对。');
    const connection = await configureConnection({ root, ui, settingsPath, interactive, options, existing, found });
    const config = connection?.config ?? existing;
    const envFile = process.env.XON_ENV_FILE ?? join(directory, 'runtime.env');
    if (connection) {
      if (!await exists(envFile)) {
        run(root, 'scripts/export-runtime-env.mjs', [envFile], process.env, 'ignore');
        ui.status('终端环境已保存，变量内容不会显示。');
      } else {
        ui.status('复用已有终端环境。');
      }
    }
    if (voice.continuous && config) {
      run(root, 'scripts/setup-livekit.mjs', [config.host], { ...process.env, XON_CONFIG: settingsPath });
      ui.status('本机 LiveKit 已就绪。');
    }

    ui.line();
    ui.status(connection ? '配置完成' : '本次设置结束');
    ui.status(`Agent：${available.map(agent => agent.name).join('、')}`);
    const transport = connection?.transport;
    ui.status(`连接：${transport === 'relay' ? 'Xon 中继' : transport === 'lan' ? '局域网 / VPN 直连' : '暂不配置'}`);
    if (transport === 'lan') ui.status(`配对地址：https://${config.host}:${config.port}`);
    ui.status(`语音：${voice.continuous && !config ? '普通听写 / 播报（连续语音待配置主机）' : voice.label}`);
    if (enableAtBoot) enableAutostart(root, ui, Boolean(config));
    if (transport) finishConnection(root, ui, interactive, transport);
    await showConfigurationSummary(ui, settingsPath, envFile, Boolean(config));
  } finally {
    if (interactive) ui.close();
  }
}
