import { spawnSync, spawn } from 'node:child_process';
import { readFile, access } from 'node:fs/promises';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { configFile, optionalJson, runtimeEnvironment } from './xon/environment.mjs';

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
    console.log('xon setup [--host IP --port PORT --no-voice]\nxon start | status | stop | restart\nxon pair [https://LAN_IP:PORT]\nxon doctor | env\nxon upgrade [VERSION]\nxon autostart enable | disable | status\n\nstart 重复执行不会重启；安装/升级不启动服务，自启动需显式启用。'); return;
  }
  if (command === '_check-release') {
    if (Number(process.versions.node.split('.')[0]) < 22) throw new Error('需要 Node.js 22.16+。');
    if (release && process.versions.node !== release.nodeVersion) throw new Error('运行时版本不匹配。');
    await import('node:sqlite');
    for (const dependency of ['fastify', '@anthropic-ai/claude-agent-sdk', '@livekit/rtc-node', '@livekit/agents-plugin-silero', 'onnxruntime-node']) await import(dependency);
    await import('../server/dist/src/config.js');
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
  if (command === 'doctor') {
    const { discoverAgents } = await import('./xon/setup.mjs');
    const env = { ...process.env, ...await runtimeEnvironment() };
    const agents = await discoverAgents(config, env);
    for (const agent of agents) console.log(`${agent.name}：${agent.available ? '可运行' : '未找到或不能运行'}`);
    console.log(`配置：${configFile()}\n地址：https://${config.host}:${config.port}`);
    if (!agents.some(a => a.available)) process.exitCode = 1;
    return;
  }
  if (command === 'pair') {
    if (args.length > 1) throw new Error('用法：xon pair [https://LAN_IP:PORT]');
    const { requireDatabaseVersion } = await import('./xon/service-state.mjs');
    const { schemaVersion } = await import('../server/dist/src/storage/migrations.js');
    requireDatabaseVersion(config, schemaVersion);
    if (config.host === '0.0.0.0' || config.host === '::') {
      if (!args[0]) throw new Error('请指定手机可访问的地址：xon pair https://LAN_IP:PORT');
    }
    process.exitCode = await execute(process.execPath, [join(root, 'server/dist/src/main.js'), 'pair', args[0] ?? `https://${config.host}:${config.port}`], { env: { ...process.env, ...await runtimeEnvironment(), XON_CONFIG: configFile() } }); return;
  }
  if (!['start', 'restart', 'stop', 'status', '_supervise'].includes(command) || args.length) throw new Error('未知命令或参数；请运行 xon --help。');
  const { systemdActive, unitOwned } = await import('./xon/autostart.mjs');
  const active = systemdActive();
  if (active && !await unitOwned()) throw new Error('已有其他 xon-server.service 在运行；请使用其原管理方式，未接管。');
  if (active && ['restart', 'stop'].includes(command)) {
    const { requireIdle } = await import('./xon/service-state.mjs'); requireIdle(config);
    process.exitCode = await execute('systemctl', ['--user', command, 'xon-server.service']); return;
  }
  if (command === 'start' && !active && await unitOwned()) {
    const enabled = spawnSync('systemctl', ['--user', 'is-enabled', '--quiet', 'xon-server.service'], { stdio: 'ignore' }).status === 0;
    const state = spawnSync(process.execPath, [join(root, 'scripts/server-process.mjs'), 'inspect'], { encoding: 'utf8', env: { ...process.env, XON_CONFIG: configFile() } });
    if (enabled && state.status === 0 && !JSON.parse(state.stdout).running) {
      const code = await execute('systemctl', ['--user', 'start', 'xon-server.service']);
      if (code !== 0) { process.exitCode = code; return; }
      // The foreground manager performs its own bounded health check.
      for (let n = 0; n < 150; n++) {
        const result = spawnSync(process.execPath, [join(root, 'scripts/server-process.mjs'), 'inspect'], { encoding: 'utf8' });
        try { if (JSON.parse(result.stdout).healthy) { console.log('电脑端服务已启动。'); return; } } catch {}
        await new Promise(r => setTimeout(r, 200));
      }
      throw new Error('服务未在预期时间内就绪；请运行 xon status 查看状态。');
    }
  }
  const action = { start: 'ensure', restart: 'start', stop: 'stop', status: 'status', _supervise: 'ensure' }[command];
  process.exitCode = await execute(process.execPath, [join(root, 'scripts/server-process.mjs'), action, ...(command === '_supervise' ? ['--foreground'] : [])], { env: { ...process.env, XON_CONFIG: configFile() } });
}
try { await main(); }
catch (error) { console.error(error.message); process.exitCode = 1; }
