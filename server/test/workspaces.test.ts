import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, writeFile, readFile, realpath, rm, stat, symlink, rename, chmod } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { WorkspaceRegistry } from '../src/workspaces.js';
import { loadConfig, type Config } from '../src/config.js';
import { Store } from '../src/storage/store.js';
import { Coordinator } from '../src/domain/coordinator.js';
import { buildServer } from '../src/api/server.js';
import { FakeAdapter, until } from './helpers.js';

async function fixture(t: test.TestContext) {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'xon-workspaces-')));
  const configFile = join(root, 'config.json');
  const config: Config = { host: '127.0.0.1', port: 8765, claudeBinary: '/usr/bin/claude', dataDir: root, tls: { key: '/test.key', cert: '/test.crt' }, workspaces: [] };
  await writeFile(configFile, JSON.stringify(config));
  const registry = new WorkspaceRegistry(configFile, config.workspaces);
  t.after(() => rm(root, { recursive: true, force: true }));
  return { root, configFile, config, registry };
}

test('a paired phone can immediately create one folder without registering a project', async t => {
  const { root, configFile, config, registry } = await fixture(t);
  const store = new Store(':memory:');
  const coordinator = new Coordinator(store, config.workspaces, new FakeAdapter());
  const app = await buildServer(coordinator, undefined, undefined, registry);
  t.after(async () => { await app.close(); store.close(); });
  const headers = { authorization: `Bearer ${store.pair(store.newPairing().secret, 'Phone').token}` };
  const url = '/v1/directories';
  const name = '新文件夹';
  const path = join(root, name);
  const payload = { parent: root, name };
  assert.equal((await app.inject({ url, method: 'POST', payload })).statusCode, 401);
  await assert.rejects(stat(path), { code: 'ENOENT' });
  assert.equal((await app.inject({ url: '/v1/host', headers })).json().capabilities.directoryCreation, true);

  for (const invalid of ['.', '..', '../escape', 'a/b', 'a\\b', 'a\0b', '名字'.repeat(50)]) {
    const result = await app.inject({ url, method: 'POST', headers, payload: { parent: root, name: invalid } });
    assert.equal(result.statusCode, 400);
    assert.equal(result.json().error, 'invalid_directory_name');
  }
  const missing = await app.inject({ url, method: 'POST', headers, payload: { parent: path, name: 'child' } });
  assert.equal(missing.statusCode, 404);
  await assert.rejects(stat(path), { code: 'ENOENT' });

  const attempts = await Promise.all([
    app.inject({ url, method: 'POST', headers, payload }),
    app.inject({ url, method: 'POST', headers, payload }),
  ]);
  assert.deepEqual(attempts.map(response => response.statusCode).sort(), [201, 409]);
  assert.deepEqual(attempts.find(response => response.statusCode === 201)!.json(), { name, path });
  assert.equal(attempts.find(response => response.statusCode === 409)!.json().error, 'directory_exists');
  assert.equal((await stat(path)).isDirectory(), true);
  const listed = await app.inject({ url: `${url}?path=${encodeURIComponent(root)}`, headers });
  assert.deepEqual(listed.json().directories, [{ name, path }]);
  assert.deepEqual((await loadConfig(configFile)).workspaces, []);

  const existingFile = join(root, 'keep.txt');
  await writeFile(existingFile, 'original');
  const conflict = await app.inject({ url, method: 'POST', headers, payload: { parent: root, name: 'keep.txt' } });
  assert.equal(conflict.statusCode, 409);
  assert.equal(await readFile(existingFile, 'utf8'), 'original');

  const registered = await app.inject({ url: '/v1/workspaces', method: 'POST', headers, payload: { id: 'folder-project', name, path, create: false } });
  assert.equal(registered.statusCode, 201);
  assert.deepEqual((await loadConfig(configFile)).workspaces.map(workspace => workspace.path), [path]);
});

test('authenticated directory selection and workspace registration work immediately and survive restart', async t => {
  const { root, configFile, config, registry } = await fixture(t);
  await mkdir(join(root, 'existing'));
  await mkdir(join(root, '.hidden'));
  await writeFile(join(root, 'existing', 'keep.txt'), 'original');
  const store = new Store(':memory:'), adapter = new FakeAdapter();
  const coordinator = new Coordinator(store, config.workspaces, adapter);
  const app = await buildServer(coordinator, undefined, undefined, registry);
  t.after(async () => { await app.close(); store.close(); });
  const headers = { authorization: `Bearer ${store.pair(store.newPairing().secret, 'Phone').token}` };
  const payload = { id: 'new-project', name: '新项目', path: join(root, '新项目'), create: true };
  assert.equal((await app.inject({ url: `/v1/directories?path=${encodeURIComponent(root)}` })).statusCode, 401);
  assert.equal((await app.inject({ method: 'POST', url: '/v1/workspaces', payload })).statusCode, 401);
  assert.equal((await stat(root)).isDirectory(), true);
  const listing = await app.inject({ url: `/v1/directories?path=${encodeURIComponent(root)}`, headers });
  assert.deepEqual(listing.json().directories, [{ name: 'existing', path: join(root, 'existing') }]);
  assert.equal((await app.inject({ url: '/v1/host', headers })).json().capabilities.workspaceManagement, true);
  const created = await app.inject({ method: 'POST', url: '/v1/workspaces', headers, payload });
  assert.equal(created.statusCode, 201);
  assert.equal((await stat(payload.path)).isDirectory(), true);
  assert.equal((await stat(configFile)).mode & 0o777, 0o600);
  assert.equal((await app.inject({ method: 'POST', url: '/v1/workspaces', headers, payload })).statusCode, 200);
  assert.equal((await loadConfig(configFile)).workspaces.length, 1);
  const conversation = await app.inject({ method: 'POST', url: '/v1/conversations', headers, payload: { workspaceId: payload.id, title: 'Test' } });
  const run = await app.inject({ method: 'POST', url: `/v1/conversations/${conversation.json().id}/runs`, headers, payload: { clientRequestId: 'first', text: 'Hello' } });
  assert.equal(run.statusCode, 202);
  await until(() => adapter.calls.length === 1);
  assert.equal(adapter.calls[0]!.cwd, payload.path);
  const existing = { id: 'existing', name: '已有项目', path: join(root, 'existing'), create: false };
  assert.equal((await app.inject({ method: 'POST', url: '/v1/workspaces', headers, payload: existing })).statusCode, 201);
  assert.equal(store.run(run.json().run.id).status, 'running');
  assert.equal(await readFile(join(root, 'existing', 'keep.txt'), 'utf8'), 'original');
  assert.equal((await app.inject({ url: '/v1/workspaces', headers })).json().workspaces.length, 2);
  const restarted = await loadConfig(configFile);
  assert.deepEqual(restarted.workspaces, config.workspaces);
});

test('duplicate, aliased, invalid and conflicting directories do not overwrite data', async t => {
  const { root, registry } = await fixture(t);
  const path = join(root, 'existing');
  await mkdir(path);
  await writeFile(join(path, 'keep.txt'), 'original');
  const input = { id: 'one', name: 'One', path, create: true };
  await assert.rejects(registry.add(input), { code: 'directory_exists' });
  await registry.add({ ...input, create: false });
  await symlink(path, join(root, 'alias'));
  await assert.rejects(registry.add({ ...input, id: 'two', path: join(root, 'alias'), create: false }), { code: 'workspace_already_registered' });
  await assert.rejects(registry.add({ ...input, name: 'Other', create: false }), { code: 'workspace_conflict' });
  await assert.rejects(registry.add({ ...input, id: 'three', path: 'relative', create: true }), { code: 'invalid_directory' });
  await assert.rejects(registry.add({ ...input, id: 'three', path: root + '/..', create: true }), { code: 'invalid_directory' });
  await assert.rejects(registry.add({ ...input, id: 'three', path: join(root, 'missing'), create: false }), { code: 'directory_not_found' });
  await assert.rejects(registry.browse(join(path, 'keep.txt')), { code: 'directory_not_found' });
  assert.equal(await readFile(join(path, 'keep.txt'), 'utf8'), 'original');
});

test('simultaneous registrations preserve both projects and retries reuse the original project', async t => {
  const { root, configFile, registry } = await fixture(t);
  const input = { id: 'one', name: 'One', path: join(root, 'one'), create: true };
  const results = await Promise.all([registry.add(input), registry.add({ ...input, id: 'two', name: 'Two', path: join(root, 'two') }), registry.add(input)]);
  assert.equal(results[2]!.replayed, true);
  assert.equal((await loadConfig(configFile)).workspaces.length, 2);
});

test('unified path planning is read-only; nested creation, independent display name and retries are persistent', async t => {
  const { root, registry, configFile, config } = await fixture(t);
  const path = join(root, 'new', 'nested', 'app');
  const plan = await registry.inspect(path);
  assert.equal(plan!.existingPath, root);
  assert.deepEqual(plan!.missingSegments, ['new', 'nested', 'app']);
  await assert.rejects(stat(join(root, 'new')), { code: 'ENOENT' });
  const input = { id: 'nested', name: '展示名称 / 不作为文件夹名', path, create: true, ensure: true, planKey: plan!.planKey };
  const result = await registry.add(input);
  assert.equal(result!.workspace.path, path);
  assert.equal((await stat(path)).isDirectory(), true);
  assert.equal((await registry.add(input))!.replayed, true);
  const restarted = new WorkspaceRegistry(configFile, (await loadConfig(configFile)).workspaces);
  assert.equal((await restarted.add(input))!.replayed, true);
  const existing = await registry.inspect(path);
  assert.equal(existing!.exists, true);
  assert.deepEqual(existing!.missingSegments, []);
  assert.equal(config.workspaces.length, 1);
  await assert.rejects(registry.add({ ...input, id: 'duplicate', planKey: existing!.planKey }), { code: 'workspace_already_registered' });
});

test('unified registration preserves existing files and rejects stale previews, files and dangling symlinks', async t => {
  const { root, registry } = await fixture(t);
  const path = join(root, 'existing');
  await mkdir(path);
  await writeFile(join(path, 'keep.txt'), 'original');
  const plan = await registry.inspect(path);
  await registry.add({ id: 'existing', name: '另一个显示名称', path, create: false, ensure: true, planKey: plan!.planKey });
  assert.equal(await readFile(join(path, 'keep.txt'), 'utf8'), 'original');
  const changed = join(root, 'changed', 'leaf');
  const stale = await registry.inspect(changed);
  await mkdir(join(root, 'changed'));
  await assert.rejects(registry.add({ id: 'changed', name: 'Changed', path: changed, create: true, ensure: true, planKey: stale!.planKey }), { code: 'workspace_path_changed' });
  await assert.rejects(stat(changed), { code: 'ENOENT' });
  await assert.rejects(registry.inspect(join(path, 'keep.txt', 'child')), { code: 'directory_not_found' });
  await symlink(join(root, 'absent'), join(root, 'broken'));
  await assert.rejects(registry.inspect(join(root, 'broken', 'child')), { code: 'directory_not_found' });
  await assert.rejects(registry.inspect('relative/path'), { code: 'invalid_directory' });
});

test('unified API is authenticated, validates preview keys and retains legacy create behavior', async t => {
  const { root, registry, config } = await fixture(t);
  const store = new Store(':memory:'), coordinator = new Coordinator(store, config.workspaces, new FakeAdapter());
  const app = await buildServer(coordinator, undefined, undefined, registry);
  t.after(async () => { await app.close(); store.close(); });
  const headers = { authorization: `Bearer ${store.pair(store.newPairing().secret, 'Phone').token}` };
  const path = join(root, 'one', 'two');
  const url = `/v1/workspace-path?path=${encodeURIComponent(path)}`;
  assert.equal((await app.inject({ url })).statusCode, 401);
  assert.equal((await app.inject({ url: '/v1/host', headers })).json().capabilities.workspacePathPlanning, true);
  const preview = await app.inject({ url, headers });
  assert.equal(preview.statusCode, 200);
  const payload = { id: 'unified', name: 'Unified', path, create: true, ensure: true, planKey: preview.json().planKey };
  assert.equal((await app.inject({ method: 'POST', url: '/v1/workspaces', headers, payload: { ...payload, planKey: 'bad' } })).statusCode, 400);
  assert.equal((await app.inject({ method: 'POST', url: '/v1/workspaces', headers, payload })).statusCode, 201);
  assert.equal((await app.inject({ method: 'POST', url: '/v1/workspaces', headers, payload })).statusCode, 200);
  assert.equal((await app.inject({ method: 'POST', url: '/v1/workspaces', headers, payload: { id: 'legacy', name: 'Legacy', path, create: true } })).json().error, 'workspace_already_registered');
});

test('a failed configuration save removes only the empty directories created by this request', async t => {
  if (process.getuid?.() === 0) { t.skip('root bypasses directory permissions'); return; }
  const { root, configFile, config } = await fixture(t);
  const locked = join(root, 'config-dir');
  await mkdir(locked);
  const moved = join(locked, 'config.json');
  await rename(configFile, moved);
  const registry = new WorkspaceRegistry(moved, config.workspaces);
  await writeFile(join(root, 'keep.txt'), 'original');
  const path = join(root, 'new', 'nested', 'app');
  const preview = await registry.inspect(path);
  await chmod(locked, 0o500);
  try {
    await assert.rejects(registry.add({ id: 'failed', name: 'Failed', path, create: true, ensure: true, planKey: preview!.planKey }), { code: 'directory_access_denied' });
  } finally { await chmod(locked, 0o700); }
  await assert.rejects(stat(join(root, 'new')), { code: 'ENOENT' });
  assert.equal(await readFile(join(root, 'keep.txt'), 'utf8'), 'original');
  assert.deepEqual((await loadConfig(moved)).workspaces, []);
});

test('project rename is authenticated, display-only, persistent and protected against stale edits', async t => {
  const { root, configFile, config, registry } = await fixture(t);
  const path = join(root, 'existing');
  await mkdir(path);
  await writeFile(join(path, 'keep.txt'), 'original');
  await registry.add({ id: 'project', name: 'Original', path, create: false });
  const store = new Store(':memory:'), adapter = new FakeAdapter();
  const coordinator = new Coordinator(store, config.workspaces, adapter);
  const app = await buildServer(coordinator, undefined, undefined, registry);
  t.after(async () => { await app.close(); await coordinator.shutdown(); store.close(); });
  const headers = { authorization: `Bearer ${store.pair(store.newPairing().secret, 'Phone').token}` };
  const conversation = store.createConversation('project', 'Existing chat');
  store.setSession(conversation.id, 'native-session');
  const request = { method: 'PATCH' as const, url: '/v1/workspaces/project', headers, payload: { name: '股票分析', previousName: 'Original' } };
  assert.equal((await app.inject({ ...request, headers: {} })).statusCode, 401);
  assert.equal((await app.inject({ url: '/v1/host', headers })).json().capabilities.workspaceRenaming, true);
  assert.equal((await app.inject({ ...request, payload: { ...request.payload, path: root } })).json().workspace.path, path);
  assert.equal((await app.inject(request)).json().workspace.name, '股票分析');
  assert.equal((await app.inject(request)).statusCode, 200);
  assert.equal((await app.inject({ ...request, payload: { name: '迟到修改', previousName: 'Original' } })).statusCode, 409);
  for (const name of ['', '字'.repeat(81), 'bad\u0000name']) {
    assert.equal((await app.inject({ ...request, payload: { name, previousName: '股票分析' } })).statusCode, 400);
  }
  assert.equal((await app.inject({ ...request, url: '/v1/workspaces/missing' })).statusCode, 404);
  assert.deepEqual((await loadConfig(configFile)).workspaces, [{ id: 'project', name: '股票分析', path }]);
  assert.equal(coordinator.workspace('project').path, path);
  assert.equal(store.conversation(conversation.id).providerSessionId, 'native-session');
  assert.equal(await readFile(join(path, 'keep.txt'), 'utf8'), 'original');
  // Rename does not inspect/move the project, even when the folder is offline.
  await rename(path, path + '-moved');
  await registry.rename('project', '显示名称', '股票分析');
  assert.equal((await loadConfig(configFile, false)).workspaces[0]!.path, path);
});

test('queued project renames do not lose registrations and cannot restore a deleted project', async t => {
  const { root, configFile, registry } = await fixture(t);
  await registry.add({ id: 'a', name: 'A', path: root, create: false });
  const other = join(root, 'other'); await mkdir(other);
  await Promise.all([
    registry.rename('a', 'Renamed', 'A'),
    registry.add({ id: 'b', name: 'B', path: other, create: false }),
  ]);
  assert.equal((await loadConfig(configFile)).workspaces.length, 2);
  await registry.remove('a', () => {});
  await assert.rejects(registry.rename('a', 'Restored', 'Renamed'), { code: 'workspace_deleted' });
  assert.equal((await loadConfig(configFile)).workspaces.length, 1);
});
