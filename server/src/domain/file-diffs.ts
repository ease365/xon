import { FILE_HEADERS_ONLY, formatPatch, structuredPatch } from 'diff';
import { scheduler } from 'node:timers/promises';
import type { FileChanges, FileDiffUnavailable, FileSnapshot } from './file-changes.js';
import { eligibleTextPath, ignoredProjectPaths, openProjectRoot, projectIdentity, readProjectText, type ProjectText } from './project-text.js';

const contentMs = 2000;
const baselineLimit = 16 * 1024 * 1024;
const patchLimit = 128 * 1024;
const runPatchLimit = 1024 * 1024;
export type FilePatch = { fileIndex: number; patch: string };
type TextBaseline = { identity?: string; files: Map<string, ProjectText>; failure?: FileDiffUnavailable };

export async function captureDiffBaseline(root: string, snapshot: FileSnapshot, cancel: AbortSignal): Promise<TextBaseline> {
  const files = new Map<string, ProjectText>();
  const deadline = performance.now() + contentMs;
  const signal = AbortSignal.any([cancel, AbortSignal.timeout(contentMs)]);
  let identity: string | undefined;
  try {
    const directory = await openProjectRoot(root);
    if (!directory) return { files, failure: 'unreadable' };
    try {
      const paths = [...snapshot.files.keys()].filter(eligibleTextPath);
      const ignored = await ignoredProjectPaths(root, paths, signal);
      identity = await projectIdentity(directory);
      let remaining = baselineLimit;
      for (const path of paths) {
        if (signal.aborted || performance.now() >= deadline) return { identity, files, failure: 'limit' };
        const entry = ignored.has(path) ? 'excluded' : await readProjectText(directory, path, snapshot.files.get(path)!, remaining);
        if (typeof entry !== 'string') remaining -= entry.bytes;
        files.set(path, entry);
      }
    } finally { await directory.close(); }
    return { identity, files };
  } catch {
    return { identity, files, failure: signal.aborted ? 'limit' : 'unreadable' };
  }
}

function patchPath(prefix: string, path: string) {
  const value = `${prefix}/${path}`;
  return /["\\]/.test(value) ? JSON.stringify(value) : value;
}

export async function buildFileDiffs(root: string, before: TextBaseline, after: FileSnapshot, changes: FileChanges): Promise<FilePatch[]> {
  if (!changes.files.length) return [];
  const deadline = performance.now() + contentMs;
  const signal = AbortSignal.timeout(contentMs);
  const patches: FilePatch[] = [];
  const directory = await openProjectRoot(root).catch(() => undefined);
  const unavailable = (state: FileDiffUnavailable) => {
    for (const file of changes.files) file.diff ??= { state };
  };
  if (!directory) { unavailable('unreadable'); return patches; }
  try {
    if (!before.identity || await projectIdentity(directory) !== before.identity) {
      unavailable(before.failure ?? 'unreadable');
      return patches;
    }
    const ignored = await ignoredProjectPaths(root, changes.files
      .filter(file => file.kind !== 'deleted' && eligibleTextPath(file.path)).map(file => file.path), signal);
    let remaining = runPatchLimit;
    for (const [fileIndex, file] of changes.files.entries()) {
      const { path, kind } = file;
      const availableMs = deadline - performance.now();
      if (signal.aborted || availableMs <= 0 || remaining <= 0) { unavailable('limit'); break; }
      if (!eligibleTextPath(path) || ignored.has(path)) { file.diff = { state: 'excluded' }; continue; }
      const old = kind === 'added' ? { text: '' } : before.files.get(path) ?? before.failure ?? 'missing_baseline';
      if (typeof old === 'string') { file.diff = { state: old }; continue; }
      const next = kind === 'deleted' ? { text: '' } : await readProjectText(directory, path, after.files.get(path)!, baselineLimit);
      if (typeof next === 'string') { file.diff = { state: next }; continue; }
      if (old.text === next.text && kind === 'modified') { file.diff = { state: 'unchanged' }; continue; }
      const timeout = Math.min(40, deadline - performance.now());
      if (timeout <= 0) { unavailable('limit'); break; }
      const structured = structuredPatch(
        kind === 'added' ? '/dev/null' : patchPath('a', path),
        kind === 'deleted' ? '/dev/null' : patchPath('b', path),
        old.text, next.text, undefined, undefined, { context: 3, timeout },
      );
      const patch = structured && formatPatch(structured, FILE_HEADERS_ONLY);
      const bytes = patch ? Buffer.byteLength(patch) : 0;
      if (!structured || !patch || bytes > Math.min(patchLimit, remaining)) { file.diff = { state: 'limit' }; continue; }
      let added = 0, deleted = 0;
      for (const hunk of structured.hunks) for (const line of hunk.lines) {
        if (line.startsWith('+')) added++;
        if (line.startsWith('-')) deleted++;
      }
      file.diff = { state: 'available', added, deleted };
      patches.push({ fileIndex, patch });
      remaining -= bytes;
      await scheduler.yield();
    }
  } catch {
    unavailable(signal.aborted ? 'limit' : 'unreadable');
  } finally {
    await directory.close().catch(() => {});
  }
  return patches;
}
