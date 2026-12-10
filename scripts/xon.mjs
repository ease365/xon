import { spawnSync, spawn } from 'node:child_process';
import { readFile, access } from 'node:fs/promises';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { configFile, optionalJson, runtimeEnvironment, withBundledNodePath } from './xon/environment.mjs';
import { compatibleNode } from './xon/runtime.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
export function execute(binary, args, options = {}) {
  return new Promise((resolve, reject) => {
    const child = spawn(binary, args, { stdio: 'inherit', ...options });
    const forward = signal => child.kill(signal), onInt = () => forward('SIGINT'), onTerm = () => forward('SIGTERM');
    process.once('SIGINT', onInt); process.once('SIGTERM', onTerm);
    child.once('error', () => reject(new Error('命令无法运行，请检查安装及环境。')));
    child.once('close', code => { process.off('SIGINT', onInt); process.off('SIGTERM', onTerm); resolve(code ?? 1); });
  });
}
async function main() {
  const [command = 'help', ...args] = process.argv.slice(2);
  const release = await optionalJson(join(root, 'release.json'));
  if (release) {
    process.env.PATH = `${dirname(process.execPath)}:${process.env.PATH ?? '/usr/local/bin:/usr/bin:/bin'}`;
    const installation = await optionalJson(join(root, '../../installation.json'));
    if (installation?.format === 1) {
      process.env.XON_INSTALL_DIR ??= installation.root;
      process.env.XON_BIN_DIR ??= installation.bin;
    }
  }
  if (['--version', 'version'].includes(command)) { console.log(`Xon ${release?.version ?? 'development'}`); return; }
  if (['help', '--help', '-h'].includes(command)) {
    console.log('xon setup [--host IP --port PORT --no-voice]\nxon start | status | stop | restart\nxon pair [https://LAN_IP:PORT] [--transport lan|relay]\nxon relay enable HTTPS_ORIGIN | disable | status\nxon doctor | env\nxon upgrade [VERSION]\nxon autostart enable | disable | status\n\nstart 重复执行不会重启；升级默认稍后重启，自启动需显式启用。'); return;
  }
  if (command === '_check-release') {
    if (!compatibleNode(process.versions.node)) throw new Error('需要 Node.js 22.16+。');
    if (release?.format === 1 && process.versions.node !== release.nodeVersion) throw new Error('运行时版本不匹配。');
    await import('node:sqlite');
    const dependencies = ['fastify'];
    if (release?.format !== 3 || args.includes('--required')) dependencies.push('@anthropic-ai/claude-agent-sdk');
    if (!release || release.format === 1 || args.includes('--voice')) dependencies.push('@livekit/rtc-node', '@livekit/agents-plugin-silero', 'onnxruntime-node');
    if (release?.format >= 3 && args.includes('--voice')) dependencies.push('@livekit/agents');
    for (const dependency of dependencies) await import(dependency);
    await import('../server/dist/src/config.js');
    if (release?.format >= 3) {
      await import('../server/dist/src/api/server.js');
      await import('../server/dist/src/adapters/registry.js');
    }
    const { schemaVersion } = await import('../server/dist/src/storage/migrations.js');
    if (release && release.databaseSchema !== schemaVersion) throw new Error('数据库版本声明不匹配。');
    console.log('发布包运行时检查通过。'); return;
  }
  if (command === 'setup') { const { setup } = await import('./xon/setup.mjs'); await setup(root, args); return; }
  if (command === 'autostart') { const { autostart } = await import('./xon/autostart.mjs'); await autostart(root, args); return; }
  if (command === 'upgrade') {
    if (args.length > 1) throw new Error('用法：xon upgrade [VERSION]');
    if (!release?.repository) throw new Error('当前为源码运行；请先使用发布安装器安装。');
    process.exitCode = await execute('sh', [join(root, 'install.sh')], { env: { ...process.env, XON_REPO: release.repository, XON_VERSION: args[0] ?? 'latest' } }); return;
  }
  if (command === 'env') {
    if (args.length) throw new Error('用法：xon env');
    process.exitCode = await execute(process.execPath, [join(root, 'scripts/export-runtime-env.mjs'), process.env.XON_ENV_FILE ?? join(dirname(configFile()), 'runtime.env')]); return;
  }
  const config = await optionalJson(configFile());
  if (!config) throw new Error('尚未配置电脑端服务，请先运行 xon setup。');
  if (command === 'relay') {
    process.exitCode = await execute(process.execPath, [join(root, 'server/dist/src/main.js'), 'relay', ...args], { env: { ...process.env, XON_CONFIG: configFile() } }); return;
  }
  if (command === 'doctor') {
    const { discoverAgents } = await import('../server/dist/src/adapters/discovery.mjs');
    const env = withBundledNodePath(root, { ...process.env, ...await runtimeEnvironment() });
    const agents = discoverAgents(config, env);
    for (const agent of agents) {
      let status = agent.id === 'claude' ? '可运行，已登录' : '可运行，登录状态需在 CLI 中确认';
      if (!agent.found) status = '未找到';
      else if (!agent.runnable) status = agent.id === 'trae' ? '已找到，但 ACP 命令不可用' : '已找到，但 CLI 无法运行';
      else if (!agent.supported) status = 'CLI 版本不受支持，需要 2.1.295 或更新版本';
      else if (agent.authenticated === false) status = 'CLI 可运行，未确认 Claude Code 登录';
      console.log(`${agent.name}：${status}`);
    }
    console.log(`配置：${configFile()}\n地址：https://${config.host}:${config.port}`);
    if (!agents.some(a => a.available)) process.exitCode = 1;
    return;
  }
  if (command === 'pair') {
    const index = args.indexOf('--transport');
    const transport = index < 0 ? 'lan' : args.splice(index, 2)[1];
    if (!['lan', 'relay'].includes(transport) || args.length > 1 || args[0]?.startsWith('--')) throw new Error('用法：xon pair [https://LAN_IP:PORT] [--transport lan|relay]');
    const { requireDatabaseVersion } = await import('./xon/service-state.mjs');
    const { schemaVersion } = await import('../server/dist/src/storage/migrations.js');
    await requireDatabaseVersion(config, schemaVersion);
    if (config.host === '0.0.0.0' || config.host === '::') {
      if (!args[0]) throw new Error('请指定手机可访问的地址：xon pair https://LAN_IP:PORT');
    }
    const sqliteWarningFilter = new URL('./xon/quiet-sqlite.mjs', import.meta.url).href;
    process.exitCode = await execute(process.execPath, ['--import', sqliteWarningFilter, join(root, 'server/dist/src/main.js'), 'pair', args[0] ?? `https://${config.host}:${config.port}`, '--transport', transport], { env: { ...process.env, ...await runtimeEnvironment(), XON_CONFIG: configFile() } }); return;
  }
  if (!['start', 'restart', 'stop', 'status', '_supervise'].includes(command) || args.length) throw new Error('未知命令或参数；请运行 xon --help。');
  const action = { start: 'ensure', restart: 'start', stop: 'stop', status: 'status', _supervise: 'ensure' }[command];
  const options = command === '_supervise' ? ['--foreground', '--supervised'] : ['--systemd'];
  process.exitCode = await execute(process.execPath, [join(root, 'scripts/server-process.mjs'), action, ...options], {
    env: { ...process.env, XON_CONFIG: configFile() },
  });
}
try { await main(); }
catch (error) { console.error(error.message); process.exitCode = 1; }
