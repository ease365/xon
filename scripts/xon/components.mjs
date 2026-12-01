import { access, mkdir, readFile, readlink, readdir, lstat, mkdtemp, rm, rename, symlink, cp } from 'node:fs/promises';
import { join, resolve, dirname } from 'node:path';
import { randomUUID } from 'node:crypto';
import { homedir } from 'node:os';
import { spawnSync } from 'node:child_process';
import { pathToFileURL } from 'node:url';
import { optionalJson } from './environment.mjs';
import { fileHash, downloadFile } from './download.mjs';
import { ensureUpstreamDependencies } from './upstream-dependencies.mjs';
import { componentCatalog, componentPlan } from './component-catalog.mjs';

export async function validateComponent(directory, expectedManifest, { name = 'xon-voice', packages = ['onnxruntime-node', 'onnxruntime-common'] } = {}) {
  if (expectedManifest && await fileHash(join(directory, 'component.json')) !== expectedManifest) throw new Error('依赖组件清单校验失败。');
  const manifest = JSON.parse(await readFile(join(directory, 'component.json'), 'utf8'));
  if (manifest.format !== 1 || manifest.name !== name || manifest.platform !== 'linux-x64' || !manifest.files || typeof manifest.files !== 'object') throw new Error('依赖组件声明无效。');
  const actual = [];
  async function walk(folder, prefix = '') {
    for (const entry of await readdir(folder, { withFileTypes: true })) {
      const key = prefix + entry.name, path = join(folder, entry.name);
      if (entry.isDirectory()) await walk(path, key + '/');
      else if (entry.isFile()) { if (key !== 'component.json') actual.push(key); }
      else throw new Error('依赖组件包含不支持的链接或文件类型。');
    }
  }
  await walk(directory);
  if (actual.length !== Object.keys(manifest.files).length) throw new Error('依赖组件文件不完整。');
  for (const file of actual) {
    if (!/^[a-f0-9]{64}$/.test(manifest.files[file] ?? '') || await fileHash(join(directory, file)) !== manifest.files[file]) throw new Error('依赖组件文件校验失败。');
  }
  for (const name of packages) if (!actual.includes(`node_modules/${name}/package.json`)) throw new Error('组件缺少运行依赖。');
  return manifest;
}

export async function ensureVoiceComponent(root, { announce = console.log, request = downloadFile, cacheOnly = false } = {}) {
  const release = await optionalJson(join(root, 'release.json'));
  if (release?.format === 3 || release?.format === 4) {
    if (release.format === 4) await ensureUpstreamDependencies(root, release.dependencies, 'voice', { announce, request, cacheOnly });
    else await ensureReleaseComponents(root, release.voiceComponents, { announce, request });
    const probe = spawnSync(process.execPath, [join(root, 'scripts/xon.mjs'), '_check-release', '--voice'], { stdio: 'ignore', timeout: 60000 });
    if (probe.status !== 0) throw new Error('语音运行库与当前环境不兼容，请检查系统和 Node.js 版本。');
    return;
  }
  if (!release || release.format === 1) {
    // Source checkouts and older complete releases already own their dependencies.
    const require = (await import('node:module')).createRequire(join(root, 'package.json'));
    require.resolve('onnxruntime-node');
    announce('✓ 连续语音运行库已存在，复用现有依赖。');
    return;
  }
  const descriptor = release.components?.voice;
  if (!descriptor || descriptor.asset !== 'xon-voice-linux-x64.tar.gz' || !/^[a-f0-9]{64}$/.test(descriptor.sha256 ?? '') || !/^[a-f0-9]{64}$/.test(descriptor.manifestSha256 ?? '') || !/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/.test(release.repository ?? '')) throw new Error('发布包缺少有效语音组件声明。');
  const { releaseVersion } = await import('./release-version.mjs');
  const tag = releaseVersion(release.version).tag;
  const cacheRoot = resolve(process.env.XON_COMPONENT_DIR ?? join(process.env.XON_INSTALL_DIR ?? join(homedir(), '.local/share/xon'), 'components'));
  await mkdir(cacheRoot, { recursive: true, mode: 0o700 });
  const destination = join(cacheRoot, `voice-${descriptor.sha256}`);
  let cached;
  for (const name of (await readdir(cacheRoot)).filter(name => name === `voice-${descriptor.sha256}` || name.startsWith(`voice-${descriptor.sha256}-`)).sort()) {
    try { await validateComponent(join(cacheRoot, name), descriptor.manifestSha256); cached = join(cacheRoot, name); break; } catch { /* Never execute damaged cached files. */ }
  }
  if (!cached) {
    const temp = await mkdtemp(join(cacheRoot, '.voice-download-'));
    try {
      const archive = join(temp, descriptor.asset);
      const testing = process.env.XON_INSTALL_TESTING === '1' && process.env.XON_TEST_RELEASE_BASE?.startsWith('http://127.0.0.1:');
      const base = testing ? process.env.XON_TEST_RELEASE_BASE : `https://github.com/${release.repository}/releases/download/${tag}`;
      await request(`${base}/${descriptor.asset}`, archive, { label: 'ONNX Runtime' });
      if (await fileHash(archive) !== descriptor.sha256) throw new Error('语音组件 SHA-256 不匹配，未启用。');
      const list = spawnSync('tar', ['-tzf', archive], { encoding: 'utf8' });
      if (list.status !== 0 || list.stdout.trim().split('\n').some(path => !/^voice(?:\/|$)/.test(path) || path.split('/').includes('..'))) throw new Error('语音组件压缩包路径无效。');
      if (spawnSync('tar', ['-xzf', archive, '--no-same-owner', '-C', temp]).status !== 0) throw new Error('语音组件解压失败。');
      await validateComponent(join(temp, 'voice'), descriptor.manifestSha256);
      // Never replace an existing cache in place: another installed version may use it.
      let target = destination;
      try { await access(target); target = `${destination}-${Date.now()}`; } catch {}
      await rename(join(temp, 'voice'), target);
      await linkVoice(root, target);
      announce('✓ 连续语音运行库下载、校验完成。');
      return;
    } finally { await rm(temp, { recursive: true, force: true }); }
  }
  await linkVoice(root, cached);
  announce('✓ 复用已校验的连续语音运行库，无需重复下载。');
}

async function linkVoice(root, component) {
  // Validate native compatibility before replacing either installed link.
  const check = spawnSync(process.execPath, ['--input-type=module', '-e', `await import(${JSON.stringify(pathToFileURL(join(component,'node_modules/onnxruntime-node/dist/index.js')).href)});`], { stdio: 'ignore' });
  if (check.status !== 0) throw new Error('语音运行库与当前环境不兼容，请检查系统和 Node.js 版本。');
  const changes = [];
  for (const name of ['onnxruntime-common', 'onnxruntime-node']) {
    const path = join(root, 'node_modules', name), target = join(component, 'node_modules', name);
    let old;
    try { old = await lstat(path); } catch (error) { if (error.code !== 'ENOENT') throw error; }
    if (old && !old.isSymbolicLink()) throw new Error('检测到现有语音运行库目录，保留原文件；请重新安装完整发布包后配置。');
    changes.push({ path, target, previous: old ? await readlink(path) : null });
  }
  const applied = [];
  try {
    for (const change of changes) {
      await replaceLink(change.path, change.target); applied.push(change);
    }
  } catch (error) {
    for (const change of applied.reverse()) {
      if (change.previous) await replaceLink(change.path, change.previous);
      else await rm(change.path, { force: true });
    }
    throw error;
  }
}

async function replaceLink(path, target) {
  const temporary = `${path}.next-${process.pid}-${Date.now()}`;
  await symlink(target, temporary);
  try { await rename(temporary, path); } finally { await rm(temporary, { force: true }); }
}

// Copy verified packages into the release so Node resolves shared dependencies
// normally. Cached files stay immutable and are never used through external links.
export async function ensureReleaseComponents(root, requested, { announce = console.log, request = downloadFile, archiveDirectory, cacheDirectory } = {}) {
  const release = await optionalJson(join(root, 'release.json'));
  if (release?.format !== 3) return;
  const plan = componentPlan(release, requested);
  const { releaseVersion } = await import('./release-version.mjs');
  const tag = releaseVersion(release.version).tag;
  if (!/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/.test(release.repository ?? '')) throw new Error('组件仓库声明无效。');
  const cacheRoot = resolve(cacheDirectory ?? process.env.XON_COMPONENT_DIR ?? join(process.env.XON_INSTALL_DIR ?? join(homedir(), '.local/share/xon'), 'components'));
  await mkdir(cacheRoot, { recursive: true, mode: 0o700 });
  const prepared = [];
  for (const key of plan) {
    const descriptor = release.components[key], label = componentCatalog[key].label;
    const expected = { name: `xon-${key}`, packages: descriptor.packages };
    const prefix = `${key}-${descriptor.sha256}`;
    let cached, manifest;
    for (const entry of (await readdir(cacheRoot)).filter(name => name === prefix || name.startsWith(prefix + '-')).sort()) {
      try { manifest = await validateComponent(join(cacheRoot, entry), descriptor.manifestSha256, expected); cached = join(cacheRoot, entry); break; } catch { /* Repair into a new cache, never over an in-use directory. */ }
    }
    if (!cached) {
      const temp = await mkdtemp(join(cacheRoot, `.component-${key}-`));
      try {
        const archive = join(temp, descriptor.asset);
        let supplied = false;
        if (archiveDirectory) {
          try { await cp(join(archiveDirectory, descriptor.asset), archive); supplied = true; } catch (error) { if (error.code !== 'ENOENT') throw error; }
        }
        if (!supplied) {
          const testing = process.env.XON_INSTALL_TESTING === '1' && process.env.XON_TEST_RELEASE_BASE?.startsWith('http://127.0.0.1:');
          const base = testing ? process.env.XON_TEST_RELEASE_BASE : `https://github.com/${release.repository}/releases/download/${tag}`;
          await request(`${base}/${descriptor.asset}`, archive, { label });
        }
        if (await fileHash(archive) !== descriptor.sha256) throw new Error(`${label} SHA-256 不匹配，未安装。`);
        const options = { encoding: 'utf8', maxBuffer: 32 * 1024 * 1024 };
        const list = spawnSync('tar', ['-tzf', archive], options);
        const types = spawnSync('tar', ['-tvzf', archive], options);
        if (list.status !== 0 || types.status !== 0 || types.stdout.trim().split('\n').some(line => !/^[d-]/.test(line)) ||
            list.stdout.trim().split('\n').some(path => !/^component(?:\/|$)/.test(path) || path.split('/').includes('..'))) throw new Error('依赖组件压缩包路径或类型无效。');
        if (spawnSync('tar', ['-xzf', archive, '--no-same-owner', '-C', temp]).status !== 0) throw new Error('依赖组件解压失败。');
        manifest = await validateComponent(join(temp, 'component'), descriptor.manifestSha256, expected);
        cached = join(cacheRoot, prefix + '-' + randomUUID());
        await rename(join(temp, 'component'), cached);
      } finally { await rm(temp, { recursive: true, force: true }); }
    }
    prepared.push({ key, descriptor, directory: cached, manifest });
  }
  const stage = await mkdtemp(join(root, '.component-install-'));
  try {
    for (const { key, descriptor, directory, manifest } of prepared) {
      for (const name of descriptor.packages) {
        const target = join(root, 'node_modules', name);
        const exists = await lstat(target).catch(error => { if (error.code === 'ENOENT') return null; throw error; });
        if (exists) {
          if (!exists.isDirectory() || !await matchingPackage(target, name, manifest.files)) throw new Error(`已安装的 ${name} 文件已改变；请重新安装 Xon 修复。`);
          continue;
        }
        const temporary = join(stage, name);
        await mkdir(dirname(temporary), { recursive: true });
        await cp(join(directory, 'node_modules', name), temporary, { recursive: true });
        await mkdir(dirname(target), { recursive: true });
        try { await rename(temporary, target); }
        catch (error) {
          if (!['EEXIST', 'ENOTEMPTY'].includes(error.code) || !await matchingPackage(target, name, manifest.files)) throw error;
        }
      }
      announce(`✓ ${componentCatalog[key].label} 组件已就绪。`);
    }
  } finally { await rm(stage, { recursive: true, force: true }); }
}

async function matchingPackage(directory, name, files) {
  const prefix = `node_modules/${name}/`, actual = [];
  async function walk(path, relative = '') {
    for (const entry of await readdir(path, { withFileTypes: true })) {
      const file = relative + entry.name;
      if (entry.isDirectory()) { if (!await walk(join(path, entry.name), file + '/')) return false; }
      else if (entry.isFile()) actual.push(file);
      else return false;
    }
    return true;
  }
  if (!await walk(directory)) return false;
  const expected = Object.keys(files).filter(file => file.startsWith(prefix));
  if (actual.length !== expected.length) return false;
  for (const file of actual) if (files[prefix + file] !== await fileHash(join(directory, file))) return false;
  return true;
}
