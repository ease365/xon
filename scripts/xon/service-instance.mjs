import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { readFile, realpath } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join, resolve } from 'node:path';
import { createConnection, createServer } from 'node:net';
import { optionalJson } from './environment.mjs';

export function probeServicePort(host, port) {
  return new Promise((resolve, reject) => {
    const server = createServer(socket => socket.destroy());
    server.once('error', reject);
    server.listen({ host, port, exclusive: true }, () => {
      const boundPort = server.address().port;
      server.close(error => error ? reject(error) : resolve(boundPort));
    });
  });
}

export async function reserveManagedShutdown(path) {
  const socket = createConnection(path);
  socket.on('error', () => socket.destroy());
  socket.setTimeout(5000, () => socket.destroy());
  try {
    const response = await new Promise((resolve, reject) => {
      socket.once('data', resolve);
      socket.once('close', () => reject(new Error('无法核对运行中的服务，已取消停止或重启。')));
    });
    socket.setTimeout(0);
    const result = response.toString();
    if (result === 'b') { socket.destroy(); return; }
    if (result !== 'r') {
      throw new Error('无法核对运行中的服务，已取消停止或重启。');
    }
    return socket;
  } catch (error) {
    socket.destroy();
    throw error;
  }
}

export function serviceRuntime(configPath) {
  const hash = createHash('sha256').update(configPath).digest('hex').slice(0, 16);
  const path = process.env.XON_RUNTIME_DIR ??
    join(process.env.XDG_STATE_HOME ?? join(homedir(), '.local/state'), 'xon/manual', hash);
  return resolve(path);
}

export async function processIdentity(pid) {
  if (!Number.isSafeInteger(pid) || pid <= 1) return null;
  try {
    if (process.platform === 'linux') {
      const value = await readFile(`/proc/${pid}/stat`, 'utf8');
      const fields = value.slice(value.lastIndexOf(')') + 2).trim().split(/\s+/);
      if (fields[0] === 'Z') return null;
      return { stamp: fields[19], parentPid: Number(fields[1]), argv: (await readFile(`/proc/${pid}/cmdline`, 'utf8')).split('\0').filter(Boolean) };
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
export async function ownsProcess(record) {
  if (!record || typeof record.entry !== 'string' || typeof record.marker !== 'string' || !record.marker.startsWith('--xon-managed=')) return false;
  const live = await processIdentity(record.pid);
  return !!live && live.stamp === record.stamp && (live.argv ? live.argv.includes(record.entry) && live.argv.includes(record.marker) : live.command.includes(record.entry) && live.command.includes(record.marker));
}
export async function runningDataDirectory(configFile) {
  const configPath = await realpath(configFile);
  const runtime = serviceRuntime(configPath);
  const record = await optionalJson(join(runtime, 'server.pid.json')) ??
    await optionalJson(join(runtime, 'host.pid.json'));
  if (record?.config === configPath && await ownsProcess(record)) return record.dataDir;
}
