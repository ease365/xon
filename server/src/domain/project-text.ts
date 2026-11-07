import { spawn } from 'node:child_process';
import { constants } from 'node:fs';
import { lstat, open, type FileHandle } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { fileFingerprint, type FileDiffUnavailable } from './file-changes.js';

const directoryFlags = constants.O_RDONLY | constants.O_DIRECTORY | constants.O_NOFOLLOW;
const fileFlags = constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK;
const fileLimit = 256 * 1024;
const privateNames = new Set([
  '.netrc', '.npmrc', '.pypirc', '.git-credentials', '.pgpass', '.ssh', '.aws',
  '.gnupg', '.kube', '.docker', '.password-store', 'auth.json', 'token.json', 'tokens.json', 'kubeconfig',
]);
const privatePathPatterns = [
  /\.env(?:rc)?(?:[._-].*)?$/i,
  /^\.?(?:credentials|secrets?)(?:[._-].*)?$/i,
  /^id_(?:rsa|ed25519|ecdsa|dsa)(?:\..*)?$/i,
  /\.(?:pem|key|p12|pfx|jks|kdbx|db|sqlite\d?|mdb|duckdb|dump)(?:[-.].*)?$/i,
];
const credentialPatterns = [
  /-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----/,
  /sk-(?:proj-|ant-)?[A-Za-z0-9_-]{20,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}/,
  /(?:AKIA|ASIA)[A-Z0-9]{16}|xox[baprs]-[\w-]{10,}|eyJ[\w-]{8,}\.eyJ[\w-]{8,}\.[\w-]{8,}/,
  /(?:api[_-]?key|access[_-]?token|secret[_-]?key|client[_-]?secret|password|pairing[_-]?secret)["']?\s*[:=]\s*["']?[A-Za-z0-9_./+=-]{8,}/i,
];
const decoder = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true });

export function eligibleTextPath(path: string) {
  return !/[\u0000-\u001f\u007f\ufffd]/u.test(path) &&
    path.split('/').every(part => part && part !== '.' && part !== '..' &&
      !privateNames.has(part.toLowerCase()) && !privatePathPatterns.some(pattern => pattern.test(part)));
}

// On Linux, an already opened directory anchors the next lookup even if another process renames it.
function childOf(directory: FileHandle, name: string) {
  return `/proc/self/fd/${directory.fd}/${name}`;
}

async function openDirectories(parent: FileHandle, components: string[]): Promise<FileHandle> {
  let directory = parent;
  try {
    for (const component of components) {
      const next = await open(childOf(directory, component), directoryFlags);
      const previous = directory;
      directory = next;
      if (previous !== parent) await previous.close();
    }
    return directory;
  } catch (error) {
    if (directory !== parent) await directory.close();
    throw error;
  }
}

export async function openProjectRoot(root: string) {
  if (process.platform !== 'linux' || !root.startsWith('/')) return;
  const filesystem = await open('/', directoryFlags);
  try {
    const directory = await openDirectories(filesystem, root.split('/').filter(Boolean));
    if (directory !== filesystem) return directory;
  } finally {
    await filesystem.close();
  }
}

export async function projectIdentity(directory: FileHandle) {
  const info = await directory.stat({ bigint: true });
  return `${info.dev}:${info.ino}`;
}

export type ProjectText = { text: string; bytes: number } | FileDiffUnavailable;

export async function readProjectText(root: FileHandle, path: string, fingerprint: string, remaining: number): Promise<ProjectText> {
  if (!eligibleTextPath(path)) return 'excluded';
  const components = path.split('/');
  const name = components.pop()!;
  try {
    const directory = await openDirectories(root, components);
    try {
      const entry = childOf(directory, name);
      const candidate = await lstat(entry, { bigint: true });
      if (!candidate.isFile() || candidate.nlink !== 1n) return 'excluded';
      if (fileFingerprint(candidate) !== fingerprint) return 'unreadable';
      if (candidate.size > Math.min(fileLimit, remaining)) return 'limit';
      const file = await open(entry, fileFlags);
      try {
        const before = await file.stat({ bigint: true });
        if (!before.isFile() || before.nlink !== 1n || fileFingerprint(before) !== fingerprint) return 'unreadable';
        const bytes = Number(before.size);
        const buffer = Buffer.alloc(bytes + 1);
        let offset = 0;
        while (offset < buffer.length) {
          const read = await file.read(buffer, offset, buffer.length - offset, offset);
          if (!read.bytesRead) break;
          offset += read.bytesRead;
        }
        if (offset !== bytes || fileFingerprint(await file.stat({ bigint: true })) !== fingerprint) return 'unreadable';
        let text: string;
        try { text = decoder.decode(buffer.subarray(0, bytes)); }
        catch { return 'binary'; }
        if (/[\u0000-\u0008\u000e-\u001f\u007f]/u.test(text)) return 'binary';
        return credentialPatterns.some(pattern => pattern.test(text)) ? 'excluded' : { text, bytes };
      } finally { await file.close(); }
    } finally { if (directory !== root) await directory.close(); }
  } catch { return 'unreadable'; }
}

async function insideGitProject(root: string, signal: AbortSignal) {
  for (let directory = root; ; directory = dirname(directory)) {
    signal.throwIfAborted();
    try {
      await lstat(join(directory, '.git'));
      return true;
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== 'ENOENT') throw error;
    }
    if (directory === dirname(directory)) return false;
  }
}

export async function ignoredProjectPaths(root: string, paths: string[], signal: AbortSignal): Promise<Set<string>> {
  if (!paths.length || !await insideGitProject(root, signal)) return new Set();
  // Git supplies ignore decisions only. Never inherit settings that select a different worktree or index.
  const { PATH, HOME, XDG_CONFIG_HOME, LANG, LC_ALL } = process.env;
  const env = { PATH, HOME, XDG_CONFIG_HOME, LANG, LC_ALL };
  const input = paths.join('\0') + '\0';
  return new Promise((resolve, reject) => {
    const git = spawn('git', ['check-ignore', '--no-index', '--stdin', '-z'], {
      cwd: root, env, signal, stdio: ['pipe', 'pipe', 'ignore'],
    });
    const chunks: Buffer[] = [];
    let size = 0;
    const maximum = Buffer.byteLength(input);
    git.stdout.on('data', (chunk: Buffer) => {
      size += chunk.length;
      if (size > maximum) git.kill();
      else chunks.push(chunk);
    });
    git.stdin.on('error', reject);
    git.on('error', reject);
    git.on('close', code => {
      if (size > maximum || (code !== 0 && code !== 1)) reject(new Error('file_diff_ignore_failed'));
      else resolve(new Set(Buffer.concat(chunks).toString('utf8').split('\0').filter(Boolean)));
    });
    git.stdin.end(input);
  });
}
