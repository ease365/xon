// Build on Linux x64. The target machine only downloads this verified bundle;
// it needs neither npm, Git nor a system Node installation.
import { mkdir, mkdtemp, readFile, writeFile, cp, rm, chmod } from 'node:fs/promises';
import { join, resolve, dirname } from 'node:path';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';
import { createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { releaseVersion } from './xon/release-version.mjs';
import { nodeVersion } from './xon/runtime.mjs';
import { pruneClaudeExecutable, pack } from './release-components.mjs';
import { splitDependencies } from './split-release-dependencies.mjs';
import { componentKeys, requiredComponents, voiceComponents } from './xon/component-catalog.mjs';
import { ensureReleaseComponents } from './xon/components.mjs';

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
  const archive = `node-v${nodeVersion}-linux-x64.tar.xz`;
  const base = `https://nodejs.org/dist/v${nodeVersion}`;
  const download = file => run('curl', ['--proto', '=https', '--proto-redir', '=https', '-fsSL', '--connect-timeout', '15', '--max-time', '600', '--retry', '2', `${base}/${file}`, '-o', join(temporary, file)]);
  download('SHASUMS256.txt');
  const checks = await readFile(join(temporary, 'SHASUMS256.txt'), 'utf8');
  const expected = checks.split('\n').find(line => line.endsWith(`  ${archive}`))?.split(/\s+/)[0];
  const cache = resolve(process.env.XON_RELEASE_CACHE_DIR ?? join(source, 'artifacts/release-cache'));
  await mkdir(cache, { recursive: true });
  let cached;
  try { cached = await readFile(join(cache, archive)); } catch (error) { if (error.code !== 'ENOENT') throw error; }
  if (cached && createHash('sha256').update(cached).digest('hex') === expected) await writeFile(join(temporary, archive), cached);
  else download(archive);
  const actual = createHash('sha256').update(await readFile(join(temporary, archive))).digest('hex');
  if (!expected || actual !== expected) throw new Error('Node.js 官方安装包校验失败。');
  await cp(join(temporary, archive), join(cache, archive));
  const runtime = join(packageRoot, 'runtime'); await mkdir(runtime);
  run('tar', ['-xJf', join(temporary, archive), '--strip-components=1', '-C', runtime]);
  const node = join(runtime, 'bin/node'), npm = join(runtime, 'lib/node_modules/npm/bin/npm-cli.js');
  run(process.execPath, [join(source, 'node_modules/typescript/bin/tsc'), '-p', join(source, 'server/tsconfig.json')]);
  for (const path of ['package.json', 'package-lock.json', 'server/package.json', 'relay/package.json']) {
    await mkdir(dirname(join(packageRoot, path)), { recursive: true }); await cp(join(source, path), join(packageRoot, path));
  }
  const env = { ...process.env, PATH: `${dirname(node)}:${process.env.PATH ?? ''}`, ONNXRUNTIME_NODE_INSTALL: 'skip' };
  run(node, [npm, 'ci', '--omit=dev', '--no-audit', '--no-fund'], { cwd: packageRoot, env });
  await rm(join(packageRoot, 'node_modules/.bin'), { recursive: true, force: true });
  // Retain bundled runtime license; npm and headers are build-only.
  await rm(join(runtime, 'lib'), { recursive: true }); await rm(join(runtime, 'include'), { recursive: true });
  for (const name of ['npm', 'npx', 'corepack']) await rm(join(runtime, 'bin', name), { force: true });
  await rm(join(runtime, 'share'), { recursive: true, force: true });
  await pruneClaudeExecutable(packageRoot);
  await mkdir(output, { recursive: true });
  const nodeComponent = await pack({ parent: packageRoot, entry: 'runtime' }, 'xon-node-linux-x64', output);
  const dependencyComponents = await splitDependencies(packageRoot, temporary, output);
  const paths = ['server/dist/src', 'scripts/xon', 'scripts/xon.mjs', 'scripts/install-release.mjs', 'scripts/server-process.mjs', 'scripts/setup-livekit.mjs', 'scripts/export-runtime-env.mjs', 'bin/xon'];
  for (const path of paths) {
    await mkdir(dirname(join(packageRoot, path)), { recursive: true }); await cp(join(source, path), join(packageRoot, path), { recursive: true });
  }
  await chmod(join(packageRoot, 'bin/xon'), 0o755);
  const commit = spawnSync('git', ['rev-parse', 'HEAD'], { cwd: source, encoding: 'utf8' });
  const { schemaVersion } = await import(new URL('../server/dist/src/storage/migrations.js', import.meta.url));
  const manifest = { format: 3, version, repository, platform: 'linux-x64', nodeVersion,
    components: { node: { ...nodeComponent, version: nodeVersion }, ...dependencyComponents }, requiredComponents, voiceComponents,
    databaseSchema: schemaVersion, sourceCommit: commit.status === 0 ? commit.stdout.trim() : null };
  await writeFile(join(packageRoot, 'release.json'), JSON.stringify(manifest, null, 2) + '\n');
  const installer = (await readFile(join(source, 'install.sh'), 'utf8')).replaceAll('__XON_REPOSITORY__', repository);
  await writeFile(join(packageRoot, 'install.sh'), installer, { mode: 0o755 });
  run(node, [join(packageRoot, 'scripts/xon.mjs'), '_check-release'], { cwd: packageRoot, env });
  await ensureReleaseComponents(packageRoot, componentKeys, { archiveDirectory: output, cacheDirectory: join(temporary, 'component-cache'), announce() {} });
  run(node, [join(packageRoot, 'scripts/xon.mjs'), '_check-release', '--required'], { cwd: packageRoot, env });
  run(node, [join(packageRoot, 'scripts/xon.mjs'), '_check-release', '--voice'], { cwd: packageRoot, env });
  for (const descriptor of Object.values(dependencyComponents)) for (const name of descriptor.packages) await rm(join(packageRoot, 'node_modules', name), { recursive: true });
  await rm(runtime, { recursive: true });
  await mkdir(output, { recursive: true });
  const asset = 'xon-server-linux-x64.tar.gz', destination = join(output, asset);
  run('tar', ['-czf', destination, '-C', temporary, 'xon']);
  const digest = createHash('sha256').update(await readFile(destination)).digest('hex');
  await writeFile(`${destination}.sha256`, `${digest}  ${asset}\n`);
  const sidecar = Buffer.from(JSON.stringify({ ...manifest, server: { asset, sha256: digest } }, null, 2) + '\n');
  await writeFile(join(output, 'xon-release.json'), sidecar);
  await writeFile(join(output, 'xon-release.json.sha256'), `${createHash('sha256').update(sidecar).digest('hex')}  xon-release.json\n`);
  await writeFile(join(output, 'install.sh'), installer, { mode: 0o755 });
  console.log(`发布文件已生成：${output}`);
} finally { await rm(temporary, { recursive: true, force: true }); }
