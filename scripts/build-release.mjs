// Build the Xon application and its locked upstream dependency plan on Linux x64.
import { mkdir, mkdtemp, readFile, writeFile, cp, rm, chmod } from 'node:fs/promises';
import { join, resolve, dirname } from 'node:path';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';
import { createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { installerRepositoryLine, officialRepository, releaseVersion } from './xon/release-version.mjs';
import { nodeVersion } from './xon/runtime.mjs';
import { dependencyPlan } from './release-dependency-plan.mjs';
import { buildInstaller } from './build-installer.mjs';

const source = fileURLToPath(new URL('../', import.meta.url));
function run(binary, args, options = {}) {
  const result = spawnSync(binary, args, { stdio: 'inherit', ...options });
  if (result.status !== 0) throw new Error(`发布构建步骤失败：${binary}`);
}
const values = {};
for (let i = 2; i < process.argv.length; i += 2) {
  if (!['--version', '--repository', '--output'].includes(process.argv[i]) || !process.argv[i + 1]) throw new Error('Usage: node scripts/build-release.mjs --version 0.1.0 --repository owner/repo [--output directory]');
  values[process.argv[i]] = process.argv[i + 1];
}
const { version } = releaseVersion(values['--version']);
const repository = values['--repository'];
if (!/^[A-Za-z0-9][A-Za-z0-9_.-]*\/[A-Za-z0-9][A-Za-z0-9_.-]*$/.test(repository ?? '')) throw new Error('需要有效的 GitHub owner/repo。');
if (process.platform !== 'linux' || process.arch !== 'x64') throw new Error('请在 Linux x64 构建发布包。');
const output = resolve(values['--output'] ?? join(source, 'artifacts/releases', version));
const temporary = await mkdtemp(join(tmpdir(), 'xon-release-'));
try {
  const packageRoot = join(temporary, 'xon'); await mkdir(packageRoot);
  const lock = JSON.parse(await readFile(join(source, 'package-lock.json'), 'utf8'));
  const dependencies = dependencyPlan(lock);
  run(process.execPath, [join(source, 'node_modules/typescript/bin/tsc'), '-p', join(source, 'server/tsconfig.json')]);
  await writeFile(join(packageRoot, 'package.json'), JSON.stringify({ private: true, type: 'module' }) + '\n');
  const paths = ['server/dist/src', 'scripts/xon', 'scripts/xon.mjs', 'scripts/install-release.mjs', 'scripts/server-process.mjs', 'scripts/setup-livekit.mjs', 'scripts/export-runtime-env.mjs', 'bin/xon'];
  for (const path of paths) {
    await mkdir(dirname(join(packageRoot, path)), { recursive: true }); await cp(join(source, path), join(packageRoot, path), { recursive: true });
  }
  await chmod(join(packageRoot, 'bin/xon'), 0o755);
  const commit = spawnSync('git', ['rev-parse', 'HEAD'], { cwd: source, encoding: 'utf8' });
  const { schemaVersion } = await import(new URL('../server/dist/src/storage/migrations.js', import.meta.url));
  await mkdir(output, { recursive: true });
  const bootstrap = await buildInstaller(source, output);
  const manifest = { format: 4, version, repository, platform: 'linux-x64', nodeVersion,
    dependencies, installer: bootstrap,
    databaseSchema: schemaVersion, sourceCommit: commit.status === 0 ? commit.stdout.trim() : null };
  await writeFile(join(packageRoot, 'release.json'), JSON.stringify(manifest, null, 2) + '\n');
  const installerSource = await readFile(join(source, 'install.sh'), 'utf8');
  const defaultLine = installerRepositoryLine(officialRepository);
  if (!installerSource.split('\n').includes(defaultLine)) throw new Error('安装脚本缺少官方默认仓库。');
  const installer = installerSource.replace('\n' + defaultLine + '\n', '\n' + installerRepositoryLine(repository) + '\n');
  await writeFile(join(packageRoot, 'install.sh'), installer, { mode: 0o755 });
  await mkdir(output, { recursive: true });
  const asset = 'xon-server-linux-x64.tar.gz', destination = join(output, asset);
  run('tar', ['-czf', destination, '-C', temporary, 'xon']);
  const digest = createHash('sha256').update(await readFile(destination)).digest('hex');
  await writeFile(`${destination}.sha256`, `${digest}  ${asset}\n`);
  const sidecar = Buffer.from(JSON.stringify({ format: manifest.format, version, repository, platform: manifest.platform,
    dependencies, installer: bootstrap, server: { asset, sha256: digest } }, null, 2) + '\n');
  await writeFile(join(output, 'xon-install.json'), sidecar);
  await writeFile(join(output, 'xon-install.json.sha256'), `${createHash('sha256').update(sidecar).digest('hex')}  xon-install.json\n`);
  await writeFile(join(output, 'install.sh'), installer, { mode: 0o755 });
  console.log(`发布文件已生成：${output}`);
} finally { await rm(temporary, { recursive: true, force: true }); }
