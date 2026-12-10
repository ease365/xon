import { open } from 'node:fs/promises';
import { DatabaseSync } from 'node:sqlite';
import { setTimeout as delay } from 'node:timers/promises';

export class FileLockBusyError extends Error {}

/**
 * Hold an OS-backed SQLite write reservation in a dedicated, empty sidecar.
 * Keep the file in place so every process locks the same inode. The OS releases
 * the reservation even if a process exits while its operation is running.
 * @param {string} path
 * @param {{ waitMs?: number, busyMessage?: string }} [options]
 * @returns {Promise<() => void>}
 */
export async function acquireFileLock(path, { waitMs = 0, busyMessage = 'configuration_busy' } = {}) {
  const file = await open(path, 'a', 0o600);
  await file.close();
  const db = new DatabaseSync(path);
  try {
    db.exec('PRAGMA busy_timeout = 0');
    const deadline = Date.now() + waitMs;
    while (true) {
      try {
        db.exec('BEGIN IMMEDIATE');
        break;
      } catch (error) {
        if ((error.errcode & 0xff) !== 5) throw error;
        if (Date.now() >= deadline) throw new FileLockBusyError(busyMessage, { cause: error });
        await delay(25);
      }
    }
    return () => { if (db.isOpen) db.close(); };
  } catch (error) {
    db.close();
    throw error;
  }
}

/**
 * @template T
 * @param {string} path
 * @param {() => T | Promise<T>} operation
 * @param {{ waitMs?: number, busyMessage?: string }} [options]
 * @returns {Promise<T>}
 */
export async function withFileLock(path, operation, options) {
  const release = await acquireFileLock(path, options);
  try { return await operation(); }
  finally { release(); }
}
