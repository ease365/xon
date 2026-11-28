// Publish only the latest stable release's generated installer to the Raw branch.
import { createHash } from 'node:crypto';
import { pathToFileURL } from 'node:url';

export async function publishInstaller({ repository, token, request = fetch }) {
  if (!/^[A-Za-z0-9][A-Za-z0-9_.-]*\/[A-Za-z0-9][A-Za-z0-9_.-]*$/.test(repository ?? '') || !token) {
    throw new Error('需要有效的 GITHUB_REPOSITORY 和 GH_TOKEN。');
  }
  const prefix = `https://api.github.com/repos/${repository}`;
  async function api(path, { method = 'GET', body, raw = false } = {}) {
    const response = await request(`${prefix}${path}`, {
      method,
      headers: {
        accept: raw ? 'application/octet-stream' : 'application/vnd.github+json',
        authorization: `Bearer ${token}`,
        'content-type': 'application/json',
        'x-github-api-version': '2026-03-10',
      },
      ...(body ? { body: JSON.stringify(body) } : {}),
      signal: AbortSignal.timeout(30000),
    });
    if (!response.ok) throw new Error(`GitHub 请求失败（${response.status}）：${method} ${path}`);
    return raw ? response.text() : response.json();
  }
  const release = await api('/releases/latest');
  if (release.draft || release.prerelease || !/^server-v\d+\.\d+\.\d+$/.test(release.tag_name ?? '')) {
    throw new Error('Raw 安装入口仅接受正式的 server-vX.Y.Z Release。');
  }
  const names = ['install.sh', 'xon-server-linux-x64.tar.gz', 'xon-server-linux-x64.tar.gz.sha256'];
  for (const name of names) {
    if (release.assets?.filter(asset => asset.name === name && asset.state === 'uploaded').length !== 1) {
      throw new Error(`正式 Release 缺少完整资产：${name}`);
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
    if (!commit.message.startsWith('Publish Xon raw installer: server-v') || tree.truncated || tree.tree.length !== 1 ||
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
