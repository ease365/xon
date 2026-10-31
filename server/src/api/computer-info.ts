import { readFile } from 'node:fs/promises';
import { userInfo } from 'node:os';

const label = (value: string) => {
  const text = value.trim();
  return text && [...text].length <= 80 && !/[\p{Cc}\p{Cf}]/u.test(text) ? text : null;
};

export function linuxSystemName(release: string) {
  if (release.length > 16384) return 'Linux';
  const field = (key: string) => {
    const value = release.split('\n').find(line => line.startsWith(`${key}=`))?.slice(key.length + 1).trim() ?? '';
    return label(value.replace(/^(["'])(.*)\1$/, '$2'));
  };
  if (field('ID') === 'debian') return 'Debian';
  return field('NAME') ?? 'Linux';
}

// Metadata only: no shell, environment, machine ID or network discovery.
export async function computerInfo({
  platform = process.platform as string,
  username = () => userInfo().username,
  osRelease = () => readFile('/etc/os-release', 'utf8'),
} = {}) {
  let accountName: string | null = null;
  try { accountName = label(username()); } catch { /* Leave unavailable. */ }
  let systemName = platform === 'darwin' ? 'macOS' : platform === 'win32' ? 'Windows' : platform === 'linux' ? 'Linux' : label(platform);
  if (platform === 'linux') {
    try { systemName = linuxSystemName(await osRelease()); } catch { /* Keep Linux if distro metadata is unavailable. */ }
  }
  return { accountName, systemName };
}
