import { access, mkdir, readFile, readlink, readdir, lstat, mkdtemp, rm, rename, symlink } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { homedir } from 'node:os';
import { spawnSync } from 'node:child_process';
import { pathToFileURL } from 'node:url';
import { optionalJson } from './environment.mjs';
import { fileHash, downloadFile } from './download.mjs';

export async function validateComponent(directory, expectedManifest) {
  if (expectedManifest && await fileHash(join(directory, 'component.json')) !== expectedManifest) throw new Error('语音组件清单校验失败。');
  const manifest = JSON.parse(await readFile(join(directory, 'component.json'), 'utf8'));
  if (manifest.format !== 1 || manifest.name !== 'xon-voice' || manifest.platform !== 'linux-x64' || !manifest.files || typeof manifest.files !== 'object') throw new Error('语音组件声明无效。');
  const actual = [];
  async function walk(folder, prefix = '') {
    for (const entry of await readdir(folder, { withFileTypes: true })) {
      const key = prefix + entry.name, path = join(folder, entry.name);
      if (entry.isDirectory()) await walk(path, key + '/');
      else if (entry.isFile()) { if (key !== 'component.json') actual.push(key); }
      else throw new Error('语音组件包含不支持的链接或文件类型。');
    }
  }
  await walk(directory);
  if (actual.length !== Object.keys(manifest.files).length) throw new Error('语音组件文件不完整。');
  for (const file of actual) {
    if (!/^[a-f0-9]{64}$/.test(manifest.files[file] ?? '') || await fileHash(join(directory, file)) !== manifest.files[file]) throw new Error('语音组件文件校验失败。');
  }
  for (const name of ['onnxruntime-node', 'onnxruntime-common']) if (!actual.includes(`node_modules/${name}/package.json`)) throw new Error('语音组件缺少运行依赖。');
  return manifest;
}

export async function ensureVoiceComponent(root, { announce = console.log, request = downloadFile } = {}) {
  const release = await optionalJson(join(root, 'release.json'));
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
