// Explicit one-time local development setup. Does not start or restart Server.
import { mkdir, readFile, writeFile, chmod, rename, rm } from 'node:fs/promises';
import { join, dirname, resolve } from 'node:path';
import { homedir } from 'node:os';
import { isIPv4 } from 'node:net';
import { randomBytes } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { downloadFile, fileHash } from './xon/download.mjs';

const version = '1.13.11';
const ip = process.argv[2];
const action = process.argv[3];
const configActions = ['--repair-lan-candidates', '--enable-ice-lite', '--disable-ice-lite'];
if (process.platform !== 'linux' || process.arch !== 'x64' || !isIPv4(ip ?? '') || process.argv.length > 4 || (action && !configActions.includes(action))) {
  throw new Error('Usage on Debian x64: node scripts/setup-livekit.mjs LAN_IP [--repair-lan-candidates | --enable-ice-lite | --disable-ice-lite]');
}
const configDir = dirname(resolve(process.env.XON_CONFIG ?? join(homedir(), '.config/xon/config.json')));
const directory = join(homedir(), '.local/share/xon/livekit', version);
const archive = `livekit_${version}_linux_amd64.tar.gz`;
const base = `https://github.com/livekit/livekit/releases/download/v${version}`;
await mkdir(directory, { recursive: true, mode: 0o700 });
const binary = join(directory, 'livekit-server');
try { await readFile(binary); } catch (error) {
  if (error.code !== 'ENOENT') throw error;
  const { mkdtemp } = await import('node:fs/promises');
  const temporary = await mkdtemp(join(directory, '.download-'));
  try {
    const checksPath = join(temporary, 'checksums.txt'), archivePath = join(temporary, archive);
    await downloadFile(`${base}/checksums.txt`, checksPath, { label: null });
    const checks = await readFile(checksPath, 'utf8');
    const expected = checks.split('\n').find(line => line.trim().endsWith(` ${archive}`))?.trim().split(/\s+/)[0];
    if (!/^[a-f0-9]{64}$/.test(expected ?? '')) throw new Error('livekit_checksum_missing');
    await downloadFile(`${base}/${archive}`, archivePath, { label: `LiveKit ${version}` });
    if (await fileHash(archivePath) !== expected) throw new Error('livekit_checksum_failed');
    const extracted = spawnSync('tar', ['-xzf', archivePath, '-C', temporary, 'livekit-server'], { stdio: 'ignore' });
    if (extracted.status !== 0 || !(await (await import('node:fs/promises')).lstat(join(temporary, 'livekit-server'))).isFile()) throw new Error('livekit_extract_failed');
    await chmod(join(temporary, 'livekit-server'), 0o700);
    await rename(join(temporary, 'livekit-server'), binary);
    console.log(`✓ LiveKit ${version} 下载与校验完成。`);
  } finally { await rm(temporary, { recursive: true, force: true }); }
}
console.log(`✓ LiveKit ${version} 运行文件已就绪。`);
const envPath = join(configDir, 'livekit.env'), yamlPath = join(configDir, 'livekit.yaml');
try {
  await readFile(envPath);
  if (action) {
    const yaml = await readFile(yamlPath, 'utf8');
    const lan = `rtc:\n  use_external_ip: false\n  ips:\n    includes: ["${ip}/32", "127.0.0.1/32"]\n`;
    const liteLan = lan.replace('  use_external_ip: false\n', '  use_external_ip: false\n  use_ice_lite: true\n');
    let previous, corrected;
    if (action === '--repair-lan-candidates') {
      previous = `rtc:\n  node_ip: ${ip}\n  use_external_ip: false\n`;
      corrected = lan;
    } else {
      // Only toggle the generated LAN block, never rewrite a custom RTC setup.
      const ports = '  enable_loopback_candidate: true\n  udp_port: 7882\n  tcp_port: 7881\nkeys:\n';
      const regular = lan + ports, lite = liteLan + ports;
      [previous, corrected] = action === '--enable-ice-lite' ? [regular, lite] : [lite, regular];
    }
    if (yaml.includes(corrected) || (action === '--repair-lan-candidates' && yaml.includes(liteLan))) console.log('LiveKit 配置已符合要求，未作更改。');
    else if (yaml.includes(previous)) {
      const temporary = `${yamlPath}.${randomBytes(6).toString('hex')}.tmp`;
      await writeFile(temporary, yaml.replace(previous, corrected), { mode: 0o600, flag: 'wx' });
      try { await rename(temporary, yamlPath); } finally { await rm(temporary, { force: true }); }
      console.log('已更新本工具生成的 LiveKit LAN 配置，待服务下次启动时生效。');
    } else throw new Error('livekit_lan_config_unexpected');
  } else console.log(`LiveKit ${version} 已配置，保留现有配置。`);
} catch (error) {
  if (error.code !== 'ENOENT' || action) throw error;
  const key = randomBytes(12).toString('hex'), secret = randomBytes(32).toString('hex');
  await writeFile(yamlPath, `port: 7880\nbind_addresses: ["127.0.0.1"]\nrtc:\n  use_external_ip: false\n  ips:\n    includes: ["${ip}/32", "127.0.0.1/32"]\n  enable_loopback_candidate: true\n  udp_port: 7882\n  tcp_port: 7881\nkeys:\n  ${key}: ${secret}\nroom:\n  auto_create: false\nlogging:\n  level: error\n`, { flag: 'wx', mode: 0o600 });
  const fields = { XON_LIVEKIT_URL: 'ws://127.0.0.1:7880', XON_LIVEKIT_API_KEY: key, XON_LIVEKIT_API_SECRET: secret, XON_LIVEKIT_BINARY: binary, XON_LIVEKIT_CONFIG: yamlPath };
  await writeFile(envPath, Object.entries(fields).map(([name, value]) => `${name}=${JSON.stringify(value)}`).join('\n') + '\n', { flag: 'wx', mode: 0o600 });
  console.log(`LiveKit ${version} 本地配置已就绪；尚未启动。`);
}
