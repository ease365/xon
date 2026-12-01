// Prefer stable releases; bootstrap the Raw entry from an Alpha when no stable release exists.
import { createHash } from 'node:crypto';
import { pathToFileURL } from 'node:url';
import { githubReleaseApi } from './github-release-api.mjs';
import { releaseVersion, compareVersions, releaseAssets, legacyReleaseAssets } from './xon/release-version.mjs';

export async function publishInstaller({ repository, token, request = fetch }) {
  const api = githubReleaseApi({ repository, token, request });
  const candidates = [];
  for (let page = 1; ; page++) {
    const releases = await api(`/releases?per_page=100&page=${page}`);
    for (const release of releases) {
      if (release.draft) continue;
      let version;
      try { version = releaseVersion(release.tag_name); } catch { continue; }
      if (release.tag_name !== version.tag || release.prerelease !== version.prerelease) continue;
      candidates.push(release);
    }
    if (releases.length < 100) break;
    if (page >= 100) throw new Error('Release 数量超出扫描范围，未更新安装入口。');
  }
  const stable = candidates.filter(release => !release.prerelease);
  const release = (stable.length ? stable : candidates).sort((a, b) => compareVersions(b.tag_name, a.tag_name))[0];
  if (!release) throw new Error('没有可用的已发布 Xon Release。');
  // Keep already-published complete/ONNX-only releases usable; new component
  // releases must contain the sidecar and every dependency asset together.
  const split = release.assets?.some(asset => asset.name.startsWith('xon-node-') || asset.name.startsWith('xon-voice-'));
  const granular = release.assets?.some(asset => releaseAssets.slice(8).includes(asset.name));
  for (const name of granular ? releaseAssets : split ? legacyReleaseAssets : legacyReleaseAssets.slice(0, 6)) {
    if (release.assets?.filter(asset => asset.name === name && asset.state === 'uploaded').length !== 1) {
      throw new Error(`Release 缺少完整资产：${name}`);
    }
  }
  const asset = release.assets.find(asset => asset.name === 'install.sh');
  if (!Number.isSafeInteger(asset.id) || asset.id <= 0) throw new Error('安装器资产 ID 无效。');
  const installer = await api(`/releases/assets/${asset.id}`, { raw: true });
  if (!installer.startsWith('#!/bin/sh\n') || installer.includes('__XON_REPOSITORY__') ||
      !installer.split('\n').includes('repo=${XON_REPO:-' + repository + '}')) {
    throw new Error('Release 安装器未正确填入当前仓库地址。');
  }
  const ref = 'refs/heads/install';
  const refs = await api('/git/matching-refs/heads/install');
  const previous = refs.find(item => item.ref === ref)?.object.sha;
  const message = `Publish Xon raw installer: ${release.tag_name}`;
  const blob = createHash('sha1').update(`blob ${Buffer.byteLength(installer)}\0`).update(installer).digest('hex');
  if (previous) {
    const commit = await api(`/git/commits/${previous}`);
    const tree = await api(`/git/trees/${commit.tree.sha}`);
    if (!commit.message.startsWith('Publish Xon raw installer: v') || tree.truncated || tree.tree.length !== 1 ||
        tree.tree[0].path !== 'install.sh' || tree.tree[0].type !== 'blob' || tree.tree[0].mode !== '100644') {
      throw new Error('install 分支不是 Xon 自动维护的安装入口，拒绝覆盖。');
    }
    if (tree.tree[0].sha === blob) return { changed: false, tag: release.tag_name };
  }
  const tree = await api('/git/trees', {
    method: 'POST', body: { tree: [{ path: 'install.sh', mode: '100644', type: 'blob', content: installer }] },
  });
  const commit = await api('/git/commits', {
    method: 'POST', body: { message, tree: tree.sha, parents: previous ? [previous] : [] },
  });
  // Refuse a concurrent branch update instead of force-pushing over it.
  await api(previous ? '/git/refs/heads/install' : '/git/refs', {
    method: previous ? 'PATCH' : 'POST',
    body: previous ? { sha: commit.sha, force: false } : { ref, sha: commit.sha },
  });
  return { changed: true, tag: release.tag_name };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    const result = await publishInstaller({ repository: process.env.GITHUB_REPOSITORY, token: process.env.GH_TOKEN });
    console.log(`${result.changed ? '已更新' : '已是最新'} Raw 安装入口：${result.tag}`);
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
  }
}
