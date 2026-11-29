import { mkdir, readdir, readFile, writeFile, rename, rm } from 'node:fs/promises';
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
export async function splitVoice(root, staging, output) {
  const voice = join(staging, 'voice');
  await mkdir(join(voice, 'node_modules'), { recursive: true });
  for (const name of ['onnxruntime-node', 'onnxruntime-common']) await rename(join(root, 'node_modules', name), join(voice, 'node_modules', name));
  const native = join(voice, 'node_modules/onnxruntime-node/bin/napi-v6');
  for (const platform of await readdir(native)) if (platform !== 'linux') await rm(join(native, platform), { recursive: true });
  for (const arch of await readdir(join(native, 'linux'))) if (arch !== 'x64') await rm(join(native, 'linux', arch), { recursive: true });
  const files = {};
  async function walk(folder, prefix = '') {
    for (const entry of await readdir(folder, { withFileTypes: true })) {
      const key = prefix + entry.name, path = join(folder, entry.name);
      if (entry.isDirectory()) await walk(path, key + '/');
      else if (entry.isFile()) files[key] = await fileHash(path);
      else throw new Error('语音组件包含意外文件类型。');
    }
  }
  await walk(voice);
  const { version } = JSON.parse(await readFile(join(voice, 'node_modules/onnxruntime-node/package.json'), 'utf8'));
  await writeFile(join(voice, 'component.json'), JSON.stringify({ format: 1, name: 'xon-voice', version, platform: 'linux-x64', files }, null, 2) + '\n');
  return { ...await pack({ parent: staging, entry: 'voice' }, 'xon-voice-linux-x64', output), version, manifestSha256: await fileHash(join(voice, 'component.json')) };
}
