import { mkdtemp, mkdir, cp, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { spawnSync } from 'node:child_process';
import { fileHash } from './xon/download.mjs';

// A small Xon-only helper lets dependency downloads precede the server archive.
export async function buildInstaller(source, output, plan) {
  const temporary = await mkdtemp(join(tmpdir(), 'xon-installer-'));
  try {
    await mkdir(join(temporary, 'installer'));
    for (const file of ['prepare-dependencies.mjs', 'upstream-dependencies.mjs', 'download.mjs', 'same-tree.mjs', 'environment.mjs', 'install-output.mjs']) {
      await cp(join(source, 'scripts/xon', file), join(temporary, 'installer', file));
    }
    await writeFile(join(temporary, 'installer/plan.json'), JSON.stringify(plan, null, 2) + '\n');
    const asset = 'xon-installer.tar.gz', archive = join(output, asset);
    if (spawnSync('tar', ['-czf', archive, '-C', temporary, 'installer']).status !== 0) throw new Error('安装引导打包失败。');
    const sha256 = await fileHash(archive);
    await writeFile(archive + '.sha256', `${sha256}  ${asset}\n`);
    return { asset, sha256 };
  } finally { await rm(temporary, { recursive: true, force: true }); }
}
