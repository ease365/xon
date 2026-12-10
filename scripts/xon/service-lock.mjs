import { access, mkdir, readFile, rm, rmdir, stat, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { processIdentity } from './service-instance.mjs';

const source = new URL('../../server/src/storage/file-lock.mjs', import.meta.url);
const lockModule = access(source).then(() => source, error => {
  if (error.code !== 'ENOENT') throw error;
  return new URL('../../server/dist/src/storage/file-lock.mjs', import.meta.url);
});
const { acquireFileLock, FileLockBusyError } = await import(await lockModule);
const busyMessage = '另一个启动/停止操作正在执行，请稍后重试。';

export { FileLockBusyError };

export async function acquireServiceLock(runtime, { waitMs = 0 } = {}) {
  const deadline = Date.now() + waitMs;
  const release = await acquireFileLock(join(runtime, 'control.guard.sqlite'), { waitMs, busyMessage });
  const legacy = join(runtime, 'control.lock');
  const ownerPath = join(legacy, 'owner.json');
  const removeMarker = async () => {
    await rm(ownerPath, { force: true });
    await rmdir(legacy).catch(error => { if (error.code !== 'ENOENT') throw error; });
  };
  try {
    // Older managers still use this marker. Serialize reclamation and publication
    // of the marker among current managers under the SQLite reservation.
    while (true) {
      try { await mkdir(legacy, { mode: 0o700 }); break; }
      catch (error) { if (error.code !== 'EEXIST') throw error; }
      const owner = await readFile(ownerPath, 'utf8').then(JSON.parse).catch(error => {
        if (error.code !== 'ENOENT' && !(error instanceof SyntaxError)) throw error;
        return null;
      });
      const live = owner ? await processIdentity(owner.pid) : null;
      const marker = await stat(legacy).catch(error => {
        if (error.code !== 'ENOENT') throw error;
        return null;
      });
      if (!marker) continue;
      if ((live && live.stamp === owner.stamp) || (!owner && Date.now() - marker.mtimeMs < 30000)) {
        if (Date.now() >= deadline) throw new FileLockBusyError(busyMessage);
        await delay(100);
        continue;
      }
      await removeMarker();
    }
    try {
      const identity = await processIdentity(process.pid);
      if (!identity) throw new Error('无法核对管理进程的身份。');
      await writeFile(ownerPath, JSON.stringify({ pid: process.pid, stamp: identity.stamp }), { mode: 0o600 });
    } catch (error) {
      await removeMarker();
      throw error;
    }
  } catch (error) {
    release();
    throw error;
  }
  return async () => {
    try { await removeMarker(); }
    finally { release(); }
  };
}
