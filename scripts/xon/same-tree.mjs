import { lstat, readlink, readdir } from 'node:fs/promises';
import { join } from 'node:path';
import { createHash } from 'node:crypto';
import { createReadStream } from 'node:fs';

async function fileDigest(path) {
  const hash = createHash('sha256');
  for await (const chunk of createReadStream(path)) hash.update(chunk);
  return hash.digest('hex');
}

// Compare with the freshly verified bundle before executing cached files.
export async function sameTree(expected, installed) {
  try {
    const [a, b] = await Promise.all([lstat(expected), lstat(installed)]);
    if ((a.mode & 0o177777) !== (b.mode & 0o177777)) return false;
    if (a.isSymbolicLink()) return await readlink(expected) === await readlink(installed);
    if (a.isFile()) {
      if (a.size !== b.size) return false;
      const [expectedDigest, installedDigest] = await Promise.all([fileDigest(expected), fileDigest(installed)]);
      return expectedDigest === installedDigest;
    }
    if (!a.isDirectory()) return false;
    const [left, right] = await Promise.all([readdir(expected), readdir(installed)]);
    if (left.length !== right.length) return false;
    const names = new Set(right);
    for (const name of left) {
      if (!names.has(name) || !await sameTree(join(expected, name), join(installed, name))) return false;
    }
    return true;
  } catch (error) {
    if (['ENOENT', 'ENOTDIR', 'EACCES'].includes(error.code)) return false;
    throw error;
  }
}
