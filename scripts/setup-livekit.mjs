// Explicit one-time local development setup. Does not start or restart Server.
import { mkdir, readFile, writeFile, chmod, rename, rm } from 'node:fs/promises';
import { join, dirname, resolve } from 'node:path';
import { homedir } from 'node:os';
import { isIPv4 } from 'node:net';
import { randomBytes, createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';

const version = '1.13.11';
const ip = process.argv[2];
const repair = process.argv[3] === '--repair-lan-candidates';
if (process.platform !== 'linux' || process.arch !== 'x64' || !isIPv4(ip ?? '') || process.argv.length > 4 || (process.argv[3] && !repair)) throw new Error('Usage on Debian x64: node scripts/setup-livekit.mjs LAN_IP [--repair-lan-candidates]');
const configDir = dirname(resolve(process.env.XON_CONFIG ?? join(homedir(), '.config/xon/config.json')));
const directory = join(homedir(), '.local/share/xon/livekit', version);
const archive = `livekit_${version}_linux_amd64.tar.gz`;
const base = `https://github.com/livekit/livekit/releases/download/v${version}`;
await mkdir(directory, { recursive: true, mode: 0o700 });
const binary = join(directory, 'livekit-server');
try { await readFile(binary); } catch (error) {
  if (error.code !== 'ENOENT') throw error;
  const checks = await (await fetch(`${base}/checksums.txt`)).text();
  const response = await fetch(`${base}/${archive}`);
  if (!response.ok) throw new Error('livekit_download_failed');
  const bytes = Buffer.from(await response.arrayBuffer());
  const expected = checks.split('\n').find(line => line.endsWith(` ${archive}`))?.split(/\s+/)[0];
  if (!expected || createHash('sha256').update(bytes).digest('hex') !== expected) throw new Error('livekit_checksum_failed');
  const extracted = spawnSync('tar', ['-xz', '-C', directory, 'livekit-server'], { input: bytes, stdio: ['pipe', 'ignore', 'ignore'] });
  if (extracted.status !== 0) throw new Error('livekit_extract_failed');
  await chmod(binary, 0o700);
}
const envPath = join(configDir, 'livekit.env'), yamlPath = join(configDir, 'livekit.yaml');
try {
  await readFile(envPath);
  if (repair) {
    const yaml = await readFile(yamlPath, 'utf8');
    const previous = `rtc:\n  node_ip: ${ip}\n  use_external_ip: false\n`;
    const corrected = `rtc:\n  use_external_ip: false\n  ips:\n    includes: ["${ip}/32", "127.0.0.1/32"]\n`;
    if (yaml.includes(previous)) {
      const temporary = `${yamlPath}.${randomBytes(6).toString('hex')}.tmp`;
      await writeFile(temporary, yaml.replace(previous, corrected), { mode: 0o600, flag: 'wx' });
      try { await rename(temporary, yamlPath); } finally { await rm(temporary, { force: true }); }
      console.log('已修正本工具生成的 LAN 候选配置，凭据不变；尚未重启服务。');
    } else if (yaml.includes(corrected)) console.log('LAN 候选配置已修正；未作更改。');
    else throw new Error('livekit_lan_config_unexpected');
  } else console.log(`LiveKit ${version} 已配置；未修改现有配置。`);
} catch (error) {
  if (error.code !== 'ENOENT' || repair) throw error;
  const key = randomBytes(12).toString('hex'), secret = randomBytes(32).toString('hex');
  await writeFile(yamlPath, `port: 7880\nbind_addresses: ["127.0.0.1"]\nrtc:\n  use_external_ip: false\n  ips:\n    includes: ["${ip}/32", "127.0.0.1/32"]\n  enable_loopback_candidate: true\n  udp_port: 7882\n  tcp_port: 7881\nkeys:\n  ${key}: ${secret}\nroom:\n  auto_create: false\nlogging:\n  level: error\n`, { flag: 'wx', mode: 0o600 });
  const fields = { XON_LIVEKIT_URL: 'ws://127.0.0.1:7880', XON_LIVEKIT_API_KEY: key, XON_LIVEKIT_API_SECRET: secret, XON_LIVEKIT_BINARY: binary, XON_LIVEKIT_CONFIG: yamlPath };
  await writeFile(envPath, Object.entries(fields).map(([name, value]) => `${name}=${JSON.stringify(value)}`).join('\n') + '\n', { flag: 'wx', mode: 0o600 });
  console.log(`LiveKit ${version} 本地配置已就绪；尚未启动。`);
}
