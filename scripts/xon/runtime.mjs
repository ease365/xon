import { fileURLToPath } from 'node:url';

export const nodeVersion = '22.22.3';
export const upstreamNode = {
  url: `https://nodejs.org/dist/v${nodeVersion}/node-v${nodeVersion}-linux-x64.tar.gz`,
  sha256: 'c7a10d6816da8eaaa7534dd73c71c6e2b2c391dbbf845e364902d156615dd1b8',
};
export function compatibleNode(version) {
  const match = /^v?(\d+)\.(\d+)\.(\d+)$/.exec(version ?? '');
  return Boolean(match && (Number(match[1]) > 22 || (Number(match[1]) === 22 && Number(match[2]) >= 16)));
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const command = process.argv[2];
  if (command === 'check') {
    try {
      if (!compatibleNode(process.versions.node) || process.platform !== 'linux' || process.arch !== 'x64') process.exit(1);
      const { DatabaseSync } = await import('node:sqlite');
      const db = new DatabaseSync(':memory:'); db.exec('SELECT 1'); db.close();
      console.log(process.execPath);
    } catch { process.exit(1); }
  } else if (command === 'link') {
    const { mkdir, writeFile } = await import('node:fs/promises');
    const { dirname } = await import('node:path');
    const { shellQuote } = await import('./shell-path.mjs');
    const path = process.argv[3];
    await mkdir(dirname(path), { recursive: true });
    await writeFile(path, `#!/bin/sh\nexec ${shellQuote(process.execPath)} "$@"\n`, { mode: 0o755 });
  } else if (command === 'verify-archive') {
    const { readFile } = await import('node:fs/promises');
    const { join } = await import('node:path');
    const release = JSON.parse(await readFile(join(process.argv[3], 'release.json'), 'utf8'));
    if (![2, 3].includes(release.format) || release.components?.node?.sha256 !== process.argv[4] || process.versions.node !== release.components.node.version) throw new Error('Node.js 组件与发布声明不匹配。');
  } else process.exit(1);
}
