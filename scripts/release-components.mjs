import { readdir, writeFile, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileHash } from './xon/download.mjs';

export async function pack(directory, name, output) {
  const destination = join(output, `${name}.tar.gz`);
  const result = spawnSync('tar', ['--sort=name', '--mtime=@0', '--owner=0', '--group=0', '--numeric-owner', '-czf', destination, '-C', directory.parent, directory.entry], { stdio: 'inherit' });
  if (result.status !== 0) throw new Error(`组件打包失败：${name}`);
  const sha256 = await fileHash(destination);
  await writeFile(destination + '.sha256', `${sha256}  ${name}.tar.gz\n`);
  return { asset: `${name}.tar.gz`, sha256 };
}
export async function pruneClaudeExecutable(root) {
  const scope = join(root, 'node_modules/@anthropic-ai');
  for (const name of await readdir(scope)) {
    if (!name.startsWith('claude-agent-sdk-')) continue;
    for (const binary of ['claude', 'claude.exe']) await rm(join(scope, name, binary), { force: true });
  }
}
