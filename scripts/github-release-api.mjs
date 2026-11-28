export function githubReleaseApi({ repository, token, request = fetch }) {
  if (!/^[A-Za-z0-9][A-Za-z0-9_.-]*\/[A-Za-z0-9][A-Za-z0-9_.-]*$/.test(repository ?? '') || !token) {
    throw new Error('需要有效的 GITHUB_REPOSITORY 和 GH_TOKEN。');
  }
  return async function api(path, { method = 'GET', body, raw = false, optional = false, upload = false } = {}) {
    const binary = Buffer.isBuffer(body);
    const response = await request(`https://${upload ? 'uploads' : 'api'}.github.com/repos/${repository}${path}`, {
      method,
      headers: {
        accept: raw ? 'application/octet-stream' : 'application/vnd.github+json',
        authorization: `Bearer ${token}`,
        'content-type': binary ? 'application/octet-stream' : 'application/json',
        'x-github-api-version': '2026-03-10',
      },
      ...(body !== undefined ? { body: binary ? body : JSON.stringify(body) } : {}),
      signal: AbortSignal.timeout(upload ? 120000 : 30000),
    });
    if (optional && response.status === 404) return null;
    if (!response.ok) throw new Error(`GitHub 请求失败（${response.status}）：${method} ${path}`);
    if (response.status === 204) return null;
    return raw ? response.text() : response.json();
  };
}

// The tag lookup endpoint only guarantees published releases; list releases to resume drafts too.
export async function findRelease(api, tag) {
  for (let page = 1; page <= 100; page++) {
    const releases = await api(`/releases?per_page=100&page=${page}`);
    const release = releases.find(item => item.tag_name === tag);
    if (release) return release;
    if (releases.length < 100) return null;
  }
  throw new Error('Release 数量超出扫描范围，未修改发布状态。');
}
