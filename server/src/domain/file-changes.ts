import { lstat, readdir, realpath } from 'node:fs/promises';
import { join } from 'node:path';
import type { BigIntStats } from 'node:fs';

// Capture metadata only: never open file contents, credentials or symlink targets.
const excluded = new Set(['.git', 'node_modules', '.dart_tool', '.gradle', '.venv', 'venv',
  '__pycache__', '.pytest_cache', '.mypy_cache', '.ruff_cache', '.cache', '.next', '.nuxt',
  '.svelte-kit', 'build', 'dist', 'coverage', 'artifacts']);
export interface FileSnapshot { files: Map<string, string>; complete: boolean }
export type FileDiffUnavailable = 'excluded' | 'binary' | 'limit' | 'unreadable' | 'missing_baseline' | 'unchanged';
export type FileDiffSummary =
  | { state: 'available'; added: number; deleted: number }
  | { state: FileDiffUnavailable };
export interface FileChanges {
  state: 'available' | 'partial' | 'unavailable';
  method: 'metadata';
  files: { path: string; kind: 'added' | 'modified' | 'deleted'; diff?: FileDiffSummary }[];
  total: number;
  added: number;
  modified: number;
  deleted: number;
  truncated: boolean;
}

export function fileFingerprint(info: BigIntStats) {
  return [info.dev, info.ino, info.size, info.mtimeNs, info.ctimeNs, info.mode].join(':');
}

export async function captureFiles(root: string, limits = { maxFiles: 20000, maxMs: 2000 }): Promise<FileSnapshot> {
  const snapshot: FileSnapshot = { files: new Map(), complete: true };
  const deadline = Date.now() + limits.maxMs;
  let visited = 0;
  const exhausted = () => {
    if (visited >= limits.maxFiles || Date.now() >= deadline) { snapshot.complete = false; return true; }
    return false;
  };
  async function walk(directory: string, prefix: string, depth: number) {
    if (depth > 50 || exhausted()) { snapshot.complete = false; return; }
    try {
      const entries = await readdir(directory, { withFileTypes: true });
      entries.sort((a, b) => a.name.localeCompare(b.name));
      for (const entry of entries) {
        if (exhausted()) return;
        // These are generated/cache directories, not arbitrary file extensions.
        if (excluded.has(entry.name) && (entry.isDirectory() || entry.name === '.git')) continue;
        visited++;
        const path = join(directory, entry.name);
        const relative = prefix ? `${prefix}/${entry.name}` : entry.name;
        if (entry.isDirectory()) {
          // Recheck before descending; never intentionally follow directory links.
          if ((await lstat(path)).isDirectory()) await walk(path, relative, depth + 1);
          else snapshot.complete = false;
        } else {
          try {
            const info = await lstat(path, { bigint: true });
            if (info.isFile() || info.isSymbolicLink()) {
              snapshot.files.set(relative, fileFingerprint(info));
            } else snapshot.complete = false;
          } catch { snapshot.complete = false; }
        }
      }
    } catch { snapshot.complete = false; }
  }
  try {
    if (await realpath(root) !== root) return { files: new Map(), complete: false };
    await walk(root, '', 0);
  } catch { snapshot.complete = false; }
  return snapshot;
}

export function compareFiles(before: FileSnapshot, after: FileSnapshot, maxResults = 200): FileChanges {
  const complete = before.complete && after.complete;
  const changes: FileChanges['files'] = [];
  for (const [path, fingerprint] of after.files) {
    if (before.files.has(path)) {
      if (fingerprint !== before.files.get(path)) changes.push({ path, kind: 'modified' });
    } else if (complete) changes.push({ path, kind: 'added' });
  }
  // An incomplete scan must not mistake an unscanned file for a deletion/addition.
  if (complete) for (const path of before.files.keys()) {
    if (!after.files.has(path)) changes.push({ path, kind: 'deleted' });
  }
  changes.sort((a, b) => a.path.localeCompare(b.path));
  const unavailable = !complete && (!before.files.size || !after.files.size);
  return {
    state: complete ? 'available' : unavailable ? 'unavailable' : 'partial', method: 'metadata',
    files: changes.slice(0, maxResults), total: changes.length,
    added: changes.filter(file => file.kind === 'added').length,
    modified: changes.filter(file => file.kind === 'modified').length,
    deleted: changes.filter(file => file.kind === 'deleted').length,
    truncated: changes.length > maxResults,
  };
}
