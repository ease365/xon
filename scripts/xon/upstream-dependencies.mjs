import { createHash } from 'node:crypto';
import { createReadStream } from 'node:fs';
import { lstat, mkdir, mkdtemp, readFile, rename, rm } from 'node:fs/promises';
import { homedir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { spawnSync } from 'node:child_process';
import { downloadFile } from './download.mjs';
import { sameTree } from './same-tree.mjs';

const namePattern = /^(?:@[a-z0-9][a-z0-9._-]*\/)?[a-z0-9][a-z0-9._-]*$/;
const versionPattern = /^(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)(?:-[a-zA-Z0-9.-]+)?(?:\+[a-zA-Z0-9.-]+)?$/;
const integrityPattern = /^sha512-[a-zA-Z0-9+/]{86}==$/;
const packageRoot = path => path.split('/node_modules/', 1)[0];

export function validateDependencyPlan(plan) {
  if (!Array.isArray(plan?.base) || !plan.base.length || !Array.isArray(plan.voice) || !plan.voice.length) throw new Error('缺少发布依赖清单。');
  const seen = new Set();
  for (const group of [plan.base, plan.voice]) {
    const paths = new Set(group.map(entry => entry?.path));
    for (const { path, name, version, url, integrity } of group) {
      const nested = typeof path === 'string' && path.startsWith('node_modules/') && path.slice(13).split('/node_modules/');
      if (!nested || !nested.every(part => namePattern.test(part)) || nested.at(-1) !== name ||
          !versionPattern.test(version) || url !== `https://registry.npmjs.org/${name}/-/${name.split('/').at(-1)}-${version}.tgz` ||
          !integrityPattern.test(integrity) || seen.has(path) ||
          (nested.length > 1 && !paths.has(path.slice(0, path.lastIndexOf('/node_modules/'))))) {
        throw new Error('发布依赖路径、下载地址或校验值无效。');
      }
      seen.add(path);
    }
  }
  return plan;
}

async function integrityOf(path) {
  const hash = createHash('sha512');
  for await (const chunk of createReadStream(path)) hash.update(chunk);
  return 'sha512-' + hash.digest('base64');
}

export function upstreamFixtureUrl(url) {
  const endpoint = process.env.XON_INSTALL_TESTING === '1' && process.env.XON_TEST_UPSTREAM_BASE;
  if (!endpoint) return url;
  const mirror = new URL(endpoint);
  if (mirror.origin !== endpoint || mirror.protocol !== 'http:' || mirror.hostname !== '127.0.0.1' || mirror.username || mirror.password) throw new Error('上游测试下载仅允许 loopback。');
  const upstream = new URL(url);
  return mirror.origin + '/' + upstream.hostname + upstream.pathname;
}

export async function cacheNpmArchive(entry, cache, request = downloadFile, { cacheOnly = false } = {}) {
  const { url, integrity, name } = entry;
  const filename = Buffer.from(integrity.slice(7), 'base64').toString('hex') + '.tgz';
  const archive = join(cache, filename);
  try {
    if ((await lstat(archive)).isFile() && await integrityOf(archive) === integrity) return archive;
  } catch (error) { if (error.code !== 'ENOENT') throw error; }
  if (cacheOnly) throw new Error(`${name} 的已校验缓存缺失或损坏，请重新运行安装。`);
  const temp = await mkdtemp(join(cache, '.download-'));
  try {
    const file = join(temp, 'package.tgz');
    await request(upstreamFixtureUrl(url), file, { label: null });
    if (await integrityOf(file) !== integrity) throw new Error(`${name} npm 完整性校验失败。`);
    await rename(file, archive);
    return archive;
  } finally { await rm(temp, { recursive: true, force: true }); }
}

async function extract(entry, archive, destination) {
  const options = { encoding: 'utf8', maxBuffer: 32 * 1024 * 1024 };
  const listing = spawnSync('tar', ['--quoting-style=escape', '-tzf', archive], options);
  const types = spawnSync('tar', ['--quoting-style=escape', '-tvzf', archive], options);
  const paths = listing.stdout?.trimEnd().split('\n') ?? [];
  const prefix = paths[0]?.split('/')[0];
  // Some published npm tarballs (for example DefinitelyTyped) use the package basename.
  if (listing.status !== 0 || types.status !== 0 ||
      !['package', entry.name.split('/').at(-1)].includes(prefix) ||
      types.stdout.trimEnd().split('\n').some(line => !/^[d-]/.test(line)) ||
      paths.some(path => (path !== prefix && !path.startsWith(prefix + '/')) ||
        path.includes('\\') || path.split('/').some(part => part === '..' || part === '.'))) {
    throw new Error(`${entry.name} npm 归档包含不支持的路径或文件类型。`);
  }
  await mkdir(destination, { recursive: true });
  if (spawnSync('tar', ['-xzf', archive, '--strip-components=1', '--no-same-owner', '--no-same-permissions', '-C', destination], { stdio: 'ignore' }).status !== 0) {
    throw new Error(`${entry.name} npm 归档解压失败。`);
  }
  const metadata = JSON.parse(await readFile(join(destination, 'package.json'), 'utf8'));
  if (metadata.name !== entry.name || metadata.version !== entry.version) throw new Error(`${entry.name} npm 包身份与锁文件不一致。`);
}

export async function prefetchUpstreamDependencies(plan, group, { request = downloadFile, progress = () => {}, cacheOnly = false } = {}) {
  const entries = validateDependencyPlan(plan)[group];
  if (!entries) throw new Error('未知依赖分组。');
  const cache = resolve(process.env.XON_UPSTREAM_CACHE_DIR ??
    join(process.env.XON_INSTALL_DIR ?? join(homedir(), '.local/share/xon'), 'npm-cache'));
  await mkdir(cache, { recursive: true, mode: 0o700 });
  const archives = new Map();
  const unique = [...new Map(entries.map(entry => [entry.integrity, entry])).values()];
  let done = 0;
  progress(done, unique.length);
  for (let i = 0; i < unique.length; i += 8) {
    const results = await Promise.allSettled(unique.slice(i, i + 8).map(async entry => {
      archives.set(entry.integrity, await cacheNpmArchive(entry, cache, request, { cacheOnly }));
      progress(++done, unique.length);
    }));
    const failure = results.find(result => result.status === 'rejected');
    if (failure) throw failure.reason;
  }
  return archives;
}

export async function ensureUpstreamDependencies(root, plan, group, { announce = console.log, request = downloadFile, cacheOnly = false } = {}) {
  const entries = validateDependencyPlan(plan)[group];
  const stage = await mkdtemp(join(root, '.npm-install-'));
  const label = group === 'voice' ? 'LiveKit 连续语音依赖' : '服务端 npm 依赖';
  announce(`→ 准备${label}…`);
  try {
    const archives = await prefetchUpstreamDependencies(plan, group, { request, cacheOnly });
    // A parent tarball must be unpacked before any locked nested dependency.
    for (const entry of [...entries].sort((a, b) => a.path.length - b.path.length)) {
      await extract(entry, archives.get(entry.integrity), join(stage, entry.path));
    }
    const pending = [];
    for (const path of new Set(entries.map(entry => packageRoot(entry.path)))) {
      const source = join(stage, path), target = join(root, path);
      const exists = await lstat(target).catch(error => { if (error.code === 'ENOENT') return null; throw error; });
      if (!exists) pending.push({ source, target });
      else if (!await sameTree(source, target)) throw new Error(`已安装的 ${path} 文件已改变，请重新安装 Xon。`);
    }
    for (const { source, target } of pending) {
      await mkdir(dirname(target), { recursive: true });
      try { await rename(source, target); }
      catch (error) {
        if (!['EEXIST', 'ENOTEMPTY'].includes(error.code) || !await sameTree(source, target)) throw error;
      }
    }
    announce(`✓ ${label}已就绪。`);
  } finally { await rm(stage, { recursive: true, force: true }); }
}
