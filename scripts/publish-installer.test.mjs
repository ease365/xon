import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { publishInstaller } from './publish-installer.mjs';
import { releaseAssets, legacyReleaseAssets } from './xon/release-version.mjs';

function fixture(repository = 'example/xon') {
  const state = {
    release: {
      tag_name: 'v1.0.0', draft: false, prerelease: false,
      assets: releaseAssets
        .map((name, index) => ({ id: index + 1, name, state: 'uploaded' })),
    },
    installer: '#!/bin/sh\nrepo=${XON_REPO:-' + repository + '}\n',
    previous: null, message: '', entries: [], calls: [], conflict: false,
  };
  const options = {
    repository, token: 'test-token',
    async request(url, { method, headers, body }) {
      assert.ok(url.startsWith(`https://api.github.com/repos/${repository}/`));
      assert.equal(headers.authorization, 'Bearer test-token');
      const path = url.slice(`https://api.github.com/repos/${repository}`.length);
      const input = body ? JSON.parse(body) : null;
      state.calls.push({ path, method, input });
      const json = value => new Response(JSON.stringify(value));
      if (path === '/releases?per_page=100&page=1') return json(state.releases ?? [state.release]);
      if (path === `/releases/assets/${state.release.assets.find(asset => asset.name === 'install.sh').id}`) {
        assert.equal(headers.accept, 'application/octet-stream');
        return new Response(state.installer);
      }
      if (path === '/git/matching-refs/heads/install') {
        return json([{ ref: 'refs/heads/installer-unrelated', object: { sha: 'unrelated' } },
          ...(state.previous ? [{ ref: 'refs/heads/install', object: { sha: state.previous } }] : [])]);
      }
      if (path === `/git/commits/${state.previous}`) return json({ message: state.message, tree: { sha: 'existing-tree' } });
      if (path === '/git/trees/existing-tree') return json({ tree: state.entries, truncated: false });
      if (path === '/git/trees' && method === 'POST') {
        assert.deepEqual(input.tree.map(item => item.path), ['install.sh']);
        return json({ sha: 'new-tree' });
      }
      if (path === '/git/commits' && method === 'POST') return json({ sha: 'new-commit' });
      if (path === '/git/refs' || path === '/git/refs/heads/install') {
        if (state.conflict) return new Response('private response must not appear in errors', { status: 422 });
        return json({});
      }
      throw new Error(`Unexpected request: ${method} ${path}`);
    },
  };
  return { state, options };
}

test('publishes a repository-specific installer on an independent branch without modifying main', async () => {
  for (const repository of ['example/xon', 'another-owner/fork']) {
    const { state, options } = fixture(repository);
    assert.deepEqual(await publishInstaller(options), { changed: true, tag: 'v1.0.0' });
    const tree = state.calls.find(call => call.path === '/git/trees').input;
    assert.equal(tree.tree[0].content, state.installer);
    const commit = state.calls.find(call => call.path === '/git/commits').input;
    assert.deepEqual(commit.parents, []);
    assert.deepEqual(state.calls.at(-1), {
      path: '/git/refs', method: 'POST', input: { ref: 'refs/heads/install', sha: 'new-commit' },
    });
    assert.ok(!state.calls.some(call => call.path.includes('/heads/main')));
  }
});

test('legacy complete releases remain publishable while partial split releases are rejected', async () => {
  const { state, options } = fixture();
  state.release.assets = state.release.assets.slice(0, 6);
  assert.equal((await publishInstaller(options)).changed, true);
  const partial = fixture(); partial.state.release.assets.pop();
  await assert.rejects(publishInstaller(partial.options));
  assert.ok(partial.state.calls.every(call => call.method === 'GET'));
  const oldSplit=fixture();oldSplit.state.release.assets=legacyReleaseAssets.map((name,index)=>({id:index+1,name,state:'uploaded'}));
  assert.equal((await publishInstaller(oldSplit.options)).changed,true);
});

test('repeated publication is idempotent and a changed installer preserves branch history without force', async () => {
  const { state, options } = fixture();
  state.previous = 'old-commit';
  state.message = 'Publish Xon raw installer: v0.9.0';
  const sha = createHash('sha1').update(`blob ${Buffer.byteLength(state.installer)}\0`).update(state.installer).digest('hex');
  state.entries = [{ path: 'install.sh', mode: '100644', type: 'blob', sha }];
  assert.equal((await publishInstaller(options)).changed, false);
  assert.ok(state.calls.every(call => call.method === 'GET'));
  state.installer += '# updated release\n';
  assert.equal((await publishInstaller(options)).changed, true);
  assert.deepEqual(state.calls.find(call => call.path === '/git/commits').input.parents, ['old-commit']);
  assert.deepEqual(state.calls.at(-1).input, { sha: 'new-commit', force: false });
});

test('drafts, incomplete assets and unrendered or wrong-repository installers never write refs', async () => {
  const cases = [
    state => { state.release.draft = true; },
    state => { state.release.tag_name = 'v1.0.0-alpha.1'; },
    state => { state.release.tag_name = 'mobile-v1.0.0'; },
    state => { state.release.assets.pop(); },
    state => { state.release.assets[0].state = 'new'; },
    state => { state.installer = '#!/bin/sh\nrepo=${XON_REPO:-__XON_REPOSITORY__}\n'; },
    state => { state.installer = '#!/bin/sh\nrepo=${XON_REPO:-different/repo}\n'; },
  ];
  for (const change of cases) {
    const { state, options } = fixture();
    change(state);
    await assert.rejects(publishInstaller(options));
    assert.ok(state.calls.every(call => call.method === 'GET'));
  }
});

test('refuses to overwrite an unrelated install branch or a concurrent update', async () => {
  const { state, options } = fixture();
  state.previous = 'old-commit';
  state.message = 'Human-maintained branch';
  await assert.rejects(publishInstaller(options), /拒绝覆盖/);
  assert.ok(state.calls.every(call => call.method === 'GET'));
  state.message = 'Publish Xon raw installer: v0.9.0';
  state.entries = [{ path: 'project.txt', mode: '100644', type: 'blob', sha: 'other-file' }];
  await assert.rejects(publishInstaller(options), /拒绝覆盖/);
  state.entries = [{ path: 'install.sh', mode: '100644', type: 'blob', sha: 'older-installer' }];
  state.conflict = true;
  await assert.rejects(publishInstaller(options), error => {
    assert.match(error.message, /422/);
    assert.ok(!error.message.includes('private response'));
    assert.ok(!error.message.includes(options.token));
    return true;
  });
  assert.equal(state.calls.at(-1).input.force, false);
});

test('bootstraps the Raw entry from Alpha releases and prefers stable versions when available', async () => {
  const { state, options } = fixture();
  state.release.tag_name = 'v0.0.1-alpha.1';
  state.release.prerelease = true;
  assert.deepEqual(await publishInstaller(options), { changed: true, tag: 'v0.0.1-alpha.1' });
  state.releases = [state.release, { ...state.release, tag_name: 'v1.9.0', prerelease: false },
    { ...state.release, tag_name: 'v1.10.0', prerelease: false },
    { ...state.release, tag_name: 'v2.0.0-alpha.1', prerelease: true }];
  assert.equal((await publishInstaller(options)).tag, 'v1.10.0');
});
