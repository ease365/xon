import { execFile } from 'node:child_process';
import { constants } from 'node:fs';
import { lstat, open, readFile } from 'node:fs/promises';
export const historyByteLimit = 64 * 1024 * 1024;
export async function readHistoryHeader(path: string, signal: AbortSignal) {
  signal.throwIfAborted();
  const file = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW);
  try {
    const stat = await file.stat();
    if (!stat.isFile()) throw new Error('history_invalid');
    const buffer = Buffer.alloc(65536);
    const { bytesRead } = await file.read(buffer, 0, buffer.length, 0);
    const text = buffer.subarray(0, bytesRead).toString('utf8'), newline = text.indexOf('\n');
    if (newline < 0 && stat.size > bytesRead) throw new Error('history_invalid');
    try {
      const header: unknown = JSON.parse(newline < 0 ? text : text.slice(0, newline));
      return { header, mtime: stat.mtimeMs };
    } catch {
      throw new Error('history_invalid');
    }
  } finally { await file.close(); }
}
export async function readHistoryFile(path: string, signal: AbortSignal) {
  signal.throwIfAborted();
  const before = await lstat(path);
  if (!before.isFile() || before.isSymbolicLink()) throw new Error('history_invalid');
  if (before.size > historyByteLimit) throw new Error('history_too_large');
  const text = await readFile(path, { encoding: 'utf8', flag: constants.O_RDONLY | constants.O_NOFOLLOW, signal });
  const after = await lstat(path);
  if (before.ino !== after.ino || before.size !== after.size || before.mtimeMs !== after.mtimeMs) throw new Error('history_changed');
  return { text, stamp: `${after.ino}:${after.size}:${after.mtimeMs}`, mtime: after.mtimeMs };
}
export function historyCommand(binary: string, args: string[], cwd: string, signal: AbortSignal): Promise<unknown> {
  signal.throwIfAborted();
  return new Promise((resolve, reject) => {
    execFile(binary, args, { cwd, signal, timeout: 30000, maxBuffer: historyByteLimit, encoding: 'utf8' }, (error, stdout) => {
      if (error) { reject(new Error(signal.aborted ? 'history_cancelled' : 'history_unavailable')); return; }
      try { resolve(JSON.parse(stdout)); } catch { reject(new Error('history_invalid')); }
    });
  });
}
