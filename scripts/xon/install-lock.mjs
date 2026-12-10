import { lstat, mkdir, readdir, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { withFileLock } from '../../server/dist/src/storage/file-lock.mjs';
import { optionalJson } from './environment.mjs';

const busy = '另一个安装任务仍在运行。';
const initializing = '安装锁仍在使用；请稍后重试。';
const ownerGraceMs = 30_000;

// Publish the legacy lock as well so older installers can see an active install.
async function acquireLegacyLock(path) {
  try {
    await mkdir(path, { mode: 0o700 });
  } catch (error) {
    if (error.code !== 'EEXIST') throw error;
    const entry = await lstat(path);
    if (!entry.isDirectory()) throw new Error(initializing);
    const owner = await optionalJson(join(path, 'owner.json')).catch(error => {
      if (error instanceof SyntaxError) return null;
      throw error;
    });
    if (owner == null) {
      if (Date.now() - entry.mtimeMs < ownerGraceMs ||
          (await readdir(path)).some(name => name !== 'owner.json')) throw new Error(initializing);
    } else {
      if (owner.kind !== 'xon-install' || !Number.isSafeInteger(owner.pid) || owner.pid < 1) throw new Error(initializing);
      try { process.kill(owner.pid, 0); throw new Error(busy); }
      catch (failure) { if (failure.code !== 'ESRCH') throw failure; }
    }
    await rm(path, { recursive: true });
    await mkdir(path, { mode: 0o700 });
  }
}

export function withInstallLock(root, operation) {
  return withFileLock(join(root, 'install.guard.sqlite'), async () => {
    const path = join(root, 'install.lock');
    await acquireLegacyLock(path);
    try {
      await writeFile(join(path, 'owner.json'), JSON.stringify({ kind: 'xon-install', pid: process.pid }), { mode: 0o600, flag: 'wx' });
      return await operation();
    } finally {
      await rm(path, { recursive: true, force: true });
    }
  }, { busyMessage: busy });
}
