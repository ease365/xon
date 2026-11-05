import { readFile, writeFile, mkdir, realpath, rename, rm } from 'node:fs/promises';
import { join, dirname } from 'node:path';
import { homedir, userInfo } from 'node:os';
import { spawnSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { configFile, optionalJson } from './environment.mjs';
import { serviceRuntime } from './service-instance.mjs';

const unitName = 'xon-server.service';
const unitFile = () => join(process.env.XDG_CONFIG_HOME ?? join(homedir(), '.config'), 'systemd/user', unitName);
const marker = '# Managed by Xon installer v1';
const configMarker = () => `# Xon config: ${JSON.stringify(configFile())}`;
export function systemdActive() { return spawnSync('systemctl', ['--user', 'is-active', '--quiet', unitName], { stdio: 'ignore' }).status === 0; }
export async function unitOwned() {
  try { const text = await readFile(unitFile(), 'utf8'); return text.startsWith(`${marker}\n${configMarker()}\n`); }
  catch (error) { if (error.code === 'ENOENT') return false; throw error; }
}
export function systemdQuote(value, expand = false) {
  if (/[\r\n\0]/.test(value)) throw new Error('服务路径不能包含换行。');
  return '"' + value.replaceAll('\\', '\\\\').replaceAll('"', '\\"').replaceAll('%', '%%').replaceAll('$', () => expand ? '$$' : '$') + '"';
}
function systemctl(args) {
  if (spawnSync('systemctl', ['--user', ...args], { stdio: 'ignore' }).status !== 0) throw new Error('systemd 用户服务操作失败；请检查当前用户的 systemd 会话。');
}
export async function autostart(_root, args) {
  if (args.length !== 1 || !['enable', 'disable', 'status'].includes(args[0])) throw new Error('用法：xon autostart enable|disable|status');
  const operation = args[0];
  if (process.platform !== 'linux') throw new Error('自启动目前仅支持 Linux systemd 用户服务。');
  if (operation === 'status') {
    const owned = await unitOwned();
    const enabled = owned && spawnSync('systemctl', ['--user', 'is-enabled', '--quiet', unitName], { stdio: 'ignore' }).status === 0;
    console.log(`Xon 自启动${enabled ? '已启用' : '未启用'}。`); return;
  }
  let previous;
  try { previous = await readFile(unitFile(), 'utf8'); } catch (e) { if (e.code !== 'ENOENT') throw e; }
  if (previous && !await unitOwned()) throw new Error('已有其他 xon-server.service，拒绝覆盖或接管。');
  if (operation === 'disable') {
    if (previous) systemctl(['disable', unitName]);
    console.log('Xon 自启动已取消；当前服务继续运行。'); return;
  }
  if (!await optionalJson(configFile())) throw new Error('请先运行 xon setup。');
  const installRoot = process.env.XON_INSTALL_DIR ?? join(homedir(), '.local/share/xon');
  const installation = await optionalJson(join(installRoot, 'installation.json'));
  if (!installation || installation.format !== 1) throw new Error('请先通过发布安装器安装，再启用自启动。');
  systemctl(['show-environment']);
  const runtime = serviceRuntime(await realpath(configFile()));
  const extra = ['XON_ENV_FILE', 'XON_SPEECH_ENV_FILE'].filter(name => process.env[name]).map(name => `Environment=${systemdQuote(`${name}=${process.env[name]}`)}\n`).join('');
  const wasEnabled = spawnSync('systemctl', ['--user', 'is-enabled', '--quiet', unitName], { stdio: 'ignore' }).status === 0;
  const text = `${marker}\n${configMarker()}\n[Unit]\nDescription=Xon local agent server\nAfter=network-online.target\nWants=network-online.target\n\n[Service]\nType=exec\nExecStart=${systemdQuote(join(installation.bin, 'xon'), true)} _supervise\nEnvironment=${systemdQuote(`XON_CONFIG=${configFile()}`)}\nEnvironment=${systemdQuote(`PATH=${installation.bin}:${process.env.PATH ?? '/usr/local/bin:/usr/bin:/bin'}`)}\nEnvironment=${systemdQuote('XON_RUNTIME_DIR=' + runtime)}\n${extra}Restart=on-failure\nRestartSec=5\nTimeoutStopSec=30\nKillMode=control-group\nUMask=0077\n\n[Install]\nWantedBy=default.target\n`;
  await mkdir(dirname(unitFile()), { recursive: true });
  const temporary = `${unitFile()}.${randomUUID()}.tmp`;
  await writeFile(temporary, text, { mode: 0o600 }); await rename(temporary, unitFile());
  try {
    systemctl(['daemon-reload']); systemctl(['enable', unitName]);
    const linger = spawnSync('loginctl', ['enable-linger', userInfo().username], { stdio: 'ignore', timeout: 15000 });
    if (linger.status !== 0) throw new Error('无法启用用户开机运行；请由管理员执行 loginctl enable-linger 用户名，再重试。');
  } catch (error) {
    if (!wasEnabled) spawnSync('systemctl', ['--user', 'disable', unitName], { stdio: 'ignore' });
    if (!previous) { await rm(unitFile(), { force: true }); }
    else await writeFile(unitFile(), previous, { mode: 0o600 });
    spawnSync('systemctl', ['--user', 'daemon-reload'], { stdio: 'ignore' });
    throw error;
  }
  console.log('Xon 开机自启动已启用；当前服务未重启。');
}
